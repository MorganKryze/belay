import BelayCore
import SwiftUI

/// The set due, one card: where it sits in the session (a tap opens the programme), the
/// exercise, one bar per work set, « Série k sur K » or « Montée », the load as the main figure
/// and one line comparing it with last time.
struct SetCard: View {
    let state: SessionState
    let due: DueSet
    let training: TrainingModel
    let actions: CoverActions
    let openProgramme: () -> Void
    @State private var choosing = false
    @State private var typing = false
    @State private var typed = ""
    @State private var detail = false
    /// The choice and the keypad for the work load, opened from a warm-up.
    @State private var choosingWork = false
    @State private var typingWork = false

    var body: some View {
        SessionCard {
            CardHeading(state: state, exerciseId: due.exerciseId, training: training, actions: actions, open: openProgramme)
            Rectangle().fill(Color.line).frame(height: 0.5).padding(.vertical, 16)
            Text(SetText.title(due))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.muted)
                .accessibilityIdentifier("set-title")
            load
            if due.warmup, let workKg = due.workKg { workLoad(workKg) }
            progression
        }
        .alert(Text("Autre charge", tableName: "Session"), isPresented: $typing) {
            TextField(text: $typed) { Text("Charge en \(SetText.symbol)", tableName: "Session") }
                .keyboardType(.decimalPad)
            Button { take(typed, atWork: typingWork) } label: { Text("OK", tableName: "Session") }
            Button(role: .cancel) {} label: { Text("Annuler", tableName: "Session") }
        }
    }

    private var load: some View {
        Button { choosing = true } label: {
            HStack(alignment: .lastTextBaseline, spacing: 8) {
                Text(verbatim: SetText.weight(due.weightKg))
                    .font(.custom(Font.archivoName, size: 72, relativeTo: .largeTitle))
                    .monospacedDigit()
                    .foregroundStyle(.ink)
                    .contentTransition(.numericText(value: due.weightKg))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(verbatim: SetText.symbol).font(.title2.weight(.semibold)).foregroundStyle(.muted)
                Image(systemName: "chevron.up.chevron.down").font(.headline).foregroundStyle(.muted)
                    .accessibilityHidden(true)
            }
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Charge, \(SetText.weight(due.weightKg)) \(SetText.unitWord)", tableName: "Session"))
        .accessibilityIdentifier("load")
        .popover(isPresented: $choosing, arrowEdge: .top) {
            LoadChoices(
                weightKg: due.weightKg,
                step: BundledLibrary.library.exercise(due.exerciseId).map { incrementIn($0, SetText.unit) }
                    ?? stepIn(2.5, SetText.unit),
                choose: { kg in
                    choosing = false
                    actions.run { try $0.choose(weightKg: kg, count: nil) }
                },
                other: {
                    choosing = false
                    typed = ""
                    typingWork = false
                    typing = true
                })
                .presentationCompactAdaptation(.popover)
        }
    }

    /// « Travail : 300 kg » under a warm-up's load: the work load its warm-ups follow, chosen
    /// again as on the work set; the warm-up stays the set in hand.
    private func workLoad(_ workKg: Double) -> some View {
        Button { choosingWork = true } label: {
            HStack(spacing: 6) {
                // Not capped: the audit reads a capped line as fixed at every size.
                Text("Travail\u{202F}: \(SetText.weight(workKg))\u{202F}\(SetText.symbol)", tableName: "Session")
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                Image(systemName: "chevron.up.chevron.down").font(.footnote).accessibilityHidden(true)
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            }
            .foregroundStyle(.muted)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Charge de travail, \(SetText.weight(workKg)) \(SetText.unitWord)", tableName: "Session"))
        .accessibilityHint(Text("Modifier", tableName: "Session"))
        .accessibilityIdentifier("work-load")
        .popover(isPresented: $choosingWork, arrowEdge: .top) {
            LoadChoices(
                weightKg: workKg,
                step: BundledLibrary.library.exercise(due.exerciseId).map { incrementIn($0, SetText.unit) }
                    ?? stepIn(2.5, SetText.unit),
                title: Text("Charge de travail", tableName: "Session"),
                choose: { kg in
                    choosingWork = false
                    actions.run { try $0.choose(weightKg: kg, count: nil, atWork: true) }
                },
                other: {
                    choosingWork = false
                    typed = ""
                    typingWork = true
                    typing = true
                })
                .presentationCompactAdaptation(.popover)
        }
    }

    /// A load typed with a comma or a point in the unit shown, never replaced by another. Kilos are
    /// taken as typed, so one off the grid reaches the store and ✓ refuses it aloud, never rounded;
    /// one past the bounds is refused aloud at once. Pounds go through the shared rule: the load as shown, typed again,
    /// keeps its exact kilos; one past the bounds once converted is refused aloud. A text that is
    /// not a number is refused aloud too, and changes nothing.
    private func take(_ text: String, atWork: Bool) {
        guard let value = SetText.parseKg(text) else { return actions.failed() }
        let shownKg = atWork ? (due.workKg ?? due.weightKg) : due.weightKg
        let typedKg = SetText.unit == .kg ? value : loadKgFrom(value, SetText.unit, prefillKg: shownKg)
        // Past the bounds, a typed kilo would drive the warm-ups: refused here, as pounds are.
        guard let kg = typedKg, kg >= Bounds.setKgMin, kg <= Bounds.setKgMax else { return actions.failed() }
        actions.run { try $0.choose(weightKg: kg, count: nil, atWork: atWork) }
    }

    private var progression: some View {
        Button { detail = true } label: {
            HStack(spacing: 8) {
                Image(systemName: "arrow.up.right").font(.subheadline.weight(.bold)).accessibilityHidden(true)
                Text(SetText.progression(due.progression, weightKg: due.weightKg, timed: due.timed, top: due.target.last))
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                Image(systemName: "info.circle").font(.subheadline).foregroundStyle(.muted).accessibilityHidden(true)
            }
            .foregroundStyle(.ink)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("progression")
        .accessibilityHint(Text("Détail de la dernière fois", tableName: "Session"))
        .popover(isPresented: $detail, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
                let groups = training.lastTime(exerciseId: due.exerciseId, timed: due.timed)
                if groups.isEmpty {
                    Text("Pas encore de dernière fois pour cet exercice.", tableName: "Session")
                } else {
                    Text("La dernière fois\u{202F}: \(SetText.groups(groups, timed: due.timed))", tableName: "Session")
                        .font(.subheadline.weight(.semibold))
                }
            }
            .font(.subheadline)
            .foregroundStyle(.ink)
            .padding(16)
            .frame(maxWidth: 290, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .presentationCompactAdaptation(.popover)
        }
    }
}

/// The top of a set's card: where it sits in the session, the exercise with its note when it
/// has one, and one bar per work set.
struct CardHeading: View {
    let state: SessionState
    let exerciseId: String
    let training: TrainingModel
    let actions: CoverActions
    let open: () -> Void
    @State private var note = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ProgrammeHeader(index: state.exerciseIndex, count: state.exerciseCount, open: open)
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: training.exerciseName(exerciseId))
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.ink)
                Spacer(minLength: 4)
                if state.note != nil {
                    Button { note = true } label: {
                        Image(systemName: "note.text").font(.title3).foregroundStyle(.ink)
                            .frame(width: 44, height: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Note", tableName: "Session"))
                    .accessibilityIdentifier("card-note")
                }
            }
            WorkBars(bars: state.bars)
        }
        .sheet(isPresented: $note) {
            if let slot = slotIndex {
                NoteSheet(slotIndex: slot, exerciseId: exerciseId, note: state.note, actions: actions)
            }
        }
    }

    private var slotIndex: Int? {
        switch state.phase {
        case .due(let due): due.place.slotIndex
        case .holding(let hold): hold.due.place.slotIndex
        case .held(let held): held.due.place.slotIndex
        default: nil
        }
    }
}

