import AuthenticationServices
import BelayCore
import Foundation
import Network
import os

/// The person signed in: who they are on which instance, and the session token that proves it.
struct Account: Equatable {
    let userId: String
    let instance: Instance
    let token: String
}

/// Where the address of the instance last signed in to is kept: its origin, under one key.
enum StoredInstance {
    static let key = "belay.instance"
}

/// Where the local account's id is kept: the app's defaults, which a backup of the phone holds,
/// never the Keychain's this-device-only items, so a restored phone opens the same local store.
enum StoredLocal {
    static let key = "belay.local"
}

/// Signs in to an instance, keeps the session across launches and ends it.
@MainActor @Observable
final class AccountModel {
    enum State {
        case signedOut(SignInFailure?)
        case signingIn
        case signedIn(Account)
        /// Kept on this phone alone: its own store, no sync, no request to any host.
        case local(LocalAccount)
    }

    /// The notice an instance asks consent to, before the step it leads to.
    struct ConsentAsk: Equatable {
        enum Next: Equatable {
            /// The first sign-in at the address just checked.
            case signIn
            /// « Se reconnecter » after the token was refused.
            case reconnect
            /// An account signed in before consent was asked, which the instance now holds back.
            case record
            /// « Connecter à un serveur » in local mode: the sign-in that attaches this iPhone's data.
            case attach
        }

        let instance: Instance
        /// Nil when the instance did not serve it: the screen offers a retry.
        let notice: Notice?
        let next: Next
    }

    private(set) var state: State = .signedOut(nil) {
        didSet { followState() }
    }
    /// The signed-in account's records on this phone; nil while signed out, or when its file did
    /// not open (`openStore` tries again).
    private(set) var store: AccountStore?
    /// Why the address typed last was not taken, said apart from a sign-in's own failures.
    private(set) var addressProblem: InstanceError?
    /// What the screen says of the open store's sync: a run under way keeps the last line, so it
    /// never blinks; idle while signed out.
    private(set) var syncStatus: SyncStatus = .idle
    /// How the instance names the person, for Accueil's greeting; nil before it has said so.
    private(set) var displayName: String?
    /// Whether the instance serves exercise loops, as `/api/me` last said; kept across launches
    /// with the account, and forgotten with it.
    private(set) var media: Bool
    /// The loops of the open store's account; nil while none is open.
    private(set) var loops: Loops?
    /// The notice shown now, over the sign-in or the app; nil while none is.
    private(set) var consentAsk: ConsentAsk?
    /// « Plus tard » after an unreadable notice: it is asked again on the next sync's answer or the
    /// next return to the app, not at once.
    private(set) var consentLater = false
    /// « J'accepte » or « Réessayer » is under way: the screen shows it working.
    private(set) var accepting = false
    /// The notice is being read after the address: the sign-in screen shows it working.
    private(set) var readingNotice = false
    /// « Refuser » met an open séance: signing out waits for it to end.
    var sessionBlocksRefusal = false
    /// The instance said the account was deleted, from another device or the web, and this phone
    /// erased its copy: the first screen says so once.
    var deletedElsewhere = false
    /// « Supprimer mon compte » is waiting for the instance: the screen shows it working.
    private(set) var deleting = false

    /// Whom the open store and its sync were opened for. Another person, instance or token closes
    /// both first, so one account's queue never goes out under another's token.
    private var openedFor: Account?
    /// The local account the open store belongs to; nil while none is.
    private var openedLocal: LocalAccount?
    /// An account was erased in this launch, the local one or a deleted one: no session kept from
    /// before is handed to the watch until the phone signs in or starts local mode again.
    private var erasedLocal = false
    private var engine: SyncEngine?
    private var following: Task<Void, Never>?
    /// A sign-in again is under way: a second tap waits for its sheet.
    private var reconnecting = false
    /// A read of `/api/me` is under way: a second trigger waits for its answer.
    private var rechecking = false
    /// The network coming back is a trigger: the queue may have waited for it.
    private let path = NWPathMonitor()

    private let session: StoredSession
    private let secrets: SecretStore
    /// An attach a stop cut short, going on beside the launch; an erase cancels it and waits for it.
    private var resuming: Task<Void, Never>?
    /// The attach's finish holds the local store: no screen opens it until the unseal.
    private(set) var sealed = false
    /// « Connecter à un serveur » under way in local mode: its screen covers the app while non-nil.
    private(set) var attach: AttachFlow?
    /// An attach resumed at the launch is running beside the screens.
    private(set) var resumingAttach = false
    /// That resume found the instance on another contract version: nothing went, the mark waits,
    /// and the screens say who must update until a later resume or a new attach.
    private(set) var attachHeld: VersionAnswer?

    /// The notice the app's own sheets show: the attach's is shown in its own screen.
    var appConsent: ConsentAsk? { consentAsk?.next == .attach ? nil : consentAsk }

    /// An attach is under way, from its screen or resumed at launch: no séance starts meanwhile.
    var attaching: Bool { (attach?.running ?? false) || resumingAttach || sealed }
    /// The consents tapped on this phone, kept until each instance records them.
    private let consent: ConsentKeeper
    private let http: HTTPClient
    private let sheet: SignInSheet
    private let defaults: UserDefaults
    /// Where each account's store lives: the app's own Application Support, never a shared container.
    private let storeFolder: URL
    /// Where the loops are kept: the caches folder, which iOS may empty when space runs short.
    private let loopsFolder: URL
    private let health: any HealthWriting
    /// One Health run at a time, cancelled when the store closes.
    private let healthRuns: HealthRuns
    /// The paired watch, told of every change of the session.
    private let watch: any WatchPublishing

    private static let log = Logger(subsystem: "cloud.libresoftware.belay", category: "account")

