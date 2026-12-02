import BelayCore
import SwiftUI
import os

/// A set entered in the editor of a session logged afterwards, held in memory until the save.
struct DraftSet: Identifiable, Equatable {
    let id: String
    let slotIndex: Int
    var position: Int
    let exerciseId: String
    let timed: Bool
    var weightKg: Double
    var count: Int
    var rir: Int?

    /// The set as the correction sheet takes it.
    var done: DoneSet {
        DoneSet(
            id: id, place: SetPlace(slotIndex: slotIndex, position: position), exerciseId: exerciseId,
            warmup: false, timed: timed, weightKg: weightKg, count: count, rir: rir)
    }
}

/// The sets of a session logged afterwards, before « Enregistrer »: the correction sheet adds,
/// corrects and removes them here, and nothing reaches the store until the save.
@MainActor @Observable
final class AfterwardsDraft: SetCorrecting {
    private(set) var sets: [DraftSet] = []
    /// The set the sheet is adding, until its ✓.
    @ObservationIgnored private var adding: DoneSet?

    func sets(of slotIndex: Int) -> [DraftSet] { sets.filter { $0.slotIndex == slotIndex } }

    /// A new set for the exercise, prefilled from the last one entered for it, else from the plan's
    /// first target with no load; nil once the exercise holds as many sets as the contract allows.
    func newSet(slotIndex: Int, slot: Slot) -> (set: DoneSet, blankLoad: Bool)? {
        let own = sets(of: slotIndex)
        let position = max(Bounds.maxWarmups - 1, own.map(\.position).max() ?? 0) + 1
        guard position <= Bounds.maxPosition else { return nil }
        let before = own.last
        let set = DoneSet(
            id: UUIDv7.make(at: .now), place: SetPlace(slotIndex: slotIndex, position: position),
            exerciseId: slot.exerciseId, warmup: false, timed: slot.measure == .seconds,
            weightKg: before?.weightKg ?? 0, count: before?.count ?? slot.repRange.first ?? 0, rir: nil)
        adding = set
        return (set, before == nil)
    }

    func correct(setId: String, weightKg: Double, count: Int, rir: Int?) throws {
        if let index = sets.firstIndex(where: { $0.id == setId }) {
            sets[index].weightKg = weightKg
            sets[index].count = count
            sets[index].rir = sets[index].timed ? nil : rir
        } else if let new = adding, new.id == setId {
            sets.append(
                DraftSet(
                    id: new.id, slotIndex: new.place.slotIndex, position: new.place.position,
                    exerciseId: new.exerciseId, timed: new.timed, weightKg: weightKg, count: count,
                    rir: new.timed ? nil : rir))
            adding = nil
        }
    }

    /// Removes a set; the exercise's others close the gap, so they keep their ranks.
    func remove(setId: String) throws {
        guard let gone = sets.first(where: { $0.id == setId }) else { return }
        sets.removeAll { $0.id == setId }
        var rank = Bounds.maxWarmups
        for index in sets.indices where sets[index].slotIndex == gone.slotIndex {
            sets[index].position = rank
            rank += 1
        }
    }

    /// The sets as the save writes them.
    var written: [AfterwardsSet] {
        sets.map { set in
            AfterwardsSet(
                id: set.id, slotIndex: set.slotIndex, position: set.position, exerciseId: set.exerciseId,
                weightKg: set.weightKg, reps: set.timed ? nil : set.count, seconds: set.timed ? set.count : nil,
                rir: set.rir)
        }
    }
}

/// The editor of a session logged afterwards: the session's planned exercises for its day, each
/// with the sets entered, through the correction sheet. « Enregistrer » writes it all at once;
/// « Annuler », a swipe back or the app leaving writes nothing.
/// A session of the active rotation as the editor lists it: its name and its live planned
/// exercises for the day.
struct AfterwardsPlan {
    struct Planned {
        let index: Int
        let slot: Slot
    }

    let name: String?
    let slots: [Planned]
}

struct AfterwardsEditor: View {
    let training: TrainingModel
    let code: String
    let date: String
    let minutes: Int
    @State private var draft = AfterwardsDraft()
    @State private var sheet: SetSheet?
    @State private var empty = false
    @State private var failed = false
    /// « Enregistrer » is writing: a second tap does nothing.
    @State private var saving = false
    @Environment(\.dismiss) private var dismiss

