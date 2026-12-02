import BelayCore
import SwiftUI
import os

/// What the correction sheet writes through: the open session's model on the cover, a past
/// session's in the history. Each call is one change, queued for the next sync.
protocol SetCorrecting {
    func correct(setId: String, weightKg: Double, count: Int, rir: Int?) throws
    func remove(setId: String) throws
}

/// A done set, to correct or remove: the load, the count and the reserve, as Health enters a
/// number. ✓ turns blue once a value changes and writes one change.
struct CorrectSheet: View {
    let set: DoneSet
    /// The exercise's name, under the set's.
    let exercise: String
    let correcting: any SetCorrecting
    /// Under the removal's question: what becomes of the set once removed; nil in a session, where
    /// the question says it.
    var removal: Text?
    /// The set is its exercise's only warm-up, named « Montée » with no rank, as on its row.
    var loneWarmup = false
    /// A set being entered, not yet kept: nothing to remove, and ✓ takes any values within bounds.
    var adding = false
    /// The load starts empty, for a new set with nothing to take it from.
    var blankLoad = false
    /// Told when a write fails, so the screen under the sheet can say it.
    let failed: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityReduceMotion) private var systemReduce
    @State private var kg = ""
    @State private var count = ""
    @State private var rir: Int?
    @State private var asking = false
    @FocusState private var focus: String?

    /// The values typed, when they are within the contract's bounds, the load in kilos: shown in
    /// pounds and left as shown, it keeps its exact kilos.
    private var typed: (kg: Double, count: Int)? {
        guard let kg = typedKg, let count = Int(count.trimmingCharacters(in: .whitespaces)),
              (0...(set.timed ? Bounds.secondsMax : Bounds.repsMax)).contains(count)
        else { return nil }
        return (kg, count)
    }

    /// The load typed, in kilos on the grid and within the bounds, or nil.
    private var typedKg: Double? {
        SetText.parseKg(kg).flatMap { loadKgFrom($0, SetText.unit, prefillKg: set.weightKg) }
    }

    /// Under a load that cannot be saved: the bounds in the unit shown, and the grid in kilos.
    private var loadLine: Text {
        let unit = SetText.unit
        let shown = rangeIn(Bounds.setKgMin...Bounds.setKgMax, unit, step: stepIn(Bounds.setKgStep, unit))
        let low = shown.lowerBound.upToHundredths
        let high = shown.upperBound.upToHundredths
        return unit == .kg
            ? Text(
                "Une charge va de \(low) à \(high)\u{202F}\(SetText.symbol), par pas de \(Bounds.setKgStep.upToHundredths)\u{202F}\(SetText.symbol).",
                tableName: "SessionTools")
            : Text("Une charge va de \(low) à \(high)\u{202F}\(SetText.symbol).", tableName: "SessionTools")
    }

    private var changed: Bool {
        guard let typed else { return false }
        if adding { return true }
        return typed.kg != set.weightKg || typed.count != set.count || rir != set.rir
    }

    var body: some View {
        NavigationStack {
            List {
                SheetTitle(
                    title: Text(verbatim: SetName.of(set, loneWarmup: loneWarmup)),
                    subtitle: Text(verbatim: exercise))
                Section {
                    field(
                        Text(verbatim: SetText.symbol), spoken: Text(verbatim: SetText.unitWord), $kg,
                        keyboard: .decimalPad, id: "correct-kg")
                    if typedKg == nil {
                        loadLine.font(.footnote).foregroundStyle(.muted).accessibilityIdentifier("correct-kg-bounds")
                    }
                    field(
                        set.timed ? Text("secondes", tableName: "SessionTools") : Text("reps", tableName: "SessionTools"),
                        $count, keyboard: .numberPad, id: "correct-count")
                }
                if !set.warmup && !set.timed {
                    Section {
                        reserve
                    } header: {
                        Text("Réserve", tableName: "SessionTools").textCase(nil).foregroundStyle(.muted)
                    }
                }
                if !adding {
                    Section {
                        Button(role: .destructive) { asking = true } label: {
                            // A row of its own, not a Label: the list's label style held the title to one height.
                            HStack(spacing: 14) {
                                Image(systemName: "trash").accessibilityHidden(true)
                                Text("Supprimer la série", tableName: "SessionTools").fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                            .frame(minHeight: 44)
                        }
                        .foregroundStyle(.danger)
                        .accessibilityIdentifier("correct-remove")
                        .removalQuestion(set, isPresented: $asking, loneWarmup: loneWarmup, message: removal) {
                            dismiss()
                            run { try correcting.remove(setId: set.id) }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .sheetWithoutBar()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }.accessibilityIdentifier("correct-close")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) { save() }
                        .disabled(!changed)
                        .tint(.mark)
                        .accessibilityIdentifier("correct-save")
                }
            }
        }
        .presentationDetents([.large])
        .onAppear {
            kg = blankLoad ? "" : SetText.weight(set.weightKg)
            count = String(set.count)
            rir = set.rir
        }
    }

    /// The unit on the left, the value on the right; at the largest sizes, on two lines. VoiceOver
    /// names the field `spoken`, the unit as a word, when the symbol would be read letter by letter.
    private func field(
        _ unit: Text, spoken: Text? = nil, _ text: Binding<String>, keyboard: UIKeyboardType, id: String
    ) -> some View {
        let layout = type.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            unit.foregroundStyle(.muted).accessibilityLabel(spoken ?? unit)
            // The whole band focuses the field, not only the line of text it draws.
            TextField(text: text) { spoken ?? unit }
                .keyboardType(keyboard)
                .multilineTextAlignment(type.isAccessibilitySize ? .leading : .trailing)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.ink)
                .focused($focus, equals: id)
                .frame(maxWidth: .infinity, minHeight: Self.fieldHeight)
                .contentShape(.rect)
                .onTapGesture { focus = id }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(id)
        }
    }

    /// Apple's smallest target, so a field is easy to hit with a chalked finger.
    static let fieldHeight: CGFloat = 44

    private var reserve: some View {
        HStack(spacing: 0) {
            ForEach(0...Bounds.rirMax, id: \.self) { value in
                if value > 0 { Spacer(minLength: 4) }
                Button {
                    withAnimation(Motion.change(reduce: Motion.reduced(systemReduce))) { rir = value }
                } label: {
                    Text(verbatim: value == Bounds.rirMax ? "\(value)+" : String(value))
                        .font(.custom(Font.archivoName, size: 20, relativeTo: .title3))
                        .foregroundStyle(rir == value ? Color.surface : Color.ink)
                        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                        .frame(width: 52, height: 52)
                        .background(rir == value ? Color.ink : Color.track, in: .circle)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    value == Bounds.rirMax
                        ? Text("\(value) ou plus en réserve", tableName: "SessionTools")
                        : Text("\(value) en réserve", tableName: "SessionTools"))
                .accessibilityAddTraits(rir == value ? .isSelected : [])
                .accessibilityIdentifier("correct-rir-\(value)")
            }
        }
        .padding(.vertical, 4)
    }

    private func save() {
        guard let typed else { return }
        guard run({ try correcting.correct(setId: set.id, weightKg: typed.kg, count: typed.count, rir: rir) })
        else { return }
        dismiss()
    }

    private static let log = Logger(subsystem: "cloud.libresoftware.belay", category: "session")

    @discardableResult
    private func run(_ write: () throws -> Void) -> Bool {
        do {
            try write()
            return true
        } catch {
            Self.log.error("set not corrected: \(AccountStore.logLabel(error), privacy: .public)")
            failed()
            return false
        }
    }
}

