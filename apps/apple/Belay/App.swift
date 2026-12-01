import BelayActivity
import BelayCore
import SwiftUI
import os

@main
struct BelayApp: App {
    @State private var account: AccountModel
    /// Lives as long as the app: a lock-screen tap may launch it in the background, with no scene.
    @State private var activity: LiveActivityController
    @Environment(\.scenePhase) private var scenePhase
    /// Whether the app has been in front: its first time is the launch, whose run checks the
    /// version already, so only a later one is a return.
    @State private var wasActive = false
    @AppStorage(DevicePrefs.theme.key) private var theme = DevicePrefs.theme.initial

    init() {
        DisplayType.register()
        DisplayType.styleBars()
        // A share sheet killed with the app left its file behind: it holds health data.
        ExportFolder().sweep()
        let account = Self.launchAccount()
        _account = State(initialValue: account)
        // Set before any intent runs: iOS runs the lock screen's buttons in this process.
        LockScreen.install(StoreLockScreen(account: account))
        _activity = State(initialValue: LiveActivityController(account: account))
    }

    /// The person's account, holding the link to the paired watch; in a debug build, the UI
    /// tests' fixture when the launch asks for it, with its own recording link or none.
    private static func launchAccount() -> AccountModel {
        #if DEBUG
            if let fixture = Fixture.account() {
                // The UI tests drive the app with no motion: every wait for an animation to settle
                // is time the suite spends idle.
                UIView.setAnimationsEnabled(false)
                return fixture
            }
        #endif
        // A request from the watch can launch the app in the background, so the link starts here,
        // before any scene. It answers from the account made next, which holds it.
        weak var made: AccountModel?
        let account = AccountModel(watch: WatchLink.start { made?.watchReply() ?? [:] })
        made = account
        return account
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if account.opensTheApp {
                    if account.sealed {
                        // The attach's finish holds the local store: no screen opens it meanwhile.
                        AttachFinishing()
                    } else if let store = account.store {
                        // Another account's store is another shell: nothing of the last one stays.
                        RootView(store: store, account: account).id(ObjectIdentifier(store))
                    } else {
                        StoreProblemView(account: account)
                    }
                } else {
                    WelcomeView(account: account)
                }
            }
            #if DEBUG
                .overlay(alignment: .topLeading) {
                    if Fixture.isOn {
                        Fixture.NetworkProbe()
                        Fixture.HealthReadsProbe()
                        Fixture.LocalFilesProbe()
                    }
                    if Fixture.isOn, let store = account.store {
                        Fixture.QueueProbe(store: store)
                        Fixture.ActiveSessionProbe(store: store)
                        Fixture.LoopProbe()
                        Fixture.SummaryProbe(store: store)
                        Fixture.ActiveProbe(store: store)
                        Fixture.HistoryProbe(store: store)
                        Fixture.ProfileProbe(store: store)
                        Fixture.PullOnLeave(store: store)
                        Fixture.OutboxProbe(store: store)
                        Fixture.VersionChecksProbe()
                        Fixture.WebDataProbe()
                    }
                    // Signed out too: the test reads what the watch is told after the sign-out.
                    if let watch = Fixture.recordedWatch {
                        Fixture.WatchProbe(watch: watch, account: account)
                    }
                }
                .environment(\.contrastIncreased, Fixture.contrastIncreased)
            #endif
            .task { await account.finishSignIn() }
            // The attach covers the whole app, presented from here: the shell under it goes while
            // the finish holds the store, and nothing behind it is reachable.
            .fullScreenCover(isPresented: Binding(
                get: { account.attach != nil },
                set: { shown in if !shown { account.attach?.leave() } }
            )) {
                if let flow = account.attach { AttachView(account: account, flow: flow) }
            }
            // An account already in the app whose instance asks consent: a sheet over the app that
            // cannot be pulled down; only « J'accepte » or « Refuser » closes it.
            .sheet(isPresented: Binding(
                get: { account.opensTheApp && account.appConsent != nil },
                set: { shown in if !shown { account.dismissConsent() } }
            )) {
                if let ask = account.appConsent {
                    NavigationStack { ConsentView(account: account, ask: ask) }
                        .interactiveDismissDisabled()
                }
            }
            .task { await Self.eraseOldWebData() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    if wasActive { account.returned() } else { account.refresh() }
                    wasActive = true
                }
                Self.apply(theme)
            }
            .onChange(of: theme, initial: true) { _, theme in Self.apply(theme) }
            .onReceive(NotificationCenter.default.publisher(for: UIContentSizeCategory.didChangeNotification)) { _ in
                DisplayType.styleBars()
            }
        }
    }
}

extension BelayApp {
    /// The old app's web data, erased at the first launch after the update. A debug build runs the
    /// same erase, so the UI tests prove the one a release ships; only the fixture's plant holds it
    /// for one launch, to leave that data on the phone first.
    private static func eraseOldWebData() async {
        #if DEBUG
            if Fixture.holdsOldWebData { return await Fixture.plantOldWebData() }
        #endif
        await noteForTests(OldAppData.eraseOnce())
    }

    /// What the erase did, for the UI tests' probe in a debug build; nothing in a release.
    private static func noteForTests(_ outcome: OldAppData.Outcome) async {
        #if DEBUG
            await Fixture.record(outcome)
        #endif
    }

    /// The theme on every window, so sheets and alerts take it with the screens; Système leaves
    /// the iPhone's own.
    @MainActor static func apply(_ theme: DevicePrefs.Theme) {
        let style: UIUserInterfaceStyle =
            switch theme {
            case .light: .light
            case .dark: .dark
            case .system: .unspecified
            }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows { window.overrideUserInterfaceStyle = style }
        }
    }
}

/// Signed in, but the account's records did not open on this phone: one sentence and a retry.
private struct StoreProblemView: View {
    let account: AccountModel

    var body: some View {
        // On a solid row: body text never sits on the wall.
        List {
            Text("Tes séances ne s’ouvrent pas sur ce téléphone. Réessaie.", tableName: "Account")
                .foregroundStyle(.ink)
                .listRowBackground(Color.surface)
            FootRow { retry }
        }
        .belayList()
        .footActions { retry }
    }

    private var retry: some View {
        PrimaryButton(title: "Réessayer", place: .foot, tableName: "Account", action: account.openStore)
            .accessibilityIdentifier("store-retry")
    }
}

/// The lock screen's buttons, on the signed-in account's own store: the one the screens use, so
/// a tap and the screen never write through two connections. No account open, nothing written.
private nonisolated struct StoreLockScreen: LockScreenHandler {
    let account: AccountModel

    private static let log = Logger(subsystem: "cloud.libresoftware.belay", category: "lock-screen")

    func logShown(workoutId: String, place: SetPlace) async -> Bool {
        await run { try LockScreenActions.logShown(place, workoutId: workoutId, using: $0) }
    }

    func addThirty(workoutId: String) async -> Bool {
        await run { try LockScreenActions.addThirty(workoutId: workoutId, using: $0) }
    }

    @MainActor private func run(_ write: (SessionActions) throws -> Bool) -> Bool {
        guard let store = account.store else { return false }
        let actions = SessionActions(
            store: store, library: BundledLibrary.library, stops: DevicePrefs.pauseStops.value, now: { Date() },
            newId: { UUIDv7.make(at: $0) })
        do {
            let wrote = try write(actions)
            if wrote { account.didWrite() }
            return wrote
        } catch {
            Self.log.error("lock-screen write failed: \(AccountStore.logLabel(error), privacy: .public)")
            return false
        }
    }
}
