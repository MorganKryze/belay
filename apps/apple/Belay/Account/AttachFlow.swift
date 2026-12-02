import BelayCore
import os
import Synchronization
import SwiftUI

/// « Connecter à un serveur » in local mode: the address, the instance's notice, its sign-in, then
/// what this iPhone would send and what the account already holds, and « Envoyer ». Leaving before
/// « Envoyer », or any step failing, ends the session the sign-in opened: nothing else changes.
@MainActor @Observable
final class AttachFlow {
    enum Step: Equatable {
        /// A séance is open: said before the address, nothing asked.
        case busy
        case address
        /// Signed in: the account pulled, then the preview counted.
        case preparing
        case preview(AttachPlan)
        /// Changes the server holds, out of how many.
        case sending(sent: Int, total: Int)
        /// A séance opened meanwhile: the attach waits for its end.
        case waiting
        case refused([AttachRefusal])
        /// Offline or failing: the next launch goes on.
        case later
        /// The notice, the sign-in or the account stopped it: nothing left this phone.
        case nothingSent
        /// The account stopped it after some batches went: those are on it, the rest stays here.
        case partlySent
        case done
    }

    private(set) var step: Step
    /// Why the address was not taken, or why the sign-in did not end.
    private(set) var addressProblem: InstanceError?
    private(set) var signInFailure: SignInFailure?
    /// The address is being checked or the sign-in is open.
    private(set) var checking = false
    private(set) var instance: Instance?
    /// The refused changes as a person names them, read from this iPhone's records.
    private(set) var refusedNames: [RefusedName] = []

    private unowned let account: AccountModel
    private let local: LocalAccount
    private var attach: Attach?
    private var userId: String?
    private var consent: AttachConsent?

    private static let log = Logger(subsystem: "cloud.libresoftware.belay", category: "attach")

    init(account: AccountModel, local: LocalAccount, busy: Bool) {
        self.account = account
        self.local = local
        step = busy ? .busy : .address
    }

    /// The host the screens name.
    var host: String { instance?.origin.host() ?? "" }

    /// Changes are going out or the finish holds the store: nothing may leave the screen.
    var running: Bool {
        if case .sending = step { true } else { false }
    }

    func submit(_ address: String) async {
        guard !checking, step == .address else { return }
        checking = true
        addressProblem = nil
        signInFailure = nil
        switch await account.checkAddress(address) {
        case .failure(let problem):
            addressProblem = problem
        case .success(let checked):
            instance = checked
            await account.askAttachConsent(at: checked, for: self)
        }
        checking = false
    }

    /// « Refuser » on the notice: back to the address, nothing kept.
    func refused() {
        instance = nil
    }

    /// « J'accepte »: the instance's sign-in, then the account named, the consent recorded, the
    /// account pulled and the preview counted.
    func signIn(at instance: Instance) async {
        guard step == .address else { return }
        checking = true
        defer { checking = false }
        let attach = account.makeAttach(at: instance)
        switch await account.authorizeAttach(at: instance, marking: attach) {
        case .failure(let failure):
            signInFailure = failure
            return
        case .success:
            break
        }
        self.attach = attach
        step = .preparing
        guard case .success(let me) = await attach.identity() else { return stop(.nothingSent) }
        account.rememberForAttach(me)
        userId = me.id
        guard let recorded = await attach.recordConsent(userId: me.id, keeper: account.consentKeeper) else {
            return stop(.nothingSent)
        }
        consent = recorded
        // Every stop before « Envoyer » has cancelled: nothing resumes, nothing left the phone.
        if await attach.openPreview(userId: me.id) != nil { return stop(.nothingSent) }
        let plan: AttachPlan
        do {
            guard let store = account.store else { return stop(.nothingSent) }
            plan = try attach.plan(local: store, userId: me.id)
        } catch {
            Self.log.error("attach preview not counted: \(AccountStore.logLabel(error), privacy: .public)")
            return stop(.nothingSent)
        }
        // Nothing would reach the account: no preview to read, the account opens. The counts
        // leave out the profile, the target, notes and removed rows, so they cannot tell.
        if plan.changes == 0 && plan.overlap.isEmpty { return await send() }
        step = .preview(plan)
    }

    /// A step before « Envoyer » failed: said at once; the session ends behind it, its token
    /// forgotten before the logout, which may never answer.
    private func stop(_ outcome: Step) {
        step = outcome
        end()
    }

    /// The mark, the token and, before the server recorded it, the kept tap go.
    private func end() {
        guard let attach else { return }
        let (userId, keeper) = (userId, consent == nil ? account.consentKeeper : nil)
        Task { await attach.cancel(userId: userId, keeper: keeper) }
    }