    init(
        secrets: SecretStore = KeychainStore(), http: HTTPClient = URLSessionClient(),
        sheet: SignInSheet = SystemSignInSheet(), defaults: UserDefaults = .standard,
        storeFolder: URL = URL.applicationSupportDirectory.appending(path: "Stores", directoryHint: .isDirectory),
        loopsFolder: URL = URL.cachesDirectory.appending(path: "Loops", directoryHint: .isDirectory),
        health: any HealthWriting = HealthKitWriter(), watch: any WatchPublishing = NoWatch()
    ) {
        session = StoredSession(store: secrets, defaults: defaults)
        self.secrets = secrets
        consent = ConsentKeeper(defaults: defaults)
        self.http = http
        self.sheet = sheet
        self.defaults = defaults
        self.storeFolder = storeFolder
        self.loopsFolder = loopsFolder
        media = session.media
        self.health = health
        healthRuns = HealthRuns(writer: health)
        self.watch = watch
        // An erase cut short after its marking ends here, before any store opens. Only marked files
        // go: an id that does not read, as before the first unlock, never removes a store.
        AccountStore.removeMarkedForErase(in: storeFolder)
        // A deleted account whose files were not marked yet: tried again before any store opens.
        // A kill between the record and the session's drop: that session names a deleted account,
        // so it goes rather than open. Read before the erase below forgets the record.
        if let instance = storedInstance, let userId = session.userId,
           DeletedAccountErase.isPending(userId: userId, origin: instance.origin, defaults: defaults) {
            forget()
            defaults.removeObject(forKey: StoredInstance.key)
            consent.forget(at: instance)
            Loops.removeAll(in: loopsFolder)
        }
        DeletedAccountErase.finish(in: storeFolder, defaults: defaults)
        // A local account wins over a server session kept from before it: that session is never
        // opened nor handed to the watch.
        if let id = defaults.string(forKey: StoredLocal.key), !id.isEmpty {
            state = .local(LocalAccount(id: id))
        } else if let instance = storedInstance, let token = session.token(origin: instance.origin.absoluteString),
                  let userId = session.userId {
            state = .signedIn(Account(userId: userId, instance: instance, token: token))
            displayName = session.displayName
        }
        // Weigh-ins the import wrote go with the next sync.
        healthRuns.imported = { [weak self] in self?.didWrite() }
        // An assignment in init does not run didSet.
        followState()
        path.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in self?.refresh() }
        }
        path.start(queue: .main)
        // A session kept from an earlier launch learns what the instance says of it now.
        recheck()
        endSignInCutShort()
        resumeAttach()
    }

    /// An attach a stop cut short goes on in local mode, detached from the launch: the screens
    /// open first, and its finish seals them out of the local store while it moves and erases it.
    private func resumeAttach() {
        guard case .local(let local) = state, let mark = AttachMarks(defaults: defaults).read(),
              let instance = Instance(storedOrigin: mark.origin) else { return }
        let attach = makeAttach(at: instance)
        let finish = attachFinish(at: instance, from: local)
        resumingAttach = true
        attachHeld = nil
        resuming = Task.detached { [weak self] in
            let result = await attach.resume(localId: local.id, finish: finish)
            await self?.resumeEnded(result)
            guard result == .done else { return }
            await self?.attached(userId: mark.account, at: instance, from: local)
        }
    }

    /// An attach's sign-in a kill cut before its preview: that session ends, logged out. Only a
    /// local phone signs in for an attach; one signed in since keeps its session.
    private func endSignInCutShort() {
        let marks = AttachMarks(defaults: defaults)
        guard let origin = marks.signingIn() else { return }
        guard case .local = state, let instance = Instance(storedOrigin: origin) else { return marks.clearSigningIn() }
        let attach = makeAttach(at: instance)
        Task.detached { await attach.endSignInCutShort() }
    }

    private func resumeEnded(_ result: AttachResult?) {
        resumingAttach = false
        if case .held(let answer) = result { attachHeld = answer }
    }

    /// The attach's steps on `instance`, with the keychain's token for it alone.
    func makeAttach(at instance: Instance) -> Attach {
        let (secrets, folder) = (secrets, storeFolder)
        // UserDefaults is documented thread-safe.
        nonisolated(unsafe) let defaults = defaults
        return Attach(
            marks: AttachMarks(defaults: defaults), folder: folder,
            session: AttachSession(
                instance: instance, client: http,
                token: { StoredSession(store: secrets, defaults: defaults).token(origin: $0.absoluteString) },
                forget: { try? StoredSession(store: secrets, defaults: defaults).drop() }))
    }

    /// What the app does around the attach's sealed finish.
    func attachFinish(at instance: Instance, from local: LocalAccount) -> AttachFinish {
        let secrets = secrets
        let (instanceKey, localKey) = (StoredInstance.key, StoredLocal.key)
        // UserDefaults is documented thread-safe.
        nonisolated(unsafe) let defaults = defaults
        return AttachFinish(
            seal: { [weak self] in
                let closed = await self?.seal() ?? true
                return (closed: closed, unseal: { [weak self] in await self?.unseal() })
            },
            adopt: { userId in
                // The account's instance and token stay; offline, the next launch opens it.
                defaults.set(instance.origin.absoluteString, forKey: instanceKey)
                let kept = StoredSession(store: secrets, defaults: defaults)
                kept.remember(userId: userId, displayName: kept.displayName ?? "", media: kept.media)
            },
            // Only while it is still this store's: a local account started meanwhile keeps its id.
            forgetLocal: { if defaults.string(forKey: localKey) == local.id { defaults.removeObject(forKey: localKey) } })
    }

    /// « Connecter à un serveur »: the attach's screen, which says at once when a séance is open.
    func beginAttach() {
        guard case .local(let local) = state, attach == nil, !sealed, !resumingAttach else { return }
        let open = ((try? store?.activeSession()) ?? nil) != nil
        attach = AttachFlow(account: self, local: local, busy: open)
    }

    /// The attach's screen goes; whatever it left to end, it ended first.
    func closeAttach() {
        // « Pas maintenant », an abandon or a send: the held mark is gone or replaced.
        attachHeld = nil
        consentAsk = nil
        attach = nil
    }

    /// The address checked, its notice read for the attach's sign-in.
    func askAttachConsent(at instance: Instance, for flow: AttachFlow) async {
        readingNotice = true
        await askConsent(at: instance, then: .attach)
        readingNotice = false
        // The screen closed while the notice was read: no notice outlives it.
        if attach !== flow, consentAsk?.next == .attach { consentAsk = nil }
    }

    func checkAddress(_ address: String) async -> Result<Instance, InstanceError> {
        await Instance.check(address, using: http)
    }

    /// The attach's sign-in, local mode kept: the token is kept for the instance, nothing else.
    /// The attach's mark is written before the token is kept: a kill from here to the preview ends
    /// that session at the next launch.
    func authorizeAttach(at instance: Instance, marking attach: Attach) async -> Result<String, SignInFailure> {
        switch await SignInFlow.authorize(at: instance, using: http, open: openSheet) {
        case .failure(let failure):
            consent.forget(at: instance)
            return .failure(failure)
        case .success(let token):
            attach.markSignIn()
            do {
                try session.keep(origin: instance.origin.absoluteString, token: token)
            } catch {
                await logout(token: token, at: instance, using: http)
                await attach.cancel(userId: nil, keeper: consent)
                return .failure(.failed)
            }
            return .success(token)
        }
    }

    /// The name the instance gives, kept so the finish adopts it; the screens stay local's.
    func rememberForAttach(_ me: Me) {
        session.remember(userId: me.id, displayName: me.displayName, media: me.media)
    }

    var consentKeeper: ConsentKeeper { consent }

    /// The attach's run, the screens' local store and its finish.
    func runAttach(
        _ attach: Attach, at instance: Instance, userId: String, consent: AttachConsent?, abandoning: Bool,
        progress: @escaping @Sendable (Int, Int) -> Void
    ) async -> AttachResult {
        guard case .local(let local) = state else { return .stopped(.failed) }
        let finish = attachFinish(at: instance, from: local)
        let result = abandoning
            ? await attach.abandonRefused(localId: local.id, userId: userId, finish: finish, progress: progress)
            : await attach.run(localId: local.id, userId: userId, consent: consent, finish: finish, progress: progress)
        if result == .done { attached(userId: userId, at: instance, from: local) }
        return result
    }

    /// The local store is gone into the account: the app opens it, unless the phone left that
    /// local account meanwhile (an erase): it stays where it is.
    private func attached(userId: String, at instance: Instance, from local: LocalAccount) {
        sealed = false
        guard case .local(let now) = state, now == local else { return }
        guard let token = session.token(origin: instance.origin.absoluteString) else {
            state = .signedOut(nil)
            return
        }
        displayName = session.displayName
        media = session.media
        state = .signedIn(Account(userId: userId, instance: instance, token: token))
    }

    /// Whether the store's connections closed: when not, the attach moves and erases nothing.
    private func seal() async -> Bool {
        sealed = true
        // The screens, the lock screen and a Health run all hold this one instance: closing its
        // connections, not just dropping the reference, makes every write they still try throw
        // rather than land after the sealed read. The Health run stops first, a save Health has
        // already answered recorded, so it moves with the store.
        healthRuns.cancel()
        await healthRuns.idle()
        var closed = true
        if let store, !store.close() {
            Self.log.error("local store not closed for the attach")
            closed = false
        }
        closeStore()
        return closed
    }

    private func unseal() {
        sealed = false
        openStore()
    }

    /// The tools' memory of the account whose store is open, beside that store; nil while none is.
    var toolMemory: URL? {
        if let openedLocal { return ToolMemoryFile.localURL(id: openedLocal.id, in: storeFolder) }
        return openedFor.map { ToolMemoryFile.url(userId: $0.userId, origin: $0.instance.origin, in: storeFolder) }
    }

    /// The store and its sync are open exactly while signed in. Signing out closes them and keeps
    /// the file, queue included, for that account's next sign-in. Every change of state passes
    /// here, so the watch is told of each one.
    private func followState() {
        if case .signedIn = state { erasedLocal = false }
        tellWatch()
        switch state {
        case .signedIn(let account):
            if openedFor != account { closeStore() }
        case .local(let local):
            if openedLocal != local { closeStore() }
        case .signedOut, .signingIn:
            return closeStore()
        }
        if store == nil { openStore() }
    }

    /// Whether the app's screens open: signed in, or in local mode.
    var opensTheApp: Bool {
        switch state {
        case .signedIn, .local: true
        case .signedOut, .signingIn: false
        }
    }

    /// Whether the phone is in local mode.
    var isLocal: Bool {
        if case .local = state { true } else { false }
    }

    /// « Utilisation locale » chosen on the first screen: a new local account, its id kept so the
    /// next launch opens the same store.
    func startLocal() {
        guard case .signedOut = state else { return }
        let local = LocalAccount.make(now: Date())
        erasedLocal = false
        // A server session kept from before, say a sign-in that met its instance unreachable, goes:
        // an erase of the local account and a relaunch must never sign back into it.
        forget()
        defaults.removeObject(forKey: StoredInstance.key)
        defaults.set(local.id, forKey: StoredLocal.key)
        state = .local(local)
    }

    /// « Effacer les données de cet appareil »: the local store with its side files, the tools'
    /// memory and the local id go, then the first screen shows. What an instance keeps stays, and
    /// so does what Belay wrote into Santé. The watch is handed no session until the next sign-in.
    func eraseLocal() {
        guard case .local(let local) = state else { return }
        erasedLocal = true
        // The one instance the screens share is closed, not just dropped: an open connection
        // would write its side files back under the old name.
        store?.close()
        state = .signedOut(nil)
        // An export file left by a share sheet still up goes with the rest.
        ExportFolder(holder: local.id).sweep()
        // Marked and the id dropped before any await: a kill right after « Effacer » never opens
        // this store again. Nothing marked: the id stays, and the next launch opens the store.
        guard LocalErase.begin(id: local.id, in: storeFolder, defaults: defaults, key: StoredLocal.key) else {
            Self.log.error("local files not marked")
            return
        }
        // An attach going on held this store: it is cancelled and ended first, then the erase
        // takes its turn among the attach's steps for the mark and the marked files.
        let resumed = resuming
        resuming = nil
        resumed?.cancel()
        let folder = storeFolder
        // UserDefaults is documented thread-safe.
        nonisolated(unsafe) let defaults = defaults
        Task {
            await resumed?.value
            await LocalErase.end(in: folder, defaults: defaults)
        }
    }

    /// Opens the signed-in account's store and syncs it; on failure the app says so and offers to
    /// try again.
    func openStore() {
        guard store == nil else { return }
        if case .local(let local) = state { return openLocal(local) }
        guard case .signedIn(let account) = state else { return }
        let store: AccountStore
        do {
            store = try AccountStore.open(userId: account.userId, origin: account.instance.origin, in: storeFolder)
        } catch {
            Self.log.error("store not opened: \(AccountStore.logLabel(error), privacy: .public)")
            return
        }
        self.store = store
        openedFor = account
        loops = Loops(folder: loopsFolder, userId: account.userId, origin: account.instance.origin, client: http)
        let engine = SyncEngine(
            userId: account.userId, store: store,
            transport: HTTPTransport(instance: account.instance, token: account.token, client: http),
            // The same cookieless client, asked without the token: the version is public.
            probe: HTTPVersionProbe(instance: account.instance, client: http),
            consent: ConsentSender(
                keeper: consent, userId: account.userId, token: account.token, instance: account.instance, client: http),
            onLanded: { [weak self] in await self?.landed(store) })
        self.engine = engine
        following = Task { [weak self] in
            for await status in engine.statuses() {
                guard let self else { return }
                // A 410 on the sync: the account was deleted elsewhere, so its copy here goes.
                if status == .accountDeleted { return eraseDeleted(account, elsewhere: true) }
                syncStatus = status.noticed(after: syncStatus)
                consentLater = false
            }
        }
        Task { await engine.sync() }
    }

    /// The local account's store, with no sync: nothing is sent, so its queue is never drained.
    private func openLocal(_ local: LocalAccount) {
        guard !sealed else { return }
        do {
            store = try AccountStore.openLocal(id: local.id, in: storeFolder)
        } catch {
            Self.log.error("local store not opened: \(AccountStore.logLabel(error), privacy: .public)")
            return
        }
        openedLocal = local
        settleLocal()
    }

    /// What a landed sync does for a signed-in store, done in local mode at the launch and at each
    /// return to the front, since no sync ever lands there.
    private func settleLocal() {
        guard isLocal, let store else { return }
        settle(store)
    }

    private func closeStore() {
        healthRuns.cancel()
        if let engine { Task { await engine.stop() } }
        engine = nil
        following?.cancel()
        following = nil
        store = nil
        openedFor = nil
        openedLocal = nil
        // A fetch still out for the account closing writes nothing.
        loops?.close()
        loops = nil
        ThumbCache.clear()
        syncStatus = .idle
    }

    /// The loop of `exerciseId` already on this phone, while the instance serves loops.
    func keptLoop(_ exerciseId: String) -> URL? {
        media ? loops?.kept(exerciseId) : nil
    }

    /// The loop of `exerciseId`, kept or fetched from the signed-in instance with its token.
    func loop(_ exerciseId: String) async -> URL? {
        guard let loops, case .signedIn(let account) = state else { return nil }
        return await loops.fetch(exerciseId, token: account.token, at: account.instance, media: media)
    }

    /// Where an export says its rows come from: the instance and the account, or the local id.
    var exportSource: ExportFile.Source? {
        switch state {
        case .signedIn(let account):
            var origin = account.instance.origin.absoluteString
            if origin.hasSuffix("/") { origin.removeLast() }
            return .instance(origin: origin, account: account.userId)
        case .local(let local): return .local(id: local.id)
        case .signedOut, .signingIn: return nil
        }
    }

    /// How fresh this phone's copy is, said before an export; nil with no store open.
    func exportFreshness() throws -> ExportFreshness? {
        guard let store else { return nil }
        return try store.exportFreshness(local: isLocal)
    }

    /// The file of this phone's store, built offline: no request goes out, in local mode none can.
    /// Where this account's export waits for the share sheet.
    var exportFolder: ExportFolder {
        switch state {
        case .signedIn(let account): ExportFolder(holder: account.userId)
        case .local(let local): ExportFolder(holder: local.id)
        case .signedOut, .signingIn: ExportFolder()
        }
    }

    func buildExport() throws -> BuiltExport? {
        guard let store, let source = exportSource else { return nil }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let language = Locale.preferredLanguages.first?.hasPrefix("fr") == false ? "en" : "fr"
        return try store.buildExport(source: source, appVersion: version, language: language)
    }

    /// What a picked file would bring, nothing written: nil with no store open.
    func previewImport(_ file: ExportFile) throws -> ImportPreview? {
        guard let store else { return nil }
        return try store.previewImport(file, here: exportSource)
    }

    /// The file written in one write through the same merge, then the sync follows; in local mode
    /// nothing is fetched or sent.
    func importFile(_ file: ExportFile) throws -> Imported? {
        guard let store else { return nil }
        let imported = try store.importFile(file)
        didWrite()
        return imported
    }

    /// « Synchroniser d’abord »: one sync now, its end awaited.
    func syncNow() async {
        guard let engine else { return }
        await engine.sync()
    }

    /// After a write to the store: the sync follows once writes pause.
    func didWrite() {
        guard let engine else { return }
        Task { await engine.schedule() }
    }

    /// Back in front: the instance may have been updated meanwhile, so a run asks its version
    /// first, once for this return. A run going may be past its check: one more follows it.
    func returned() {
        settleLocal()
        recheck()
        guard let engine else { return }
        // One task, so the check is owed before the run it asks for reads it.
        Task {
            await engine.versionOwed()
            await engine.sync()
        }
    }

    /// The network back: the run going, if any, is fresh enough, and the instance says
    /// again who the person is and whether it serves loops.
    func refresh() {
        recheck()
        guard let engine else { return }
        Task { await engine.refresh() }
    }

    /// What the instance says now of the signed-in person, kept for this account: a session kept
    /// from before the instance served loops learns that it does. A failure keeps what is known,
    /// and an answer that comes once the account has changed is dropped.
    private func recheck() {
        guard case .signedIn(let account) = state, !rechecking else { return }
        rechecking = true
        Task {
            defer { rechecking = false }
            let answer = await me(token: account.token, at: account.instance, using: http)
            if case .failure(.accountDeleted) = answer, case .signedIn(account) = state {
                return eraseDeleted(account, elsewhere: true)
            }
            guard case .success(let named) = answer, named.id == account.userId, case .signedIn(account) = state
            else { return }
            remember(named)
        }
    }

    /// A complete pull: what is stored is current, so a session left open elsewhere can be closed.
    private func landed(_ store: AccountStore) {
        // A sync of the store just closed lands nowhere: its account is gone from this screen.
        guard store === self.store else { return }
        settle(store)
    }

    /// Sessions left open elsewhere closed, then Health's import, on what the store holds now.
    private func settle(_ store: AccountStore) {
        do {
            if try store.closeForgotten(now: Date()) { didWrite() }
        } catch {
            Self.log.error("forgotten sessions not closed: \(AccountStore.logLabel(error), privacy: .public)")
        }
        // What other devices finished, changed or removed is here now, so the import fills only
        // the days no device holds.
        triggerHealth(imports: true)
    }

    /// Brings Health in line with the open store: after a landed sync, a finish and a summary left.
    /// Each run reads the store as it is, so a trigger missed is caught by the next one.
    func runHealth() { triggerHealth(imports: false) }

    /// `imports` after a landed sync only.
    private func triggerHealth(imports: Bool) {
        guard let store, let owner = ownerId else { return }
        healthRuns.trigger(store: store, owner: ownerOf(owner), imports: imports)
    }

    /// Whose records the open store holds: the signed-in person's id or the local account's.
    private var ownerId: String? {
        switch state {
        case .signedIn(let account): account.userId
        case .local(let local): local.id
        case .signedOut, .signingIn: nil
        }
    }

    /// How far the history being sent to Health is; nil while none is sent.
    var healthSending: HealthProgress? { healthRuns.sending }

    /// What « Envoyer l’historique à Santé » would send now; nil when the store does not read.
    func healthHistoryCounts() -> (sessions: Int, weighings: Int)? {
        guard let store else { return nil }
        do {
            let history = try store.history()
            return historyCounts(
                workouts: history.workouts, sets: history.sets, weights: try store.weights(),
                turnedOnAt: try store.healthSettings().turnedOnAt, written: try store.healthWritten(), timeZone: .current)
        } catch {
            Self.log.error("health history not counted: \(AccountStore.logLabel(error), privacy: .public)")
            return nil
        }
    }

    /// Asks for the history and starts a run at once: a local account has no sync to trigger
    /// one, so without it the history would wait for the next session finished. Whether it was kept.
    func askHealthHistory() -> Bool {
        guard let store else { return false }
        do {
            try store.askHealthHistory()
        } catch {
            Self.log.error("health history not asked: \(AccountStore.logLabel(error), privacy: .public)")
            return false
        }
        runHealth()
        return true
    }

    /// Returns once no Health run is going nor waiting.
    func healthIdle() async { await healthRuns.idle() }

    /// The Santé switch turned on: iOS is asked now, never at launch, and the switch stays on only
    /// when it lets Belay write workouts. Whether it did.
    func turnHealthOn() async -> Bool {
        guard let store else { return false }
        do {
            try await health.authorize()
        } catch {
            Self.log.error("health not asked: \(AccountStore.logLabel(error), privacy: .public)")
        }
        let access = await health.access()
        guard access.available, access.workouts == .allowed else { return false }
        do {
            try store.setHealthOn(true, now: Date())
        } catch {
            Self.log.error("health switch not kept: \(AccountStore.logLabel(error), privacy: .public)")
            return false
        }
        runHealth()
        return true
    }

    /// The weigh-in import's switch turned on: the import reads through Santé's switch, so Santé
    /// goes on first when it is off, as its own switch would. iOS is asked to let Belay read body
    /// mass, a sheet it shows only for a type never asked, and never says whether it did. The import
    /// then runs after the sync this starts. Whether the import is on.
    func turnHealthImportOn() async -> Bool {
        await turnImportOn({ try $0.setHealthImportOn($1) }, isOn: \.importOn)
    }

    /// The weigh-in import stops; the weigh-ins it brought stay. Whether it was kept.
    func turnHealthImportOff() -> Bool { turnImportOff { try $0.setHealthImportOn(false) } }

    /// The steps import's switch turned on, as the weigh-in import's (R5): the day's steps then come
    /// from Health after each landed sync. Whether the import is on.
    func turnHealthStepsOn() async -> Bool {
        await turnImportOn({ try $0.setHealthStepsOn($1) }, isOn: \.stepsOn)
    }

    /// The steps import stops; the steps it brought stay. Whether it was kept.
    func turnHealthStepsOff() -> Bool { turnImportOff { try $0.setHealthStepsOn(false) } }

    private func turnImportOn(
        _ set: (AccountStore, Bool) throws -> Void, isOn: KeyPath<HealthSettings, Bool>
    ) async -> Bool {
        guard let store else { return false }
        let healthOn: Bool
        do {
            healthOn = try store.healthSettings().on
        } catch {
            Self.log.error("health switch not read: \(AccountStore.logLabel(error), privacy: .public)")
            return false
        }
        if !healthOn {
            // Santé's turn-on asks iOS with the full request, the read types included.
            guard await turnHealthOn() else { return false }
        } else {
            do {
                try await health.authorize()
            } catch {
                Self.log.error("health not asked: \(AccountStore.logLabel(error), privacy: .public)")
            }
        }
        do {
            try set(store, true)
            guard try store.healthSettings()[keyPath: isOn] else { return false }
        } catch {
            Self.log.error("health import switch not kept: \(AccountStore.logLabel(error), privacy: .public)")
            return false
        }
        refresh()
        return true
    }

    private func turnImportOff(_ set: (AccountStore) throws -> Void) -> Bool {
        guard let store else { return false }
        do {
            try set(store)
            return true
        } catch {
            Self.log.error("health import switch not kept: \(AccountStore.logLabel(error), privacy: .public)")
            return false
        }
    }

    /// Off stops every write and deletion, and the import, and leaves what Health holds. Whether it
    /// was kept.
    func turnHealthOff() -> Bool {
        do {
            try store?.setHealthOn(false, now: Date())
            return true
        } catch {
            Self.log.error("health switch not kept: \(AccountStore.logLabel(error), privacy: .public)")
            return false
        }
    }

    /// The banner's action after a 403 `consent_required`: the notice, over whatever screen is open.
    /// Nothing is blocked meanwhile; the queue waits on the phone.
    func openConsent() async {
        guard case .signedIn(let account) = state, consentAsk == nil else { return }
        await askConsent(at: account.instance, then: .record)
    }

    func reconnect() async {
        guard case .signedIn(let account) = state, !reconnecting, consentAsk == nil else { return }
        await askConsent(at: account.instance, then: .reconnect)
    }

    /// The token was refused: the sheet opens on the same instance while the store stays open, so
    /// the person keeps logging. The account changes only once the instance names the new token's
    /// owner, and the refused token is then ended on the instance; a sheet closed or a sign-in that
    /// fails leaves all of it as it was, the notice still offering to try again.
    private func renew() async {
        guard case .signedIn(let account) = state, !reconnecting else { return }
        reconnecting = true
        defer { reconnecting = false }
        let instance = account.instance
        let renewal: SignInFlow.Renewal
        switch await SignInFlow.renew(at: instance, using: http, open: openSheet) {
        case .success(let renewed): renewal = renewed
        case .failure(let failure):
            Self.log.info("reconnect ended: \(String(describing: failure), privacy: .public)")
            return
        }
        // Signed out while the sheet was up: the new session has no account to go to.
        guard case .signedIn(account) = state else {
            return await logout(token: renewal.token, at: instance, using: http)
        }
        do {
            try await SignInFlow.replace(account.token, with: renewal, at: instance, using: http) { [self] in
                try session.keep(origin: instance.origin.absoluteString, token: renewal.token)
                remember(renewal.me)
                // Another person signing in here gets their own store: the new account differs, so
                // the store and its sync reopen for it.
                state = .signedIn(Account(userId: renewal.me.id, instance: instance, token: renewal.token))
            }
        } catch {
            Self.log.error("token not kept: \(String(describing: error), privacy: .public)")
        }
    }

    /// The system sheet, from the core's sign-in steps.
    private var openSheet: @Sendable (URL) async -> Result<URL, SignInFailure> {
        { @MainActor [self] url in await sheet.open(url) }
    }

    /// The answer to the watch's request: the kept session, from the same store the app signs in
    /// with, or signed out.
    func watchReply() -> [String: String] {
        if case .local(let local) = state { return local.handoverReply }
        if erasedLocal { return ["v": Handover.version, "state": "signedOut"] }
        return Handover.reply(session: session, origin: storedInstance?.origin.absoluteString)
    }

    /// Whether a paired watch has Belay on it, so signing out here signs it out too.
    var watchAppInstalled: Bool { watch.watchAppInstalled }

    /// The instance last signed in to.
    private var storedInstance: Instance? {
        defaults.string(forKey: StoredInstance.key).flatMap { Instance(storedOrigin: $0) }
    }

    /// The instance's full privacy page, opened from Réglages › Compte; nil with no instance kept.
    var privacyPage: URL? { storedInstance?.origin.appending(path: "privacy") }

    /// Where a report by mail can go, read when « Signaler un problème » opens: the instance's
    /// notice, or in local mode the support address this build carries. Nil when the notice was
    /// not read.
    func reportSource() async -> Report.Source? {
        if isLocal {
            var built = Bundle.main.object(forInfoDictionaryKey: "BelaySupportAddress") as? String
            #if DEBUG
                built = UserDefaults.standard.string(forKey: "BelaySupportAddress") ?? built
            #endif
            return .local(built: built)
        }
        guard let instance = storedInstance, let notice = await Instance.notice(at: instance, using: http) else { return nil }
        return .instance(notice.privacy)
    }

    /// The address to show in the field: the last instance, without its https://.
    var lastAddress: String {
        guard let origin = storedInstance?.origin.absoluteString else { return "" }
        return origin.hasPrefix("https://") ? String(origin.dropFirst("https://".count)) : origin
    }

    /// A sign-in the instance could not answer for (`open` met it unreachable) kept its token with
    /// no owner beside it: at the next launch the instance names the owner once. The app before
    /// this one kept its address elsewhere, so its token is never taken up here: the person signs
    /// in once after the replacement.
    func finishSignIn() async {
        guard case .signedOut(nil) = state, let instance = storedInstance,
              let token = session.token(origin: instance.origin.absoluteString)
        else { return }
        state = .signingIn
        await open(token: token, at: instance)
    }

    func signIn(address: String) async {
        if case .signingIn = state { return }
        addressProblem = nil
        state = .signingIn
        let instance: Instance
        switch await Instance.check(address, using: http) {
        case .success(let checked): instance = checked
        case .failure(let problem):
            Self.log.info("address refused: \(String(describing: problem), privacy: .public)")
            addressProblem = problem
            state = .signedOut(nil)
            return
        }
        // Every sign-in passes the notice first, a tap kept from before included: a kept tap only
        // serves the post that follows the sign-in it was given for.
        state = .signedOut(nil)
        readingNotice = true
        await askConsent(at: instance, then: .signIn)
        readingNotice = false
    }

    /// The notice `instance` serves, shown before `next`. The phone may have moved on while it was
    /// read, to local mode or another account: then nothing is shown.
    private func askConsent(at instance: Instance, then next: ConsentAsk.Next) async {
        let notice = await Instance.notice(at: instance, using: http)
        switch (next, state) {
        case (.signIn, .signedOut): break
        case (.attach, .local): break
        case (.reconnect, .signedIn(let account)), (.record, .signedIn(let account)):
            guard account.instance == instance else { return }
        default: return
        }
        consentAsk = ConsentAsk(instance: instance, notice: notice, next: next)
    }

    /// The notice closed with nothing decided: « Annuler » after an unreadable notice, or the sheet
    /// pulled down. Nothing is forgotten and no one is signed out.
    func dismissConsent() {
        guard !accepting else { return }
        consentAsk = nil
    }

    /// « Plus tard » on a notice that could not be read: nothing is decided, the app stays usable
    /// offline, and the notice is asked again later.
    func putConsentOff() {
        guard !accepting, consentAsk?.notice == nil else { return }
        consentAsk = nil
        consentLater = true
    }

    /// Back in the app: a notice put off is due again.
    func askConsentAgain() {
        consentLater = false
    }

    /// « J'accepte »: the tap is kept for the instance, then the step goes on; the screen stays,
    /// working, until it has.
    func acceptConsent() async {
        guard let ask = consentAsk, let notice = ask.notice, !accepting else { return }
        accepting = true
        consent.accept(notice, at: ask.instance, on: Date())
        await go(ask.next, at: ask.instance)
        accepting = false
        // An account in the app whose instance still asks (the tap could not be sent) keeps its
        // notice up: the sheet asks again rather than closing on nothing decided.
        if ask.next == .record, syncStatus == .consentRequired { return }
        if consentAsk == ask { consentAsk = nil }
    }

    /// « Refuser »: back to the address, any earlier tap for this instance forgotten, nothing sent.
    /// An account signed in from before is signed out on this phone, its data kept here and on the
    /// instance.
    func refuseConsent() async {
        // An account being deleted keeps the sheet open, as an open séance does.
        guard let ask = consentAsk, !accepting, !deleting else { return }
        if ask.next == .record, (try? store?.activeSession()) != nil {
            sessionBlocksRefusal = true
            return
        }
        consentAsk = nil
        consent.forget(at: ask.instance)
        if ask.next == .record { await signOut() }
        if ask.next == .attach { attach?.refused() }
    }

    /// The instance did not serve its notice: asked again.
    func retryConsent() async {
        guard let ask = consentAsk, ask.notice == nil, !accepting else { return }
        accepting = true
        consentAsk = nil
        await askConsent(at: ask.instance, then: ask.next)
        accepting = false
    }

    private func go(_ next: ConsentAsk.Next, at instance: Instance) async {
        switch next {
        case .signIn: await authorize(at: instance)
        case .reconnect: await renew()
        // The engine sends the kept tap before its run, then the queue goes.
        case .record: if let engine { await engine.sync() }
        case .attach: await attach?.signIn(at: instance)
        }
    }

    /// The instance's sign-in in the system's sheet, once its notice is accepted.
    private func authorize(at instance: Instance) async {
        guard case .signedOut = state else { return }
        state = .signingIn
        let token: String
        switch await SignInFlow.authorize(at: instance, using: http, open: openSheet) {
        case .success(let earned): token = earned
        case .failure(let failure):
            // The tap was for this sign-in: the next try asks again.
            consent.forget(at: instance)
            return fail(failure)
        }
        do {
            try session.keep(origin: instance.origin.absoluteString, token: token)
        } catch {
            Self.log.error("token not kept: \(String(describing: error), privacy: .public)")
            await logout(token: token, at: instance, using: http)
            consent.forget(at: instance)
            return fail(.failed)
        }
        defaults.set(instance.origin.absoluteString, forKey: StoredInstance.key)
        await open(token: token, at: instance)
    }

    /// What the watch is told depends on the kept session as well as the state: a session the
    /// instance names only now becomes one the watch can be handed.
    private func tellWatch() {
        // A session kept from before local mode is never handed: the watch is told there is none.
        if isLocal || erasedLocal { return watch.publish(["v": Handover.version]) }
        watch.publish(Handover.state(session: session, origin: storedInstance?.origin.absoluteString))
    }

    private func remember(_ me: Me) {
        session.remember(userId: me.id, displayName: me.displayName, media: me.media)
        tellWatch()
        displayName = me.displayName
        media = me.media
    }

    /// Signed in once the instance names who `token` belongs to; a token it refuses is dropped.
    private func open(token: String, at instance: Instance) async {
        switch await me(token: token, at: instance, using: http) {
        case .success(let me):
            remember(me)
            state = .signedIn(Account(userId: me.id, instance: instance, token: token))
        case .failure(.unavailable):
            // The token stays: the next try, or the next launch, may reach the instance. The tap
            // does not: that try asks again.
            consent.forget(at: instance)
            fail(.unavailable)
        case .failure(let failure):
            forget()
            consent.forget(at: instance)
            // The account the token was for is dropped, so the loops it looked at go as at sign-out.
            Loops.removeAll(in: loopsFolder)
            await logout(token: token, at: instance, using: http)
            fail(failure)
        }
    }

    /// Signed out at once; the server is told after, and a failure there changes nothing here.
    func signOut() async {
        // A deletion under way ends the session itself.
        guard case .signedIn(let account) = state, !deleting else { return }
        forget()
        consent.forget(at: account.instance)
        // What the tools remember is health data kept for this account only: it goes with it.
        ToolMemoryFile.remove(userId: account.userId, origin: account.instance.origin, in: storeFolder)
        // The loops seen tell which exercises this person looked at: they go too, and a fetch still
        // out cannot bring one back.
        loops?.close()
        Loops.removeAll(in: loopsFolder)
        state = .signedOut(nil)
        await logout(token: account.token, at: account.instance, using: http)
    }

    /// Whether a séance is open: deleting the account waits for it to end, as a sign-out does.
    var hasOpenSession: Bool { (try? store?.activeSession()) != nil }

    /// How « Supprimer mon compte » ended.
    enum Deletion {
        case deleted, failed, sessionOpen
        /// The instance answered for another account than the signed-in one.
        case wrongAccount
    }

    /// « Supprimer mon compte »: the instance deletes the account, then this phone erases its copy
    /// and opens the first screen. A failure, or no answer, erases nothing.
    func deleteAccount() async -> Deletion {
        guard case .signedIn(let account) = state, !deleting else { return .failed }
        if hasOpenSession { return .sessionOpen }
        deleting = true
        defer { deleting = false }
        let answer = await BelayCore.deleteAccount(
            userId: account.userId, token: account.token, at: account.instance, using: http, recordingIn: DeletionRecord(defaults: defaults))
        if answer == .wrongAccount { return .wrongAccount }
        guard answer == .deleted else { return .failed }
        // The account captured at the tap, whatever the screen shows now: its files are its own.
        eraseDeleted(account, elsewhere: false)
        return .deleted
    }

    /// Everything of a deleted account on this phone goes: its store with its side files and the
    /// tools' memory, the loops, the token, its id and address, and the consent kept for its
    /// instance; what Belay wrote into Santé stays. The watch is told of no session from the start.
    /// The account is recorded as to erase before any id goes, and stays recorded until its files
    /// are marked: a kill, or a mark that fails, is finished by a later launch.
    private func eraseDeleted(_ account: Account, elsewhere: Bool) {
        let instance = account.instance
        // An export file left by a share sheet still up goes with the account's data, and only it.
        ExportFolder(holder: account.userId).sweep()
        DeletedAccountErase.begin(userId: account.userId, origin: instance.origin, defaults: defaults)
        // The phone moved on meanwhile, to a sign-out or another account: only this account's own
        // files go, and nothing of the session or the screen now in place.
        switch DeletedAccountErase.scope(deleted: Self.holder(account), current: inPlace(for: account).map(Self.holder)) {
        case .whole: break
        case .filesOnly: return eraseFiles(of: account)
        case .later: return
        }
        erasedLocal = true
        // Closes the store first: an open connection would write its side files back.
        state = .signedOut(nil)
        if !DeletedAccountErase.finish(in: storeFolder, defaults: defaults) {
            Self.log.error("deleted account's files not marked: tried again at the next launch")
        }
        // The token goes all the same: it names an account that no longer exists.
        forget()
        defaults.removeObject(forKey: StoredInstance.key)
        consent.forget(at: instance)
        Loops.removeAll(in: loopsFolder)
        tellWatch()
        deletedElsewhere = elsewhere
    }

    /// The files and loops of `account`, recorded as deleted, while the phone has moved on to a
    /// sign-out or another person.
    private func eraseFiles(of account: Account) {
        if !DeletedAccountErase.finish(in: storeFolder, defaults: defaults) {
            Self.log.error("deleted account's files not marked: tried again at the next launch")
        }
        Loops.remove(userId: account.userId, origin: account.instance.origin, in: loopsFolder)
    }

    /// The account in place when `deleted`'s erase runs: itself while still signed in, else the
    /// one whose store is open, else the one signed in.
    private func inPlace(for deleted: Account) -> Account? {
        if case .signedIn(deleted) = state { return deleted }
        if let openedFor { return openedFor }
        if case .signedIn(let other) = state { return other }
        return nil
    }

    private static func holder(_ account: Account) -> DeletedAccountErase.Holder {
        .init(userId: account.userId, instance: account.instance, token: account.token)
    }

    /// Drops the token and the id; the instance stays, so the field shows it at the next sign-in.
    /// A token the Keychain fails to drop is still never restored: the sign-out is marked first.
    private func forget() {
        displayName = nil
        media = false
        do {
            try session.drop()
        } catch {
            Self.log.error("token not dropped: \(String(describing: error), privacy: .public)")
        }
    }

    private func fail(_ failure: SignInFailure) {
        Self.log.info("sign-in ended: \(String(describing: failure), privacy: .public)")
        state = .signedOut(failure)
    }
}