/// « Exercice n sur N ☰ »: one tap opens the whole session.
struct ProgrammeHeader: View {
    let index: Int
    let count: Int
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 6) {
                Text("Exercice \(index + 1) sur \(count)", tableName: "Session").font(.footnote.weight(.semibold))
                Image(systemName: "list.bullet").font(.footnote.weight(.semibold)).accessibilityHidden(true)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.muted)
            .frame(minHeight: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Exercice \(index + 1) sur \(count), voir le programme", tableName: "Session"))
        .padding(.vertical, -10)
    }
}

/// One bar per work set of the exercise: done, current, to come. The title above says it in words.
struct WorkBars: View {
    let bars: [BarState]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(bars.indices, id: \.self) { i in
                Capsule()
                    .fill(color(bars[i]))
                    .frame(height: 4)
            }
        }
        .padding(.top, 4)
        .accessibilityHidden(true)
    }

    private func color(_ bar: BarState) -> Color {
        switch bar {
        case .done: .ink
        case .current: .muted
        case .toCome: .line
        }
    }
}

/// A card on the wall: text never sits on the cracks.
struct SessionCard<Content: View>: View {
    var padding: CGFloat = 20
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.surface, in: .rect(cornerRadius: 26))
    }
}

/// How a set reads on the cover, on screen and to VoiceOver, in the unit chosen in Réglages.
enum SetText {
    /// « 62,5 », in the person's language.
    static func kg(_ value: Double) -> String { value.upToHundredths }

    static var unit: WeightUnit { WeightUnitChoice.shared.unit }

    /// « kg » or « lb », never translated.
    static var symbol: String { unit.rawValue }

