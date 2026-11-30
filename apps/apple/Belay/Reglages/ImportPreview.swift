import BelayCore
import SwiftUI

/// A file picked for « Importer tes données », read: its preview, or why it is refused.
struct PickedImport: Identifiable {
    let id = UUID()
    let name: String
    let outcome: Outcome

    enum Outcome {
        case preview(ExportFile, ImportPreview)
        case refused(Text)
    }
}

/// « Importer »: what a file brings, counted per kind, what this phone holds already, the values
/// both sides hold (the later is kept), another account's file said first, and what the merge
/// would leave out. Nothing is written until « Importer ».
struct ImportView: View {
    let picked: PickedImport
    let importNow: (ExportFile) -> Void
    let chooseAnother: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                fileCard
                switch picked.outcome {
                case .refused(let message): refusal(message)
                case .preview(let file, let preview): content(file, preview)
                }
            }
            .belayList()
            .background { Wall() }
            .navigationTitle(Text("Importer", tableName: "Reglages"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Text("Fermer", tableName: "Reglages") }
                        .accessibilityIdentifier("import-close")
                }
            }
            .safeAreaInset(edge: .bottom) { action }
        }
    }

    private var fileCard: some View {
        Section {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: "doc").foregroundStyle(.ink).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: picked.name).foregroundStyle(.ink)
                    from.font(.subheadline).foregroundStyle(.muted)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("import-from")
        }
        .listRowBackground(Color.surface)
    }

    private var from: Text {
        guard case .preview(let file, _) = picked.outcome else {
            return Text("Choisi à l’instant dans Fichiers", tableName: "Reglages")
        }
        let date = Self.longDate(Instant.date(file.exportedAt) ?? Date())
        switch file.source {
        case .instance(let origin, _):
            let host = URL(string: origin)?.host() ?? origin
            return Text("Exportées le \(date) depuis \(host)", tableName: "Reglages")
        case .local:
            return Text("Exportées le \(date) depuis un appareil en mode local", tableName: "Reglages")
        }
    }

    private func refusal(_ message: Text) -> some View {
        Section {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red).accessibilityHidden(true)
                message.foregroundStyle(.ink).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("import-refusal")
        } footer: {
            Text("Rien n’a été importé\u{202F}: cet iPhone est tel qu’avant.", tableName: "Reglages")
                .font(.footnote).foregroundStyle(.muted)
        }
        .listRowBackground(Color.surface)
    }

    @ViewBuilder private func content(_ file: ExportFile, _ preview: ImportPreview) -> some View {
        if preview.otherAccount {
            Section {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Ce fichier vient d’un autre compte de cette instance\u{202F}: ses séances y sont encore et seront refusées ici.", tableName: "Reglages")
                            .foregroundStyle(.ink)
                        Text("Si cet autre compte existe encore, chaque saisie que le serveur refuse apparaîtra dans Réglages, sous Saisies refusées.", tableName: "Reglages")
                            .font(.subheadline).foregroundStyle(.muted)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("import-other-account")
            }
            .listRowBackground(Color.surface)
        }
        let kinds = Self.kinds.filter { $0.count(preview.counts) > 0 }
        Section {
            if kinds.isEmpty {
                Text("Ce fichier ne contient aucune saisie.", tableName: "Reglages").foregroundStyle(.ink)
            }
            ForEach(kinds, id: \.id) { kind in
                countRow(kind, preview)
            }
        } header: {
            if !kinds.isEmpty {
                Text("Ce qui arrive", tableName: "Reglages").textCase(nil).foregroundStyle(.ink)
            }
        }
        .listRowBackground(Color.surface)
        Section {
            notes(preview, kinds: kinds)
        }
        .listRowBackground(Color.surface)
    }

    private func countRow(_ kind: Kind, _ preview: ImportPreview) -> some View {
        let held = kind.count(preview.held)
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) {
                kind.title.foregroundStyle(.ink)
                Spacer(minLength: 12)
                amounts(kind, preview.counts, held: held, alignment: .trailing)
            }
            VStack(alignment: .leading, spacing: 2) {
                kind.title.foregroundStyle(.ink)
                amounts(kind, preview.counts, held: held, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("import-count-\(kind.id)")
    }

    private func amounts(_ kind: Kind, _ counts: ImportCounts, held: Int, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            kind.amount(kind.count(counts)).monospacedDigit().foregroundStyle(.ink)
            if held > 0 {
                Text("\(kind.amountString(held)) déjà ici", tableName: "Reglages")
                    .font(.subheadline).foregroundStyle(.muted)
            }
        }
    }

    @ViewBuilder private func notes(_ preview: ImportPreview, kinds: [Kind]) -> some View {
        let imported = preview.imported
        if preview.overlap.isEmpty {
            note(Text("Ce que cet appareil a déjà reste tel quel.", tableName: "Reglages"))
        } else {
            note(Text("\(preview.overlap.count) valeurs existent des deux côtés\u{202F}: la plus récente est gardée.", tableName: "Reglages"))
                .accessibilityIdentifier("import-overlap")
        }
        if imported.refused > 0 {
            note(Text("\(imported.refused) saisies du fichier ne passent pas sur cet appareil\u{202F}: elles restent de côté.", tableName: "Reglages"))
                .accessibilityIdentifier("import-left-out")
        }
        if imported.entries == 0 && imported.efforts == 0 && imported.refused == 0 && !kinds.isEmpty {
            note(Text("Rien de nouveau\u{202F}: cet appareil a déjà tout ce fichier.", tableName: "Reglages"))
                .accessibilityIdentifier("import-nothing-new")
        }
    }

    private func note(_ text: Text) -> some View {
        text.foregroundStyle(.ink)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    }

    @ViewBuilder private var action: some View {
        switch picked.outcome {
        case .preview(let file, let preview) where preview.imported.entries > 0 || preview.imported.efforts > 0:
            Button { importNow(file) } label: {
                Text("Importer", tableName: "Reglages").frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .padding()
            .accessibilityIdentifier("import-confirm")
        case .refused:
            Button(action: chooseAnother) {
                Text("Choisir un autre fichier", tableName: "Reglages").frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .padding()
            .accessibilityIdentifier("import-choose-another")
        case .preview: EmptyView()
        }
    }

    static func longDate(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.wide).year())
    }

    /// The kinds a person counts, in the web's order.
    struct Kind {
        let id: String
        let title: Text
        let count: (ImportCounts) -> Int
        /// Counted in days rather than entries.
        var days = false

        func amount(_ n: Int) -> Text {
            days ? Text("\(n) jours", tableName: "Reglages") : Text(verbatim: "\(n)")
        }

        func amountString(_ n: Int) -> String {
            days ? String(localized: "\(n) jours", table: "Reglages") : "\(n)"
        }
    }

    static let kinds: [Kind] = [
        Kind(id: "sessions", title: Text("Séances", tableName: "Reglages"), count: \.sessions),
        Kind(id: "sets", title: Text("Séries", tableName: "Reglages"), count: \.sets),
        Kind(id: "activities", title: Text("Activités", tableName: "Reglages"), count: \.activities),
        Kind(id: "weighIns", title: Text("Pesées", tableName: "Reglages"), count: \.weighIns),
        Kind(id: "measures", title: Text("Mensurations", tableName: "Reglages"), count: \.measures),
        Kind(id: "intake", title: Text("Apports", tableName: "Reglages"), count: \.intake, days: true),
        Kind(id: "steps", title: Text("Pas", tableName: "Reglages"), count: \.steps, days: true),
        Kind(id: "supplements", title: Text("Compléments", tableName: "Reglages"), count: \.supplements),
        Kind(id: "programs", title: Text("Programmes", tableName: "Reglages"), count: \.programs),
    ]
}