/// The system's sign-in sheet on a start address, answering with the callback it was sent to.
protocol SignInSheet {
    func open(_ url: URL) async -> Result<URL, SignInFailure>
}

/// A private sheet: no cookie of the identity provider outlives it, so signing out of the app is
/// complete, and iOS shows no consent alert before opening it.
final class SystemSignInSheet: NSObject, SignInSheet, ASWebAuthenticationPresentationContextProviding {
    // Kept alive until the sheet answers: the system drops a session nobody holds.
    private var session: ASWebAuthenticationSession?
    /// The window the sheet rises over, found before it starts.
    private var window: UIWindow?

    func open(_ url: URL) async -> Result<URL, SignInFailure> {
        guard session == nil, let window = Self.keyWindow() else { return .failure(.failed) }
        self.window = window
        defer {
            session = nil
            self.window = nil
        }
        return await withCheckedContinuation { continuation in
            // Sendable and off the main actor: the system may answer on any queue.
            let session = ASWebAuthenticationSession(
                url: url, callback: .customScheme(SignInFlow.callbackScheme)
            ) { @Sendable callback, error in
                if let callback { return continuation.resume(returning: .success(callback)) }
                let cancelled = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
                continuation.resume(returning: .failure(cancelled ? .cancelled : .failed))
            }
            session.prefersEphemeralWebBrowserSession = true
            session.presentationContextProvider = self
            self.session = session
            if !session.start() { continuation.resume(returning: .failure(.failed)) }
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        // Set before the session starts and cleared only once it has answered.
        window!
    }

    private static func keyWindow() -> UIWindow? {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        return windows.first(where: \.isKeyWindow) ?? windows.first
    }
}
