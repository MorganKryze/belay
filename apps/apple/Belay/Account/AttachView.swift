import BelayCore
import SwiftUI

extension EnvironmentValues {
    /// An attach is sending this iPhone's data: no séance starts until it ends.
    @Entry var attaching = false
    /// A resume at launch the instance's contract version held: who must update.
    @Entry var attachHeld: VersionAnswer?
}

/// The attach's screen, covering the whole app: the address, the notice, then « Avant d'envoyer »
/// with this iPhone's counts beside the account's, the values both sides hold, « Envoyer » and
/// « Pas maintenant », the progress, and the outcome, said once.
struct AttachView: View {
    let account: AccountModel
    let flow: AttachFlow
    @State private var address = ""
    @State private var abandoning = false
    @State private var exporting = false
    @FocusState private var typing: Bool
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        NavigationStack {
            Group {
                if account.sealed {
                    AttachFinishing()
                } else {
                    content
                }
            }
            .background { Wall() }
            .toolbar {
                if !flow.running && !account.sealed {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(role: .close) { flow.leave() }
                            .accessibilityLabel(Text("Fermer", tableName: "Account"))
                            .accessibilityIdentifier("attach-close")
                    }
                }
            }
            .navigationDestination(isPresented: Binding(
                get: { account.consentAsk?.next == .attach },
                set: { shown in if !shown { Task { await account.refuseConsent() } } }
            )) {
                if let ask = account.consentAsk { ConsentView(account: account, ask: ask) }
            }
        }
        .interactiveDismissDisabled()
        .sheet(isPresented: $exporting) { NavigationStack { ExportView(account: account) } }
        .onChange(of: flow.step) { _, step in announce(step) }
    }

    @ViewBuilder private var content: some View {
        switch flow.step {
        case .busy:
            outcome(
                symbol: "figure.strengthtraining.traditional", id: "attach-busy",
                Text("Termine ta séance d’abord", tableName: "Account"),
                Text("Tes données pourront partir vers un serveur une fois ta séance terminée.", tableName: "Account"))
        case .address: addressStep
        case .preparing:
            ProgressView { Text("Lecture de ton compte…", tableName: "Account") }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("attach-preparing")
        case .preview(let plan): preview(plan)
        case .sending(let sent, let total): sending(sent, total)
        case .waiting:
            outcome(
                symbol: "figure.strengthtraining.traditional", id: "attach-waiting",
                Text("Termine ta séance d’abord\u{202F}: l’envoi reprendra", tableName: "Account"), nil)
        case .refused(let held): refused(held)
        case .later: later
        case .nothingSent:
            outcome(
                symbol: "iphone", id: "attach-nothing",
                Text("Rien n’a été envoyé\u{202F}: tes données restent sur ce téléphone", tableName: "Account"), nil)
        case .partlySent:
            outcome(
                symbol: "iphone", id: "attach-partly",
                Text("Une partie a été envoyée\u{202F}; le reste reste sur ce téléphone", tableName: "Account"), nil)
        case .done:
            outcome(
                symbol: "checkmark.circle", id: "attach-done",
                Text("Tes données sont sur \(flow.host)", tableName: "Account"), nil)
        }
    }

    // MARK: The address

    private var addressStep: some View {
        List {
            Section {
                TextField(
                    text: $address, prompt: Text("belay.exemple.fr", tableName: "Account").foregroundStyle(.muted),
                    axis: textSize.isAccessibilitySize ? .vertical : .horizontal
                ) {
                    Text("Adresse de l’instance", tableName: "Account")
                }
                .textContentType(.URL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .focused($typing)
                .onSubmit(submit)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(.rect)
                .onTapGesture { typing = true }
                .disabled(flow.checking)
                .accessibilityLabel(Text("Adresse de l’instance", tableName: "Account"))
                .accessibilityIdentifier("attach-address")
            } footer: {
                if let problem {
                    Label {
                        Text(problem).foregroundStyle(.ink)
                    } icon: {
                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.danger)
                    }
                    .font(.subheadline)
                    .accessibilityIdentifier("attach-problem")
                } else {
                    Text(
                        "Tes données de cet iPhone iront vers ton compte sur ce serveur. Rien ne part avant que tu le confirmes.",
                        tableName: "Account"
                    )
                    .font(.subheadline)
                    .foregroundStyle(.muted)
                }
            }
            .listRowBackground(Color.surface)
            FootRow { addressFoot }
        }
        .belayList()
        .navigationTitle(Text("Connecter à un serveur", tableName: "Account"))
        .footActions { addressFoot }
        .onChange(of: address) { old, typed in
            if typed.contains(where: \.isNewline) {
                address = typed.filter { !$0.isNewline }
                submit()
            }
        }
    }

    private var problem: String? {
        guard !flow.checking else { return nil }
        if let refused = flow.addressProblem {
            return String(localized: SignInView.sentence(refused), table: "Account")
        }
        if let failure = flow.signInFailure {
            return String(localized: SignInView.sentence(failure), table: "Account")
        }
        return nil
    }

    private func submit() {
        typing = false
        Task { await flow.submit(address) }
    }

    // MARK: The preview

    private func preview(_ plan: AttachPlan) -> some View {
        let kinds = DataKind.all.filter { $0.count(plan.counts) > 0 || $0.count(plan.held) > 0 }
        return List {
            Section {
                Text("Envoyer tes données vers \(flow.host)\u{202F}?", tableName: "Account")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("attach-question")
                    .listRowBackground(Color.clear)
            }
            Section {
                ForEach(kinds, id: \.id) { kind in
                    DataCountRow(
                        kind: kind, count: kind.count(plan.counts), held: kind.count(plan.held), screen: "attach",
                        heldWhere: .account)
                }
            } header: {
                Text("Part de cet iPhone", tableName: "Account").textCase(nil).foregroundStyle(.ink)
            }
            .listRowBackground(Color.surface)
            Section {
                if plan.overlap.isEmpty {
                    Text("Rien ne sera en double\u{202F}: ce que ton compte a déjà reste tel quel.", tableName: "Account")
                        .foregroundStyle(.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                } else {
                    OverlapList(
                        values: plan.overlap, incoming: Text("celle de cet iPhone", tableName: "Account"),
                        here: Text("celle de ton compte", tableName: "Account"), screen: "attach")
                }
            }
            .listRowBackground(Color.surface)
            FootRow { previewFoot }
        }
        .belayList()
        .navigationTitle(Text("Avant d’envoyer", tableName: "Account"))
        .footActions { previewFoot }
    }

    // MARK: Sending

    private func sending(_ sent: Int, _ total: Int) -> some View {
        VStack(spacing: 16) {
            ProgressView(value: Double(sent), total: Double(max(total, 1)))
                .accessibilityHidden(true)
            Text("Envoi de tes données…", tableName: "Account")
                .font(.headline)
                .foregroundStyle(.ink)
            Text("\(sent) sur \(total)", tableName: "Account")
                .monospacedDigit()
                .foregroundStyle(.muted)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // A status: read as one, and its changes are announced.
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityIdentifier("attach-progress")
        .navigationBarBackButtonHidden()
    }

    // MARK: Foot actions

    /// The address step's « Continuer ».
    @ViewBuilder private var addressFoot: some View {
        PrimaryButton(
            title: flow.checking ? "Vérification…" : "Continuer", place: .foot, tableName: "Account",
            action: submit
        )
        .disabled(flow.checking || address.trimmingCharacters(in: .whitespaces).isEmpty)
        .accessibilityIdentifier("attach-submit")
    }

    /// « Envoyer » or « Pas maintenant ».
    @ViewBuilder private var previewFoot: some View {
        VStack(spacing: 2) {
            PrimaryButton(title: "Envoyer", place: .foot, tableName: "Account") {
                Task { await flow.send() }
            }
            .accessibilityIdentifier("attach-send")
            secondary("Pas maintenant", id: "attach-not-now") { flow.leave() }
        }
    }

    /// Keep, export or abandon the refused changes.
    @ViewBuilder private var refusedFoot: some View {
        VStack(spacing: 2) {
            PrimaryButton(title: "Les garder sur ce téléphone", place: .foot, tableName: "Account") {
                flow.leave()
            }
            .accessibilityIdentifier("attach-keep")
            secondary("Exporter", id: "attach-export") { exporting = true }
            Button(role: .destructive) { abandoning = true } label: {
                Text("Abandonner ces saisies", tableName: "Account")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 48)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.danger)
            .accessibilityIdentifier("attach-abandon")
        }
    }

    // MARK: Outcomes

    private func refused(_ held: [AttachRefusal]) -> some View {
        List {
            Section {
                ForEach(Array(flow.refusedNames.enumerated()), id: \.offset) { _, name in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: name.title).foregroundStyle(.ink)
                        if let detail = name.detail {
                            Text(verbatim: detail).font(.subheadline).foregroundStyle(.muted)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .accessibilityElement(children: .combine)
                }
            } header: {
                Text("Le serveur a refusé ces saisies", tableName: "Account").textCase(nil).foregroundStyle(.ink)
            } footer: {
                Text("Le reste n’est pas encore effacé de cet iPhone\u{202F}: rien n’est perdu.", tableName: "Account")
                    .font(.footnote).foregroundStyle(.muted)
            }
            .listRowBackground(Color.surface)
            .accessibilityIdentifier("attach-refused")
            FootRow { refusedFoot }
        }
        .belayList()
        .navigationTitle(Text("Saisies refusées", tableName: "Account"))
        .footActions { refusedFoot }
        .alert(Text("Abandonner ces saisies\u{202F}?", tableName: "Account"), isPresented: $abandoning) {
            Button(role: .cancel) {} label: { Text("Annuler", tableName: "Account") }
            Button(role: .destructive) { Task { await flow.send(abandoning: true) } } label: {
                Text("Abandonner", tableName: "Account")
            }
            .accessibilityIdentifier("attach-abandon-confirm")
        } message: {
            Text("Elles ne seront ni envoyées ni gardées sur cet iPhone.", tableName: "Account")
        }
    }

    private var later: some View {
        outcome(
            symbol: "wifi.exclamationmark", id: "attach-later",
            Text("L’envoi reprendra à la prochaine ouverture", tableName: "Account"),
            Text("Tes données restent sur ce téléphone en attendant.", tableName: "Account")
        )
    }

    private func outcome(symbol: String, id: String, _ title: Text, _ detail: Text?) -> some View {
        ScrollView {
            VStack(spacing: 12) {
                Image(systemName: symbol).font(.largeTitle).foregroundStyle(.ink).accessibilityHidden(true)
                title.font(.title3.weight(.semibold)).foregroundStyle(.ink).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail {
                    detail.foregroundStyle(.muted).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier(id)
            FootRow { outcomeFoot(id) }
        }
        .footActions { outcomeFoot(id) }
    }

    /// « OK » under an outcome; the send that waits for the next launch offers its own two.
    @ViewBuilder private func outcomeFoot(_ id: String) -> some View {
        if id == "attach-later" {
            VStack(spacing: 2) {
                PrimaryButton(title: "Réessayer maintenant", place: .foot, tableName: "Account") {
                    Task { await flow.send() }
                }
                .accessibilityIdentifier("attach-retry")
                secondary("Plus tard", id: "attach-plus-tard") { flow.leave() }
            }
        } else {
            PrimaryButton(title: "OK", place: .foot, tableName: "Account") { flow.leave() }
                .accessibilityIdentifier("attach-ok")
        }
    }

    private func secondary(_ title: LocalizedStringKey, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title, tableName: "Account")
                .font(.headline)
                .foregroundStyle(.ink)
                .frame(maxWidth: .infinity, minHeight: 48)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    /// The progress and each outcome are said as they come, focus staying where it is.
    private func announce(_ step: AttachFlow.Step) {
        let words: String
        switch step {
        case .sending(let sent, let total) where total > 0:
            words = String(localized: "\(sent) sur \(total)", table: "Account")
        case .waiting: words = String(localized: "Termine ta séance d’abord\u{202F}: l’envoi reprendra", table: "Account")
        case .later: words = String(localized: "L’envoi reprendra à la prochaine ouverture", table: "Account")
        case .nothingSent:
            words = String(localized: "Rien n’a été envoyé\u{202F}: tes données restent sur ce téléphone", table: "Account")
        case .partlySent:
            words = String(localized: "Une partie a été envoyée\u{202F}; le reste reste sur ce téléphone", table: "Account")
        case .done: words = String(localized: "Tes données sont sur \(flow.host)", table: "Account")
        default: return
        }
        AccessibilityNotification.Announcement(words).post()
    }
}

/// The attach's finish holds the local store: the app waits, saying so.
struct AttachFinishing: View {
    var body: some View {
        ProgressView { Text("Finalisation…", tableName: "Account") }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { Wall() }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.updatesFrequently)
            .accessibilityIdentifier("attach-finishing")
    }
}
