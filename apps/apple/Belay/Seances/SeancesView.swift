import BelayCore
import SwiftUI
import os

/// Séances: the program and the sessions kept. The segment chosen is the shell's, so it stays
/// while the app runs.
struct SeancesView: View {
    enum Segment: Hashable, CaseIterable {
        case programme, historique, exercices

        var title: Text {
            switch self {
            case .programme: Text("Programme", tableName: "Seances")
            case .historique: Text("Historique", tableName: "Seances")
            case .exercices: Text("Exercices", tableName: "Exercices")
            }
        }
    }

    let training: TrainingModel
    /// The Activité sheet's, which an activity of the history opens.
    let corps: CorpsModel
    @Binding var segment: Segment
    /// Pushes a session's preview.
    let openPreview: (String) -> Void
    @State private var choosing = false
    /// The history's activity tapped, which Activité opens on.
    @State private var opened: ActivityRow?
    /// Exercices' search, kept while the app runs as the segment is.
    @State private var query = ""
    /// The rhythm sheet's choices while it shows.
    @State private var rhythm: RhythmChoices?
    /// « Saisir une séance »'s choices while its sheet shows.
    @State private var logging: LogChoices?
    @Environment(\.push) private var push

    private static let log = Logger(subsystem: "cloud.libresoftware.belay", category: "seances")

    var body: some View {
        List {
            Section {
                Picker(selection: $segment) {
                    ForEach(Segment.allCases, id: \.self) { $0.title.tag($0) }
                } label: {
                    Text("Afficher", tableName: "Seances")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.large)
                .sensoryFeedback(.selection, trigger: segment)
                .listRowBackground(Color.clear)
                .listRowInsets(.all, 0)
            }
            switch segment {
            case .programme:
                ProgrammeSection(
                    state: training.programmeState, programs: training.programs,
                    activeId: training.activeProgramId, openPreview: openPreview,
                    choose: { choosing = true }, changeRhythm: { rhythm = training.rhythmChoices() })
            case .historique:
                if training.canLog { logEntry }
                HistorySection(weeks: training.weeks) { opened = $0 }
            case .exercices:
                ExercisesSection(training: training, query: query)
            }
        }
        .belayList()
        .modifier(ExerciseSearch(on: segment == .exercices, query: $query))
        .navigationTitle(Text(AppTab.seances.title))
        .largeTitleOnly()
        #if DEBUG
            .task {
                if let opened = Fixture.takeAfterwards() {
                    segment = .historique
                    push(.afterwards(code: opened.code, date: opened.date, minutes: opened.minutes))
                }
            }
        #endif
        .sheet(isPresented: Binding(get: { logging != nil }, set: { if !$0 { logging = nil } })) {
            if let logging {
                LogSessionSheet(training: training, choices: logging) { code, date, minutes in
                    push(.afterwards(code: code, date: date, minutes: minutes))
                }
            }
        }
        .sheet(item: $rhythm) { RhythmSheet(training: training, choices: $0) }
        .sheet(isPresented: $choosing) {
            ProgramChoiceSheet(programs: training.programs, activeId: training.activeProgramId) { id in
                choose(id)
            }
        }
        .sheet(isPresented: Binding(get: { opened != nil }, set: { if !$0 { opened = nil } })) {
            if let opened { ActivitySheet(corps: corps, day: opened.date, picked: opened.id) }
        }
    }

    /// « Saisir une séance », for a session done without the app.
    private var logEntry: some View {
        Section {
            Button {
                logging = training.logChoices()
            } label: {
                // A row of its own, not a Label: a list's label style holds each line to one height,
                // and the audit reads both lines as clipped.
                HStack(spacing: 14) {
                    Image(systemName: "plus").foregroundStyle(.ink).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Saisir une séance", tableName: "Seances").font(.body.weight(.medium)).foregroundStyle(.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("faite sans l’app, un autre jour", tableName: "Seances").font(.subheadline)
                            .foregroundStyle(.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("history-log")
        }
        .listRowBackground(Color.surface)
    }

    private func choose(_ id: String) {
        do {
            try training.chooseProgram(id)
            choosing = false
        } catch {
            // The sheet stays open on the list as it stands: the tap can be tried again.
            Self.log.error("program not chosen: \(String(describing: error), privacy: .public)")
        }
    }
}

/// Exercices' search field, under Séances' large title while that segment shows.
private struct ExerciseSearch: ViewModifier {
    let on: Bool
    @Binding var query: String

    func body(content: Content) -> some View {
        if on {
            content.searchable(
                text: $query, placement: .navigationBarDrawer(displayMode: .always),
                prompt: Text("Rechercher un exercice", tableName: "Exercices"))
        } else {
            content
        }
    }
}
