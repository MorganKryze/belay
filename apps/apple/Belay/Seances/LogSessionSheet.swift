import BelayCore
import SwiftUI

/// What « Saisir une séance » offers: the active rotation, the session planned today first, and
/// the day it is read on.
struct LogChoices: Equatable {
    struct Session: Equatable, Identifiable {
        let code: String
        let name: String?
        var id: String { code }
    }

    let rotation: [Session]
    let next: String
    let today: Date
}

/// « Saisir une séance »: the day, never after today; the session of the active rotation, the
/// planned one first; the duration, the plan's estimate until it is changed. « Saisir les séries »
/// opens the editor: nothing is written here.
struct LogSessionSheet: View {
    let training: TrainingModel
    let choices: LogChoices
    let open: (_ code: String, _ date: String, _ minutes: Int) -> Void
    @State private var day: Date
    @State private var code: String
    /// Nil while the estimate holds.
    @State private var minutes: Int?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    /// The bounds of a session's duration logged afterwards, as on the web.
    static let range = 5...480
    static let step = 5
    /// Past this many sessions the letters no longer fit a phone's width: a menu lists them.
    static let segmentedMax = 4

    init(training: TrainingModel, choices: LogChoices, open: @escaping (String, String, Int) -> Void) {
        self.training = training
        self.choices = choices
        self.open = open
        _day = State(initialValue: choices.today)
        _code = State(initialValue: choices.next)
    }

    private var date: String { toISODate(day, timeZone: .current) }

    /// The session chosen; a letter gone with a sync falls back to the first.
    private var session: LogChoices.Session {
        choices.rotation.first { $0.code == code } ?? choices.rotation[0]
    }

    private var shown: Int {
        minutes ?? min(Self.range.upperBound, training.estimate(code: session.code, date: date))
    }

    var body: some View {
        NavigationStack {
            List {
                SheetTitle(title: Text("Saisir une séance", tableName: "Seances"))
                Section {
                    DatePicker(selection: $day, in: ...choices.today, displayedComponents: .date) {
                        Text("Date de la séance", tableName: "Seances")
                    }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("log-date")
                }
                .listRowBackground(Color.surface)
                Section {
                    sessionPicker
                }
                .listRowBackground(Color.surface)
                Section {
                    duration
                }
                .listRowBackground(Color.surface)
                FootRow { openButton }
            }
            .belayList()
            .sheetWithoutBar()
            .footActions { openButton }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }.accessibilityIdentifier("log-close")
                }
            }
        }
        .presentationDetents([.large])
    }

    /// « Saisir les séries »: the editor, where the sets are entered.
    private var openButton: some View {
        PrimaryButton(title: "Saisir les séries", place: .foot, tableName: "Seances") {
            dismiss()
            open(session.code, date, shown)
        }
        .accessibilityIdentifier("log-open")
    }

    /// The letters side by side up to four sessions, a menu past that, from the planned one.
    @ViewBuilder private var sessionPicker: some View {
        if choices.rotation.count > Self.segmentedMax {
            Picker(selection: $code) {
                ForEach(fromNext) { session in
                    Text(verbatim: SessionText.title(session.code, name: session.name)).tag(session.code)
                }
            } label: {
                Text("Séance", tableName: "Seances")
            }
            .pickerStyle(.menu)
            .frame(minHeight: 44)
            .accessibilityIdentifier("log-session-menu")
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Picker(selection: $code) {
                    ForEach(choices.rotation) { session in
                        Text(verbatim: session.code).tag(session.code)
                    }
                } label: {
                    Text("Séance", tableName: "Seances")
                }
                .pickerStyle(.segmented)
                .controlSize(.large)
                .accessibilityIdentifier("log-session")
                Text(verbatim: SessionText.title(session.code, name: session.name))
                    .font(.subheadline)
                    .foregroundStyle(.muted)
                    .accessibilityIdentifier("log-session-name")
            }
            .padding(.vertical, 4)
        }
    }

    /// The duration and its buttons; on two lines at the largest sizes.
    private var duration: some View {
        let layout =
            typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            VStack(alignment: .leading, spacing: 1) {
                Text("Durée", tableName: "Seances").foregroundStyle(.ink)
                Text(verbatim: SessionText.duration(ms: shown * 60_000))
                    .font(.title3.weight(.semibold)).monospacedDigit().foregroundStyle(.ink)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("log-duration")
            if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
            Nudge(
                value: Binding(get: { Double(shown) }, set: { minutes = Int($0.rounded()) }),
                range: Double(Self.range.lowerBound)...Double(Self.range.upperBound), step: Double(Self.step),
                what: String(localized: "5 minutes", table: "Seances"))
        }
        .padding(.vertical, 4)
    }

    /// The rotation read from the planned session, round to the one before it.
    private var fromNext: [LogChoices.Session] {
        let at = max(0, choices.rotation.firstIndex { $0.code == choices.next } ?? 0)
        return Array(choices.rotation[at...] + choices.rotation[..<at])
    }
}