    /// The unit as VoiceOver says it: « kilos », « livres ».
    static var unitWord: String {
        unit == .kg ? String(localized: "kilos", table: "Session") : String(localized: "livres", table: "Session")
    }

    /// A load in the unit: kilos to the hundredth (« 62,5 »), whole pounds (« 138 »). Never grouped,
    /// so the text is also a value a field can take back.
    static func weight(_ kg: Double) -> String { weight(kg, in: unit) }

    /// `weight` in a given unit, for readers off the main actor such as the lock screen.
    nonisolated static func weight(_ kg: Double, in unit: WeightUnit) -> String {
        loadFromKg(kg, unit).formatted(.number.grouping(.never).precision(.fractionLength(0...2)))
    }

    /// A load typed with a comma or a point: digits with one optional decimal part, as the web
    /// reads one, so « -0 », « +60 », « 1e2 » or a hex float are not loads.
    static func parseKg(_ text: String) -> Double? {
        let clean = text.filter { !$0.isWhitespace }.replacingOccurrences(of: ",", with: ".")
        guard clean.wholeMatch(of: /[0-9]+(\.[0-9]*)?|\.[0-9]+/) != nil else { return nil }
        return Double(clean)
    }

    /// « 60 kg × 8 », « 132 lb × 8 », or « 30 s » for a hold with no added load.
    static func load(_ weightKg: Double, _ counts: some StringProtocol, timed: Bool) -> String {
        if timed && weightKg == 0 { return "\(counts)\u{202F}s" }
        return timed
            ? String(localized: "\(weight(weightKg))\u{202F}\(symbol) × \(String(counts))\u{202F}s", table: "Session")
            : String(localized: "\(weight(weightKg))\u{202F}\(symbol) × \(String(counts))", table: "Session")
    }

    /// « 62,5 kg × 8, 8, 7, 6 », the groups of equal loads one after the other. Loads that read
    /// alike in the unit (62,25 and 62,5 kg, both 137 lb) are one group.
    static func groups(_ groups: [LoadGroup], timed: Bool) -> String {
        var shown: [LoadGroup] = []
        for group in groups {
            if let last = shown.last, weight(last.weightKg) == weight(group.weightKg) {
                shown[shown.count - 1] = LoadGroup(weightKg: last.weightKg, counts: last.counts + group.counts)
            } else {
                shown.append(group)
            }
        }
        return shown.map { load($0.weightKg, $0.counts.map(String.init).joined(separator: ", "), timed: timed) }
            .joined(separator: " · ")
    }

    /// The difference between two loads as `weight` shows them: 62,5 to 65 kg reads 138 to 143 lb, so 5.
    private static func gap(from lastKg: Double, to kg: Double) -> String {
        (loadFromKg(kg, unit) - loadFromKg(lastKg, unit))
            .formatted(.number.grouping(.never).precision(.fractionLength(0...2)))
    }

    /// « Série 2 sur 4 », « Montée 1 sur 2 », or « Série 5 » for a set past the plan.
    static func title(_ due: DueSet) -> String {
        if due.warmup { return String(localized: "Montée \(due.number) sur \(due.of)", table: "Session") }
        if due.added { return String(localized: "Série \(due.number)", table: "Session") }
        return String(localized: "Série \(due.number) sur \(due.of)", table: "Session")
    }

    /// The line under the load `weightKg`, in one plain sentence; it never suggests a load to come.
    /// A heavier load says the gap between the two loads as shown, so in pounds it matches them.
    /// A rise that rounds to nothing in the unit (62,5 to 62,75 kg, both 138 lb) reads as the same
    /// load, aiming for `top`.
    static func progression(_ line: Progression, weightKg: Double, timed: Bool, top: Int? = nil) -> String {
        switch line {
        case .warmup:
            String(localized: "Montée légère, sans forcer", table: "Session")
        case .sameLoad(let top):
            String(localized: "Même charge, vise \(top) reps", table: "Session")
        case .heavier(let byKg) where weight(weightKg - byKg) == weight(weightKg) && top != nil:
            String(localized: "Même charge, vise \(top ?? 0) reps", table: "Session")
        case .heavier(let byKg):
            String(localized: "+\(gap(from: weightKg - byKg, to: weightKg))\u{202F}\(symbol) depuis la dernière fois", table: "Session")
        case .firstTime(let low, let high) where timed:
            String(localized: "Cible\u{202F}: \(low) à \(high)\u{202F}s", table: "Session")
        case .firstTime(let low, let high):
            String(localized: "Cible\u{202F}: \(low) à \(high) reps", table: "Session")
        case .holdLonger(let bySeconds, let last):
            String(localized: "+\(bySeconds)\u{202F}s sur la dernière fois (\(last)\u{202F}s)", table: "Session")
        case .holdSame(let last):
            String(localized: "Comme la dernière fois\u{202F}: \(last)\u{202F}s", table: "Session")
        }
    }
}
