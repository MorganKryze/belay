import BelayCore
import SwiftUI

/// A kind a person counts, in the web's order, with its domain's tile: shared by the import's
/// preview and the attach's « Avant d’envoyer ».
struct DataKind {
    let id: String
    let title: Text
    let count: (ImportCounts) -> Int
    let domain: Domain
    let symbol: String
    /// Counted in days rather than entries.
    var days = false

    func amount(_ n: Int) -> Text {
        days ? Text("\(n) jours", tableName: "Reglages") : Text(verbatim: "\(n)")
    }

    func amountString(_ n: Int) -> String {
        days ? String(localized: "\(n) jours", table: "Reglages") : "\(n)"
    }

    static let all: [DataKind] = [
        DataKind(id: "sessions", title: Text("Séances", tableName: "Reglages"), count: \.sessions, domain: .session, symbol: "figure.strengthtraining.traditional"),
        DataKind(id: "sets", title: Text("Séries", tableName: "Reglages"), count: \.sets, domain: .session, symbol: "list.number"),
        DataKind(id: "activities", title: Text("Activités", tableName: "Reglages"), count: \.activities, domain: .activity, symbol: "figure.climbing"),
        DataKind(id: "weighIns", title: Text("Pesées", tableName: "Reglages"), count: \.weighIns, domain: .body, symbol: "scalemass.fill"),
        DataKind(id: "measures", title: Text("Mensurations", tableName: "Reglages"), count: \.measures, domain: .body, symbol: "ruler.fill"),
        DataKind(id: "intake", title: Text("Apports", tableName: "Reglages"), count: \.intake, domain: .intake, symbol: "fork.knife", days: true),
        DataKind(id: "steps", title: Text("Pas", tableName: "Reglages"), count: \.steps, domain: .activity, symbol: "shoeprints.fill", days: true),
        DataKind(id: "supplements", title: Text("Compléments", tableName: "Reglages"), count: \.supplements, domain: .intake, symbol: "pills.fill"),
        DataKind(id: "programs", title: Text("Programmes", tableName: "Reglages"), count: \.programs, domain: .session, symbol: "calendar"),
    ]
}

/// One kind's row: its tile, its name, its count, and how many of them are here already.
struct DataCountRow: View {
    let kind: DataKind
    let count: Int
    let held: Int
    /// The identifier's start, `import` or `attach`.
    let screen: String
    /// Where the held ones are: this iPhone for the import, the account for the attach.
    var heldWhere: HeldWhere = .here

    enum HeldWhere { case here, account }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            DomainTile(domain: kind.domain, symbol: kind.symbol)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    kind.title.foregroundStyle(.ink)
                    Spacer(minLength: 12)
                    amounts(.trailing)
                }
                VStack(alignment: .leading, spacing: 2) {
                    kind.title.foregroundStyle(.ink)
                    amounts(.leading)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("\(screen)-count-\(kind.id)")
    }

    private func amounts(_ alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            kind.amount(count).monospacedDigit().foregroundStyle(.ink)
            if held > 0 {
                Group {
                    switch heldWhere {
                    case .here: Text("\(kind.amountString(held)) déjà ici", tableName: "Reglages")
                    case .account: Text("\(kind.amountString(held)) déjà sur ton compte", tableName: "Reglages")
                    }
                }
                .font(.subheadline).foregroundStyle(.muted)
            }
        }
    }
}

/// « Valeurs des deux côtés »: the count, and on a tap each value, its day and the one kept.
/// `incoming` names the side coming in (the file, the account), `here` this iPhone's.
struct OverlapList: View {
    let values: [ImportOverlap]
    let incoming: Text
    let here: Text
    /// The identifier's start, `import` or `attach`.
    let screen: String
    @State private var shown = false

    var body: some View {
        Button { shown.toggle() } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("\(values.count) valeurs existent des deux côtés\u{202F}: la plus récente est gardée.", tableName: "Reglages")
                    .foregroundStyle(.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down")
                    .rotationEffect(.degrees(shown ? 180 : 0))
                    .foregroundStyle(.muted)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityValue(shown ? Text("Liste affichée", tableName: "Reglages") : Text("Liste masquée", tableName: "Reglages"))
        .accessibilityIdentifier("\(screen)-overlap")
        if shown {
            ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                VStack(alignment: .leading, spacing: 2) {
                    Self.name(value).foregroundStyle(.ink)
                    Text("Gardée\u{202F}: \(value.keepsFile ? incoming : here)", tableName: "Reglages")
                        .font(.subheadline).foregroundStyle(.muted)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("overlap-\(value.kind)-\(value.key)-\(value.field)")
            }
        }
    }

    /// « Pesée du 18 novembre 2026 » for a value of a day, the kind alone for a row with an id.
    static func name(_ value: ImportOverlap) -> Text {
        let what = kindName(value.kind)
        guard let day = value.day.flatMap(BodyText.date) else { return Text(verbatim: what) }
        return Text("\(what) du \(ImportView.longDate(day))", tableName: "Reglages")
    }

    static func kindName(_ kind: String) -> String {
        switch kind {
        case "weights": String(localized: "Pesée", table: "Reglages")
        case "measures": String(localized: "Mensuration", table: "Reglages")
        case "intake": String(localized: "Apport", table: "Reglages")
        case "supplements": String(localized: "Complément", table: "Reglages")
        case "supplementLogs": String(localized: "Prise de complément", table: "Reglages")
        case "annotations": String(localized: "Note", table: "Reglages")
        case "steps": String(localized: "Pas", table: "Reglages")
        case "activities": String(localized: "Activité", table: "Reglages")
        case "workouts": String(localized: "Séance", table: "Reglages")
        case "sets": String(localized: "Série", table: "Reglages")
        case "programs": String(localized: "Programme", table: "Reglages")
        case "programSessions": String(localized: "Séance de programme", table: "Reglages")
        case "programSlots": String(localized: "Exercice de programme", table: "Reglages")
        case "activeProgram": String(localized: "Programme suivi", table: "Reglages")
        case "target": String(localized: "Objectif", table: "Reglages")
        case "profile": String(localized: "Profil", table: "Reglages")
        default: String(localized: "Valeur", table: "Reglages")
        }
    }
}
