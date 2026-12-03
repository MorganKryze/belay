import BelayCore
import os
import SwiftUI
import UIKit

/// Réglages › Données: « Exporter mes données », one file of « tes données Belay », and
/// « Importer tes données », a file picked in Fichiers, previewed, then written once.
struct DataSection: View {
    let account: AccountModel
    /// The picker and the preview sheet are presented from Réglages' list (`dataImport`): a row's
    /// own presentation does not show when the list has not built that row, as at the largest sizes.
    @Binding var picking: Bool
    @Binding var picked: PickedImport?
    @Binding var result: Text?
    @State private var sessionOpen = false

    var body: some View {
        Section {
            NavigationLink {
                ExportView(account: account)
            } label: {
                // Compte's row: at accessibility sizes the title goes under its symbol, whole.
                LinkRow(title: "Exporter mes données", symbol: "square.and.arrow.up", trailing: nil)
            }
            .accessibilityIdentifier("data-export")
            Button(action: choose) {
                LinkRow(title: "Importer tes données", symbol: "square.and.arrow.down", trailing: nil)
            }
            .foregroundStyle(.ink)
            .accessibilityIdentifier("data-import")
            if let result {
                result
                    .font(.subheadline)
                    .foregroundStyle(.ink)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .accessibilityIdentifier("import-result")
            }
        } header: {
            Text("Données", tableName: "Reglages").textCase(nil).foregroundStyle(.ink)
        }
        .listRowBackground(Color.surface)
        .alert(Text("Termine ou supprime ta séance en cours d’abord.", tableName: "Account"), isPresented: $sessionOpen) {
            Button(role: .cancel) {} label: { Text("OK", tableName: "Account") }
        }
    }

    /// The document picker, once no séance is open.
    private func choose() {
        if account.hasOpenSession { return sessionOpen = true }
        ImportPick.start(account: account, picking: $picking, picked: $picked, result: $result)
    }

    /// What an import wrote: its entries, its efforts, either alone when the other is none.
    static func said(_ imported: Imported) -> Text {
        let entries = Text("\(imported.entries) saisies importées.", tableName: "Reglages")
        let efforts = Text("\(imported.efforts) efforts importés.", tableName: "Reglages")
        switch (imported.entries, imported.efforts) {
        case (_, 0): return entries
        case (0, _): return efforts
        default: return entries + Text(verbatim: " ") + efforts
        }
    }
}

/// « Exporter »: how fresh this phone's copy is, with « Synchroniser d’abord » while it may miss
/// what the server holds, the one file, then the share sheet. The file is built from the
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

/// Starts a pick: the document picker, or in a UI test the next file it stands for.
@MainActor enum ImportPick {
    #if DEBUG
    private static var given = 0
    #endif

    static func start(account: AccountModel, picking: Binding<Bool>, picked: Binding<PickedImport?>, result: Binding<Text?>) {
        result.wrappedValue = nil
        #if DEBUG
        // A UI test stands a file for what the picker would give; several, comma-separated, one
        // per pick in order.
        if let files = UserDefaults.standard.string(forKey: "BelayImport")?.split(separator: ","), !files.isEmpty,
           let data = Data(base64Encoded: String(files[min(given, files.count - 1)])) {
            given += 1
            picked.wrappedValue = PickedImport.read(data, name: "belay-2026-11-20.json", account: account)
            return
        }
        #endif
        picking.wrappedValue = true
    }
}

/// The import's picker and preview sheet, held by the list that holds the Données row.
private struct DataImportPresenter: ViewModifier {
    let account: AccountModel
    @Binding var picking: Bool
    @Binding var picked: PickedImport?
    @Binding var result: Text?
    /// « Choisir un autre fichier » was tapped: the picker comes back once the sheet has left.
    @State private var reopen = false
    /// The file is being written: « Importer » takes no second tap.
    @State private var writing = false
    /// The files already written, held outside SwiftUI's updates: a second tap that arrives
    /// before the view has caught up with the first still finds its file there.
    @State private var written = Written()

    private final class Written { var ids: Set<UUID> = [] }

    private static let log = Logger(subsystem: "cloud.libresoftware.belay", category: "import")

    func body(content: Content) -> some View {
        content
            // Nothing is read until a file is picked; a cancel says nothing.
            .fileImporter(isPresented: $picking, allowedContentTypes: [.json]) { outcome in
                let url: URL
                switch outcome {
                case .success(let picked): url = picked
                case .failure(let error):
                    // A cancel says nothing; anything else says the file could not be chosen.
                    if (error as? CocoaError)?.code == .userCancelled { return }
                    Self.log.error("import not picked: \(error.localizedDescription, privacy: .public)")
                    result = Text("Fichiers n’a pas pu donner ce fichier. Réessaie.", tableName: "Reglages")
                    return
                }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    picked = PickedImport.read(try Data(contentsOf: url), name: url.lastPathComponent, account: account)
                } catch {
                    Self.log.error("import not read: \(error.localizedDescription, privacy: .public)")
                    picked = PickedImport(
                        name: url.lastPathComponent,
                        outcome: .refused(Text("Ce fichier n’a pas pu être lu\u{202F}: rien n’a été importé. Réessaie.", tableName: "Reglages")))
                }
            }
            // A new file may be written, from the picker or a test's stand-in; a late tap on the
            // last sheet's « Importer » may not.
            .onChange(of: picked?.id) { _, id in if id != nil { writing = false } }
            .sheet(item: $picked, onDismiss: {
                guard reopen else { return }
                reopen = false
                if account.hasOpenSession {
                    result = Text("Termine ou supprime ta séance en cours d’abord.", tableName: "Account")
                } else {
                    ImportPick.start(account: account, picking: $picking, picked: $picked, result: $result)
                }
            }) { picked in
                ImportView(picked: picked, writing: writing, importNow: { write($0, of: picked.id) }) {
                    reopen = true
                    self.picked = nil
                }
            }
    }

    private func write(_ file: ExportFile, of id: UUID) {
        guard !writing, written.ids.insert(id).inserted else { return }
        writing = true
        do {
            guard let imported = try account.importFile(file) else {
                result = Text("Import impossible\u{202F}: rien n’a été écrit. Réessaie.", tableName: "Reglages")
                picked = nil
                return
            }
            result = DataSection.said(imported)
        } catch {
            Self.log.error("import not written: \(AccountStore.logLabel(error), privacy: .public)")
            result = Text("Import impossible\u{202F}: rien n’a été écrit. Réessaie.", tableName: "Reglages")
        }
        picked = nil
    }
}

extension View {
    /// « Importer tes données »'s picker and preview sheet, from the list that holds its row.
    func dataImport(
        account: AccountModel, picking: Binding<Bool>, picked: Binding<PickedImport?>,
        result: Binding<Text?>
    ) -> some View {
        modifier(DataImportPresenter(account: account, picking: picking, picked: picked, result: result))
    }
}