/// How a done set is named, the same on its row, its sheet's title and its removal's question.
enum SetName {
    /// « Série 3 », « Montée 2 »; « Montée » alone when it is its exercise's only warm-up.
    static func of(_ set: DoneSet, loneWarmup: Bool = false) -> String {
        guard set.warmup else {
            return String(localized: "Série \(set.place.position - Bounds.maxWarmups + 1)", table: "SessionTools")
        }
        return loneWarmup
            ? String(localized: "Montée", table: "SessionTools")
            : String(localized: "Montée \(set.place.position + 1)", table: "SessionTools")
    }

    /// « Supprimer la série 3 ? », « Supprimer la montée ? »: the set named as on its row.
    static func question(_ set: DoneSet, loneWarmup: Bool = false) -> Text {
        guard set.warmup else {
            return Text("Supprimer la série \(set.place.position - Bounds.maxWarmups + 1)\u{202F}?", tableName: "SessionTools")
        }
        return loneWarmup
            ? Text("Supprimer la montée\u{202F}?", tableName: "SessionTools")
            : Text("Supprimer la montée \(set.place.position + 1)\u{202F}?", tableName: "SessionTools")
    }
}

extension View {
    /// A done row that a swipe removes, where the system offers it.
    @ViewBuilder func removableSet(_ set: DoneSet, actions: CoverActions) -> some View {
        if #available(iOS 27, *) {
            modifier(SwipeToRemove(set: set, actions: actions))
        } else {
            self
        }
    }

    /// The question before a set goes, in a bubble anchored to the control that asked it, with what
    /// becomes of the set under it: by default, in a session, it is the next to log again.
    func removalQuestion(
        _ set: DoneSet, isPresented: Binding<Bool>, loneWarmup: Bool = false, message: Text? = nil,
        remove: @escaping () -> Void
    ) -> some View {
        confirmationDialog(
            SetName.question(set, loneWarmup: loneWarmup), isPresented: isPresented, titleVisibility: .visible
        ) {
            Button(role: .destructive, action: remove) { Text("Supprimer", tableName: "SessionTools") }
        } message: {
            message ?? Text("Elle redevient la prochaine à noter.", tableName: "SessionTools")
        }
    }
}

/// The swipe of iOS 27 outside a list: one red action that asks first.
@available(iOS 27, *)
private struct SwipeToRemove: ViewModifier {
    let set: DoneSet
    let actions: CoverActions
    @State private var asking = false

    func body(content: Content) -> some View {
        content
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button(role: .destructive) { asking = true } label: {
                    Label { Text("Supprimer", tableName: "SessionTools") } icon: { Image(systemName: "trash") }
                }
            }
            .swipeActionsContainer()
            .removalQuestion(set, isPresented: $asking) { actions.run { try $0.remove(setId: set.id) } }
    }
}