    /// « Envoyer », « Réessayer maintenant », or « Abandonner ces saisies » once confirmed.
    func send(abandoning: Bool = false) async {
        guard let attach, let instance, let userId, !running else { return }
        step = .sending(sent: 0, total: 0)
        let went = Mutex(false)
        let result = await account.runAttach(
            attach, at: instance, userId: userId, consent: consent, abandoning: abandoning,
            progress: { [weak self] sent, total in
                if sent > 0 { went.withLock { $0 = true } }
                Task { @MainActor in
                    guard let self, case .sending = self.step else { return }
                    self.step = .sending(sent: sent, total: total)
                }
            })
        switch result {
        case .done: step = .done
        case .busy: step = .waiting
        case .refused(let held):
            let rows = try? account.store?.exportRows()
            refusedNames = held.map { Self.name($0, rows: rows) }
            step = .refused(held)
        // Only a launch's resume is held; a run from this screen never is, and would resume later.
        case .stopped(.offline), .stopped(.failed), .held: step = .later
        case .stopped: step = went.withLock { $0 } ? .partlySent : .nothingSent
        }
    }

    /// One refused change: what it is, then its day, its séance's name, or its exercise and number.
    struct RefusedName: Equatable {
        let title: String
        let detail: String?
    }

    static func name(_ refusal: AttachRefusal, rows: ExportFile.Rows?) -> RefusedName {
        let title = kindName(refusal.kind)
        switch refusal.kind {
        case "workout":
            let w = rows?.workouts.first { $0.id == refusal.key }
            let name = w.map { $0.sessionName.value ?? $0.sessionCode }
            let day = w.flatMap { BodyText.date(String($0.startedAt.prefix(10))) }.map(ImportView.longDate)
            return RefusedName(title: title, detail: [name, day].compactMap { $0 }.joined(separator: " · ").nilIfEmpty)
        case "set":
            guard let set = rows?.sets.first(where: { $0.id == refusal.key }) else { return RefusedName(title: title, detail: nil) }
            let row = rows?.sets.filter { $0.workoutId == set.workoutId && $0.slotIndex == set.slotIndex && !$0.removed }
                .sorted { $0.position < $1.position } ?? []
            let number = (row.firstIndex { $0.id == set.id } ?? 0) + 1
            let exercise = BundledLibrary.library.exercise(set.exerciseId)?.name ?? set.exerciseId
            return RefusedName(title: title, detail: String(localized: "\(exercise), série \(number)", table: "Account"))
        default:
            // A day's record: its key ends with the day.
            let day = BodyText.date(String(refusal.key.suffix(10))).map(ImportView.longDate)
            return RefusedName(title: title, detail: day)
        }
    }

    /// The change's kind, singular as the server names it, in plain words.
    static func kindName(_ kind: String) -> String {
        switch kind {
        case "weight": String(localized: "Pesée", table: "Reglages")
        case "measure": String(localized: "Mensuration", table: "Reglages")
        case "intake": String(localized: "Apport", table: "Reglages")
        case "supplement": String(localized: "Complément", table: "Reglages")
        case "supplementLog": String(localized: "Prise de complément", table: "Reglages")
        case "annotation": String(localized: "Note", table: "Reglages")
        case "steps": String(localized: "Pas", table: "Reglages")
        case "activity": String(localized: "Activité", table: "Reglages")
        case "workout": String(localized: "Séance", table: "Reglages")
        case "set": String(localized: "Série", table: "Reglages")
        case "program": String(localized: "Programme", table: "Reglages")
        case "programSession": String(localized: "Séance de programme", table: "Reglages")
        case "programSlot": String(localized: "Exercice de programme", table: "Reglages")
        case "activeProgram": String(localized: "Programme suivi", table: "Reglages")
        case "target": String(localized: "Objectif", table: "Reglages")
        case "profile": String(localized: "Profil", table: "Reglages")
        default: String(localized: "Saisie", table: "Account")
        }
    }

    /// « Pas maintenant », the ✕, « Les garder sur ce téléphone »: the session ends and the
    /// screen goes. After a stop that resumes at the next launch, the session stays for it.
    func leave() {
        guard !running else { return }
        let ends: Bool
        switch step {
        case .later, .waiting, .done, .nothingSent, .partlySent, .busy: ends = false
        case .address, .preparing, .preview, .refused, .sending: ends = true
        }
        account.closeAttach()
        if ends { end() }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
