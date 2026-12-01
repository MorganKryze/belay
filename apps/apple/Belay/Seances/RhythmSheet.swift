import BelayCore
import SwiftUI

/// What the rhythm sheet opens on: the active program, its rotation, its schedule as it runs (a
/// stored fixed week naming no session of the rotation runs in rotation), and the week the
/// history proposes.
struct RhythmChoices: Identifiable {
    let programId: String
    let rotation: [LetteredTemplate]
    let opened: Schedule
    let proposal: (days: [String?], learned: Bool)
    var id: String { programId }
}

/// « Rythme du programme »: in rotation, or a session or a rest for each weekday, Monday first.
/// The draft starts from the stored days; a day whose session left the rotation shows « Repos »
/// but keeps its session unless the day is changed. Switching to fixed days with no session day
/// proposes a week from the history. « Enregistrer » writes one schedule change, or nothing when
/// the result is what the sheet opened on; closing any other way drops the draft.
struct RhythmSheet: View {
    let training: TrainingModel
    let choices: RhythmChoices
    @State private var mode: Schedule.Mode
    @State private var days: [String?]
    @State private var learned = false
    @State private var needOne = false
    @State private var failed = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Past three sessions, the letters, « Repos » and the day's name no longer fit a phone's
    /// width: each day becomes a menu row, as on the web.
    static let chipsMax = 3
    private static let rest = "rest"

    init(training: TrainingModel, choices: RhythmChoices) {
        self.training = training
        self.choices = choices
        _mode = State(initialValue: choices.opened.mode == .fixed ? .fixed : .rotation)
        _days = State(initialValue: choices.opened.days)
    }

    private func inRotation(_ day: String?) -> Bool { choices.rotation.contains { $0.sessionId == day } }

    var body: some View {
        NavigationStack {
            List {
                SheetTitle(title: Text("Rythme du programme", tableName: "Seances"))
                Section {
                    Picker(selection: Binding(get: { mode }, set: choose)) {
                        Text("En rotation", tableName: "Seances").tag(Schedule.Mode.rotation)
                        Text("Jours fixes", tableName: "Seances").tag(Schedule.Mode.fixed)
                    } label: {
                        Text("Rythme du programme", tableName: "Seances")
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.large)
                    .accessibilityIdentifier("rhythm-mode")
                    .listRowBackground(Color.clear)
                    .listRowInsets(.all, 0)
                } footer: {
                    note
                }
                if mode == .fixed {
                    Section {
                        ForEach(0..<7, id: \.self, content: dayRow)
                    } footer: {
                        if choices.rotation.count <= Self.chipsMax {
                            Text(verbatim: choices.rotation.map(named).joined(separator: ", "))
                                .foregroundStyle(.muted)
                        }
                    }
                    .listRowBackground(Color.surface)
                }
                FootRow { saveButton }
            }
            .belayList()
            .sheetWithoutBar()
            .footActions { saveButton }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }.accessibilityIdentifier("rhythm-close")
                }
            }
        }
        .presentationDetents([.large])
    }

    /// What the mode means, then what went wrong, if anything.
    private var note: some View {
        VStack(alignment: .leading, spacing: 6) {
            Group {
                if mode == .rotation {
                    Text(
                        "Les séances s’enchaînent dans l’ordre, quel que soit le jour. Pas de jour de repos prévu.",
                        tableName: "Seances")
                } else if learned {
                    Text("Proposé d’après tes dernières semaines. Un tap change un jour.", tableName: "Seances")
                } else {
                    Text("Un tap change un jour.", tableName: "Seances")
                }
            }
            .foregroundStyle(.muted)
            if needOne {
                Text("Choisis au moins un jour de séance.", tableName: "Seances")
                    .foregroundStyle(.ink)
                    .font(.footnote.weight(.semibold))
            }
            if failed {
                Text("La modification n’a pas été enregistrée. Réessaie.", tableName: "Seances")
                    .foregroundStyle(.ink)
                    .font(.footnote.weight(.semibold))
            }
        }
        .padding(.top, 6)
    }

    /// One weekday: its name, then the letters and « Repos » side by side, or a menu past three.
    @ViewBuilder private func dayRow(_ index: Int) -> some View {
        let name = WeekdayText.name(index).capitalizedFirst
        let choice = Binding(
            get: { inRotation(days[index]) ? days[index] ?? Self.rest : Self.rest },
            set: { (value: String) in
                days[index] = value == Self.rest ? nil : value
                needOne = false
            })
        if choices.rotation.count > Self.chipsMax {
            Picker(selection: choice) {
                Text("Repos", tableName: "Seances").tag(Self.rest)
                ForEach(choices.rotation, id: \.sessionId) { session in
                    Text(verbatim: named(session)).tag(session.sessionId)
                }
            } label: {
                Text(verbatim: name)
            }
            .pickerStyle(.menu)
            .frame(minHeight: 44)
            .accessibilityIdentifier("rhythm-day.\(index)")
        } else {
            let layout =
                typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
            layout {
                Text(verbatim: name)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.ink)
                    .accessibilityHidden(true)
                if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
                Picker(selection: choice) {
                    ForEach(choices.rotation, id: \.sessionId) { session in
                        Text(verbatim: session.code).tag(session.sessionId)
                    }
                    Text("Repos", tableName: "Seances").tag(Self.rest)
                } label: {
                    Text(verbatim: name)
                }
                .pickerStyle(.segmented)
                .controlSize(.large)
                .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: false)
                .accessibilityIdentifier("rhythm-day.\(index)")
            }
            .padding(.vertical, 4)
        }
    }

    private var saveButton: some View {
        PrimaryButton(title: "Enregistrer", place: .foot, tableName: "Seances", action: save)
            .accessibilityIdentifier("rhythm-save")
    }

    /// « A · Haut du corps ».
    private func named(_ session: LetteredTemplate) -> String {
        "\(session.code) · \(session.name.flatMap { $0.isEmpty ? nil : $0 } ?? SessionText.short(session.code))"
    }

    private func choose(_ next: Schedule.Mode) {
        mode = next
        needOne = false
        guard next == .fixed, !days.contains(where: inRotation) else { return }
        days = choices.proposal.days
        learned = choices.proposal.learned
    }

    private func save() {
        if mode == .fixed, !days.contains(where: inRotation) {
            needOne = true
            return
        }
        var schedule = choices.opened
        schedule.mode = mode
        schedule.days = days
        do {
            try training.setSchedule(programId: choices.programId, schedule: schedule, opened: choices.opened)
            dismiss()
        } catch {
            // A refused write (a full disk, a program removed meanwhile) keeps the draft to try again.
            failed = true
        }
    }
}
