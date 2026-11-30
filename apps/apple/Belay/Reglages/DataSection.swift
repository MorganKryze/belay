import BelayCore
import os
import SwiftUI
import UIKit

/// Réglages › Données: « Exporter mes données », one file of « tes données Belay ».
struct DataSection: View {
    let account: AccountModel

    var body: some View {
        Section {
            NavigationLink {
                ExportView(account: account)
            } label: {
                // Compte's row: at accessibility sizes the title goes under its symbol, whole.
                LinkRow(title: "Exporter mes données", symbol: "square.and.arrow.up", trailing: nil)
            }
            .accessibilityIdentifier("data-export")
        } header: {
            Text("Données", tableName: "Reglages").textCase(nil).foregroundStyle(.ink)
        }
        .listRowBackground(Color.surface)
    }
}

/// « Exporter »: how fresh this phone's copy is, with « Synchroniser d’abord » while it may miss
/// what the server holds (A19), the one file, then the share sheet. The file is built from the
/// store, offline; it counts as exported only once the share sheet says it went somewhere.
struct ExportView: View {
    let account: AccountModel
    @State private var freshness: ExportFreshness?
    @State private var syncing = false
    @State private var sharing: SharedFile?
    @State private var outcome: ExportOutcome?

    private static let log = Logger(subsystem: "cloud.libresoftware.belay", category: "export")

    var body: some View {
        List {
            Section {
                state
                // What became of the last export, said where the page starts.
                if let outcome {
                    result(outcome)
                        .font(.subheadline)
                        .foregroundStyle(.ink)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
            }
            .listRowBackground(Color.surface)
            Section {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Image(systemName: "doc").foregroundStyle(.muted).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Tes données Belay", tableName: "Reglages").foregroundStyle(.ink)
                        Text("Tout, pour réimporter dans Belay", tableName: "Reglages")
                            .font(.subheadline)
                            .foregroundStyle(.muted)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .accessibilityElement(children: .combine)
            } header: {
                Text("Un fichier", tableName: "Reglages").textCase(nil).foregroundStyle(.ink)
            } footer: {
                Text(
                    "Il contient tes données de santé\u{202F}: garde-le en lieu sûr. Rien ne passe par le serveur, même hors ligne.",
                    tableName: "Reglages")
                .font(.footnote)
                .foregroundStyle(.muted)
            }
            .listRowBackground(Color.surface)
        }
        .belayList()
        .background { Wall() }
        .navigationTitle(Text("Exporter", tableName: "Reglages"))
        .safeAreaInset(edge: .bottom) {
            Button(action: export) {
                Text("Exporter", tableName: "Reglages").frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .padding()
            .accessibilityIdentifier("export-share")
        }
        // A sheet swiped away may not reach the share sheet's own handler: still no export.
        // The file goes once the sheet is done, whatever came of it: it holds health data.
        .sheet(item: $sharing, onDismiss: {
            account.exportFolder.sweep()
            if outcome == nil { outcome = .cancelled }
        }) { file in
            ShareSheet(url: file.url) { completed, error in
                if let error {
                    Self.log.error("export not shared: \(error.localizedDescription, privacy: .public)")
                }
                outcome = account.exportFolder.finish(file.url, completed: completed, error: error)
                sharing = nil
            }
            .ignoresSafeArea()
        }
        .onAppear(perform: read)
    }

    @ViewBuilder private var state: some View {
        if account.isLocal {
            line(
                "iphone", Text("Tout ce qui est sur cet iPhone", tableName: "Reglages"),
                Text("Mode local\u{202F}: c’est ta seule copie, avec la sauvegarde de l’iPhone.", tableName: "Reglages"))
                .accessibilityIdentifier("export-state")
        } else if let freshness, !freshness.behind, let at = freshness.lastSync.flatMap(Self.date) {
            line(
                "checkmark.circle", Text("À jour", tableName: "Reglages"),
                synced(at))
                .accessibilityIdentifier("export-state")
        } else {
            line(
                "clock.arrow.circlepath",
                Text("Ce fichier contient ce que cet appareil connaît au \(Date().formatted(.dateTime.day().month(.wide))).", tableName: "Reglages"),
                waiting)
                .accessibilityIdentifier("export-state")
            Button {
                Task {
                    syncing = true
                    await account.syncNow()
                    syncing = false
                    read()
                }
            } label: {
                Label {
                    Text("Synchroniser d’abord", tableName: "Reglages")
                } icon: {
                    if syncing { ProgressView() } else { Image(systemName: "arrow.triangle.2.circlepath") }
                }
                .foregroundStyle(.ink)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            .disabled(syncing)
            .accessibilityIdentifier("export-sync-first")
        }
    }

    /// When the last complete sync landed: its time today, its day and time before.
    private func synced(_ at: Date) -> Text {
        let time = at.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDateInToday(at) {
            return Text("Synchronisé à \(time)", tableName: "Reglages")
        }
        return Text("Synchronisé le \(at.formatted(.dateTime.day().month(.wide))) à \(time)", tableName: "Reglages")
    }

    private var waiting: Text {
        switch freshness?.queued ?? 0 {
        case 0: Text("Rien n’est encore synchronisé avec le serveur.", tableName: "Reglages")
        case let count: Text("\(count) saisies attendent d’être envoyées.", tableName: "Reglages")
        }
    }

    private func result(_ outcome: ExportOutcome) -> some View {
        Group {
            switch outcome {
            case .done: Text("Fichier exporté.", tableName: "Reglages")
            case .cancelled: Text("Rien n’a été exporté\u{202F}: le partage a été fermé.", tableName: "Reglages")
            case .failed:
                Text("Export impossible\u{202F}: cet appareil n’a pas pu écrire le fichier. Réessaie.", tableName: "Reglages")
            }
        }
        .accessibilityIdentifier("export-result")
    }

    private static func date(_ text: String) -> Date? { ISO8601DateFormatter.withMilliseconds.date(from: text) }

    private func read() {
        do {
            freshness = try account.exportFreshness()
        } catch {
            Self.log.error("freshness not read: \(AccountStore.logLabel(error), privacy: .public)")
        }
    }

    /// The file is written where the share sheet can take it, under its plain name.
    private func export() {
        outcome = nil
        do {
            guard let built = try account.buildExport() else { return outcome = .failed }
            sharing = SharedFile(url: try account.exportFolder.write(built))
        } catch {
            Self.log.error("export not built: \(AccountStore.logLabel(error), privacy: .public)")
            outcome = .failed
        }
    }

    private func line(_ symbol: String, _ title: Text, _ detail: Text) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol).foregroundStyle(.ink).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                title.foregroundStyle(.ink).fixedSize(horizontal: false, vertical: true)
                detail.font(.subheadline).foregroundStyle(.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct SharedFile: Identifiable {
    let url: URL
    var id: URL { url }
}

/// The system share sheet on one file, telling whether it went somewhere, was dismissed, or failed.
struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    let done: (Bool, (any Error)?) -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        sheet.completionWithItemsHandler = { _, completed, _, error in done(completed, error) }
        return sheet
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