extension PickedImport {
    /// Reads `data` as an import reads it, then previews it against `account`'s store.
    @MainActor static func read(_ data: Data, name: String, account: AccountModel) -> PickedImport {
        let outcome: Outcome
        switch ExportFile.read(data, timeZone: .current, now: Date()) {
        case .file(let file):
            if let preview = try? account.previewImport(file) {
                outcome = .preview(file, preview)
            } else {
                outcome = .refused(Text("Ce fichier n’a pas pu être lu\u{202F}: rien n’a été importé. Réessaie.", tableName: "Reglages"))
            }
        case .laterVersion:
            outcome = .refused(Text("Ce fichier vient d’une version plus récente de Belay\u{202F}: mets l’app à jour.", tableName: "Reglages"))
        case .notBelay:
            // A text naming the format that does not read as one is damaged; anything else is
            // someone else's file.
            outcome = String(decoding: data, as: UTF8.self).contains("\"belay-export\"")
                ? .refused(Text("Ce fichier est abîmé\u{202F}: il ne se lit pas en entier. Rien n’a été importé.", tableName: "Reglages"))
                : .refused(Text("Ce fichier ne contient pas de données Belay.", tableName: "Reglages"))
        case .refused(let kind, let date):
            let what = rowName(kind)
            // The file's day at noon here, as the web reads it: the same day in every zone.
            if let date, let day = BodyText.date(date) {
                outcome = .refused(Text("Le fichier contient \(what) du \(ImportView.longDate(day)) que Belay refuse\u{202F}: rien n’a été importé.", tableName: "Reglages"))
            } else {
                outcome = .refused(Text("Le fichier contient \(what) que Belay refuse\u{202F}: rien n’a été importé.", tableName: "Reglages"))
            }
        }
        return PickedImport(name: name, outcome: outcome)
    }

    /// A refused row, named as a sentence names it.
    static func rowName(_ kind: String?) -> String {
        switch kind {
        case "weights": String(localized: "une pesée", table: "Reglages")
        case "measures": String(localized: "une mensuration", table: "Reglages")
        case "intake": String(localized: "un apport", table: "Reglages")
        case "supplements": String(localized: "un complément", table: "Reglages")
        case "supplementLogs": String(localized: "une prise de complément", table: "Reglages")
        case "annotations": String(localized: "une note", table: "Reglages")
        case "steps": String(localized: "un compte de pas", table: "Reglages")
        case "activities": String(localized: "une activité", table: "Reglages")
        case "workouts": String(localized: "une séance", table: "Reglages")
        case "sets": String(localized: "une série", table: "Reglages")
        case "programs": String(localized: "un programme", table: "Reglages")
        case "programSessions": String(localized: "une séance de programme", table: "Reglages")
        case "programSlots": String(localized: "un exercice de programme", table: "Reglages")
        case "activeProgram": String(localized: "le programme suivi", table: "Reglages")
        case "target": String(localized: "l’objectif", table: "Reglages")
        case "profile": String(localized: "le profil", table: "Reglages")
        default: String(localized: "une saisie", table: "Reglages")
        }
    }
}