    private static let log = Logger(subsystem: "cloud.libresoftware.belay", category: "afterwards")

    /// The sheet's set, and whether it is a new one.
    private struct SetSheet: Identifiable {
        let item: DoneSet
        let adding: Bool
        let blankLoad: Bool
        var id: String { item.id }
    }

    private var saveButton: some View {
        PrimaryButton(title: "Enregistrer", place: .foot, tableName: "Seances", action: save)
            .accessibilityIdentifier("afterwards-save")
    }

    var body: some View {
        let plan = training.afterwardsPlan(code: code, date: date)
        List {
            TitleLines(name: plan?.name, line: Self.line(date: date, minutes: minutes))
            ForEach(plan?.slots ?? [], id: \.index) { planned in
                Section {
                    ForEach(draft.sets(of: planned.index)) { set in row(set) }
                    Button {
                        guard let new = draft.newSet(slotIndex: planned.index, slot: planned.slot) else { return }
                        sheet = SetSheet(item: new.set, adding: true, blankLoad: new.blankLoad)
                    } label: {
                        Label { Text("Ajouter une série", tableName: "Seances") } icon: { Image(systemName: "plus") }
                            .frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("afterwards-add-\(planned.index)")
                } header: {
                    Text(training.exerciseName(planned.slot.exerciseId)).font(.headline).textCase(nil)
                        .foregroundStyle(.ink)
                }
                .listRowBackground(Color.surface)
            }
            FootRow { saveButton }
        }
        .belayList()
        .navigationTitle(SessionText.short(code))
        .navigationBarTitleDisplayMode(.large)
        .largeTitleOnly()
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                // The system's cancel: a bar's text would keep one size at every text size.
                Button(role: .cancel) { dismiss() }
                    .accessibilityIdentifier("afterwards-cancel")
            }
        }
        .footActions { saveButton }
        .sheet(item: $sheet) { shown in
            CorrectSheet(
                set: shown.item, exercise: training.exerciseName(shown.item.exerciseId), correcting: draft,
                removal: Text("Les autres séries de la séance restent.", tableName: "Seances"),
                adding: shown.adding, blankLoad: shown.blankLoad
            ) { failed = true }
        }
        .alert(Text("Ajoute au moins une série", tableName: "Seances"), isPresented: $empty) {
            Button("OK", role: .cancel) {}
        }
        .alert(Text("La séance n’a pas été enregistrée. Réessaie.", tableName: "Seances"), isPresented: $failed) {
            Button("OK", role: .cancel) {}
        }
    }

    /// A set's rank and its load; a tap opens it to correct or remove.
    private func row(_ set: DraftSet) -> some View {
        let name = SetName.of(set.done)
        let load = SessionText.load(
            Load(weightKg: set.weightKg, reps: set.timed ? nil : set.count, seconds: set.timed ? set.count : nil))
        return Button {
            sheet = SetSheet(item: set.done, adding: false, blankLoad: false)
        } label: {
            LabeledContent {
                Text(load).font(.body.weight(.semibold)).foregroundStyle(.ink).monospacedDigit()
            } label: {
                Text(name).foregroundStyle(.muted)
            }
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), \(load)")
        .accessibilityHint(Text("Corrige la série", tableName: "Seances"))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("afterwards.set")
    }

    private func save() {
        // A second tap while the first writes would log the session twice.
        guard !saving else { return }
        guard !draft.sets.isEmpty else {
            empty = true
            return
        }
        saving = true
        do {
            try training.logAfterwards(code: code, date: date, minutes: minutes, sets: draft.written)
            dismiss()
        } catch {
            saving = false
            Self.log.error("session not logged: \(AccountStore.logLabel(error), privacy: .public)")
            failed = true
        }
    }

    /// « Lundi 5 octobre · 1 h ».
    private static func line(date: String, minutes: Int) -> String {
        let day = HistoryText.date(date).map { WeekdayText.day($0).capitalizedFirst } ?? date
        return "\(day) · \(SessionText.duration(ms: minutes * 60_000))"
    }
}
