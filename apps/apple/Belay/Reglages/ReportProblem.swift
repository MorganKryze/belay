import BelayCore
import SwiftUI

/// Réglages' « Signaler un problème »: the row, and the sheet it opens.
struct ReportProblemSection: View {
    let account: AccountModel
    @State private var asking = false

    var body: some View {
        Section {
            Button { asking = true } label: {
                Label { Text("Signaler un problème", tableName: "Reglages") } icon: {
                    Image(systemName: "exclamationmark.bubble")
                }
                .foregroundStyle(.ink)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("reglages-report")
            // On the row, as Confidentialité's: a sheet on the section does not open from a list.
            .sheet(isPresented: $asking) { ReportSheet(account: account) }
        } header: {
            Text("Aide", tableName: "Reglages").textCase(nil).foregroundStyle(.ink)
        }
        .listRowBackground(Color.surface)
    }
}

/// GitHub, a mail, or « Annuler ». The issue carries only the version and the platform. The mail
/// goes where the instance's notice says, read as the sheet opens: while it reads, neither the
/// mail nor a line shows; unread, a line says to try again; with nowhere to write, a line says so
/// instead of the choice.
private struct ReportSheet: View {
    let account: AccountModel
    @State private var mail: Reading = .reading
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    private enum Reading: Equatable {
        case reading, failed
        case read(Report.MailChoice?)
    }

    private static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    var body: some View {
        NavigationStack {
            List {
                SheetTitle(title: Text("Signaler un problème", tableName: "Reglages"))
                Section {
                    choice(
                        Text("Sur GitHub", tableName: "Reglages"), note: Text("Compte GitHub nécessaire", tableName: "Reglages"),
                        opens: Text("S’ouvre dans Safari", tableName: "Reglages"), id: "report-github"
                    ) { open(Report.issueURL(version: Self.version)) }
                    if case let .read(choice?) = mail {
                        self.choice(
                            Text("Par e-mail", tableName: "Reglages"), note: nil,
                            opens: choice.isPage
                                ? Text("S’ouvre dans Safari", tableName: "Reglages") : Text("S’ouvre dans Mail", tableName: "Reglages"),
                            id: "report-mail"
                        ) { open(choice.url) }
                    }
                    if let line {
                        line.font(.subheadline).foregroundStyle(.muted).accessibilityIdentifier("report-line")
                    }
                } footer: {
                    Text(
                        "Rien de personnel n’est joint\u{202F}: seulement la version de Belay et «\u{202F}iPhone\u{202F}».",
                        tableName: "Reglages")
                        .font(.footnote)
                        .foregroundStyle(.muted)
                        .accessibilityIdentifier("report-footer")
                }
            }
            .listStyle(.insetGrouped)
            .sheetWithoutBar()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // The glass ✕ of the other sheets: a word in the bar keeps its size.
                    Button(role: .close) { dismiss() }
                        .accessibilityLabel(Text("Annuler", tableName: "Reglages"))
                        .accessibilityIdentifier("report-cancel")
                }
            }
        }
        .presentationDetents([.large])
        .task(read)
    }

    /// The line the mail's reading leaves, if any.
    private var line: Text? {
        switch mail {
        case .reading, .read(.some): nil
        case .failed: Text("Les coordonnées de l’instance n’ont pas pu être lues. Réessaie dans un instant.", tableName: "Reglages")
        case .read(nil):
            account.isLocal
                ? Text("Cette version de Belay ne donne pas d’adresse e-mail.", tableName: "Reglages")
                : Text("Cette instance ne donne pas d’adresse e-mail.", tableName: "Reglages")
        }
    }

    /// A choice that leaves the app: its name, a note under it, and the arrow and hint saying where
    /// it opens.
    private func choice(_ title: Text, note: Text?, opens: Text, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    title.foregroundStyle(.ink)
                    if let note { note.font(.subheadline).foregroundStyle(.muted) }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                Image(systemName: "arrow.up.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.muted)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityHint(opens)
        .accessibilityIdentifier(id)
    }

    private func read() async {
        let subject = String(localized: "Problème dans Belay", table: "Reglages")
        let body = String(localized: "Belay \(Self.version)\niPhone\n\nCe qui s’est passé\u{202F}:\n", table: "Reglages")
        guard let source = await account.reportSource() else { return mail = .failed }
        mail = .read(Report.mailChoice(from: source, subject: subject, body: body))
    }

    private func open(_ url: URL) {
        #if DEBUG
            // Safari and Mail draw out of the app: the tests read the address that was opened.
            if Fixture.active {
                Fixture.shownPage.withLock { $0 = url.absoluteString }
                return
            }
        #endif
        openURL(url)
    }
}

extension Report.MailChoice {
    var url: URL {
        switch self {
        case let .mail(url), let .page(url): url
        }
    }

    var isPage: Bool {
        if case .page = self { true } else { false }
    }
}
