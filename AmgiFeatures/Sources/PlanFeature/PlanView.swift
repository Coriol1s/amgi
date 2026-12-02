//
//  PlanView.swift
//  PlanFeature
//
//  The Plan tab: exam countdown and pace, today's goals, what's next, cards
//  due (what the Study tab used to show) and the syllabus by subject.
//

package import AnkiKit
import AppCore
import AppShared
import Dependencies
package import SwiftUI
import Theme
import UI

package struct PlanView: View {
    /// Opens the reviewer for a deck (RootView's full-screen review cover).
    let onStudyDeck: (DeckID) -> Void
    let refreshID: UUID

    package init(refreshID: UUID, onStudyDeck: @escaping (DeckID) -> Void) {
        self.refreshID = refreshID
        self.onStudyDeck = onStudyDeck
    }

    @Dependency(\.collectionStore) private var store
    @Environment(\.palette) private var palette
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var model = PlanModel()
    @State private var sheet: PlanSheet?

    package var body: some View {
        ScrollView {
            content
                .padding(.horizontal, AmgiSpacing.lg)
                .padding(.bottom, AmgiSpacing.xxl)
                .frame(maxWidth: sizeClass == .regular ? 1100 : .infinity)
                .frame(maxWidth: .infinity)
        }
        .background(palette.background)
        .navigationTitle("Plan")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Add QBank Questions…", systemImage: "text.viewfinder") { sheet = .addQuestions }
                    Button("Add a Task…", systemImage: "checklist") { sheet = .addTask }
                    Button("Add a Subject…", systemImage: "plus") { sheet = .addSubject }
                    Button("Mark Videos from Marrow…", systemImage: "bolt") { sheet = .marrowHelp }
                    Button("Plan Settings", systemImage: "gearshape") { sheet = .settings }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Plan options")
            }
        }
        .refreshable { await model.load() }
        .task(id: TaskKey(generation: store.generation, refresh: refreshID)) { await model.load() }
        .onChange(of: model.needsSetup, initial: true) { _, needs in
            if needs, sheet == nil { sheet = .setup }
        }
        .sheet(item: $sheet) { which in
            NavigationStack { sheetContent(which) }
        }
    }

    private struct TaskKey: Hashable {
        var generation: Int
        var refresh: UUID
    }

    @ViewBuilder
    private func sheetContent(_ which: PlanSheet) -> some View {
        switch which {
        case .setup, .settings:
            PlanSettingsView(model: model, isFirstRun: which == .setup)
        case .addSubject:
            AddSubjectView(model: model)
        case .marrowHelp:
            MarrowPromptHelpView()
        case .logQBank(let chapterID):
            LogQBankView(model: model, chapterID: chapterID)
        case .addTask:
            TaskEditView(model: model, target: .new(defaultDay: Date()))
        case .addQuestions:
            AddQuestionsView(plan: model)
        }
    }

    // MARK: Layout

    @ViewBuilder
    private var content: some View {
        if sizeClass == .regular {
            // iPad: two columns.
            HStack(alignment: .top, spacing: AmgiSpacing.xl) {
                VStack(spacing: AmgiSpacing.lg) {
                    countdownCard
                    todayPlanCard
                    goalsCard
                    upNextCard
                }
                .frame(maxWidth: .infinity)
                VStack(spacing: AmgiSpacing.lg) {
                    cardsCard
                    weakAreasCard
                    syllabusSection
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.top, AmgiSpacing.md)
        } else {
            VStack(spacing: AmgiSpacing.lg) {
                if let message = model.errorMessage { errorBanner(message) }
                countdownCard
                upNextCard
                todayPlanCard
                goalsCard
                cardsCard
                weakAreasCard
                syllabusSection
            }
            .padding(.top, AmgiSpacing.sm)
        }
    }

    private func errorBanner(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .amgiFont(.caption)
            .foregroundStyle(palette.danger)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Countdown

    private var countdownCard: some View {
        AmgiCard {
            VStack(alignment: .leading, spacing: AmgiSpacing.md) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: AmgiSpacing.xxs) {
                        Text("\(model.state.settings.examName.uppercased()) IN")
                            .amgiFont(.captionBold)
                            .foregroundStyle(palette.textSecondary)
                        if let days = model.daysLeft {
                            HStack(alignment: .firstTextBaseline, spacing: AmgiSpacing.xs) {
                                Text("\(days)")
                                    .amgiFont(size: 52, weight: .bold, tracking: -1.5, relativeTo: .largeTitle)
                                    .monospacedDigit()
                                Text(days == 1 ? "day" : "days")
                                    .amgiFont(.cardTitle)
                            }
                            .foregroundStyle(palette.textPrimary)
                        } else {
                            Button("Set your exam date") { sheet = .setup }
                                .amgiFont(.cardTitle)
                                .frame(minHeight: 44)
                        }
                        if let exam = model.state.settings.examDate {
                            Text(exam.formatted(date: .long, time: .omitted))
                                .amgiFont(.caption)
                                .foregroundStyle(palette.textSecondary)
                        }
                    }
                    Spacer(minLength: AmgiSpacing.sm)
                    paceBadge
                }

                let tally = model.tally
                if tally.chapters > 0 {
                    VStack(alignment: .leading, spacing: AmgiSpacing.xs) {
                        HStack {
                            Text("Syllabus \(tally.fraction.percentText)")
                                .amgiFont(.captionBold)
                            Spacer()
                            Text("\(tally.complete) of \(tally.chapters) chapters")
                                .amgiFont(.caption)
                                .foregroundStyle(palette.textSecondary)
                        }
                        .foregroundStyle(palette.textPrimary)
                        PlanBar(value: tally.fraction, color: palette.accent, height: 8)
                        paceLine
                    }
                }
            }
        }
    }

    private var paceBadge: some View {
        let status = model.pace.status
        return Label(status.label, systemImage: status.symbol)
            .amgiFont(.captionBold)
            .foregroundStyle(status.color(palette))
            .padding(.horizontal, AmgiSpacing.sm)
            .padding(.vertical, AmgiSpacing.xs)
            .background(Capsule().fill(status.color(palette).opacity(0.12)))
            .fixedSize()
    }

    @ViewBuilder
    private var paceLine: some View {
        let pace = model.pace
        if let needed = pace.neededPerDay, pace.status != .done {
            Text("Need \(needed.formatted(.number.precision(.fractionLength(1)))) chapters a day · last 7 days: \(pace.recentPerDay.formatted(.number.precision(.fractionLength(1))))")
                .amgiFont(.caption)
                .foregroundStyle(palette.textSecondary)
        }
    }

    // MARK: Today's plan

    private var todayPlanCard: some View {
        let tasks = model.todayTasks
        let done = tasks.filter { model.isDone($0) }.count
        return AmgiCard {
            VStack(alignment: .leading, spacing: AmgiSpacing.sm) {
                HStack {
                    Text("Today's plan")
                        .amgiFont(.bodyEmphasis)
                        .foregroundStyle(palette.textPrimary)
                    Spacer()
                    if !tasks.isEmpty {
                        Text("\(done)/\(tasks.count)")
                            .amgiFont(.captionBold, .monospacedDigits)
                            .foregroundStyle(done == tasks.count ? palette.positive : palette.textSecondary)
                    }
                }
                if tasks.isEmpty {
                    Text("Nothing planned for today yet.")
                        .amgiFont(.caption)
                        .foregroundStyle(palette.textSecondary)
                } else {
                    VStack(spacing: 0) {
                        ForEach(tasks.prefix(6)) { task in
                            TaskRow(
                                task: task,
                                isDone: model.isDone(task),
                                isOverdue: model.isOverdue(task),
                                onToggle: { Task { await model.toggleTask(task) } }
                            )
                        }
                    }
                    if tasks.count > 6 {
                        Text("+\(tasks.count - 6) more")
                            .amgiFont(.caption)
                            .foregroundStyle(palette.textSecondary)
                    }
                }
                HStack(spacing: AmgiSpacing.sm) {
                    NavigationLink {
                        PlannerView(model: model)
                    } label: {
                        Label("Planner", systemImage: "calendar")
                            .amgiFont(.bodyEmphasis)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    Button {
                        sheet = .addTask
                    } label: {
                        Label("Add task", systemImage: "plus")
                            .amgiFont(.bodyEmphasis)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                }
                .tint(palette.accent)
            }
        }
    }

    // MARK: Goals

    private var goalsCard: some View {
        AmgiCard {
            VStack(alignment: .leading, spacing: AmgiSpacing.md) {
                HStack {
                    Text("Today's goals")
                        .amgiFont(.bodyEmphasis)
                        .foregroundStyle(palette.textPrimary)
                    Spacer()
                    let streak = model.streak
                    Label("\(streak)-day streak", systemImage: "flame.fill")
                        .amgiFont(.captionBold)
                        .foregroundStyle(streak > 0 ? palette.danger : palette.textSecondary)
                }
                let today = model.today
                let settings = model.state.settings
                let cards = model.cards
                HStack {
                    PlanGoalRing(label: "Videos", done: today.videos, goal: settings.dailyVideoGoal, color: palette.accent)
                    PlanGoalRing(label: "QBanks", done: today.qbanks, goal: settings.dailyQBankGoal, color: palette.warning)
                    PlanGoalRing(
                        label: "Cards",
                        done: cards.reviewedToday,
                        goal: max(1, cards.reviewedToday + cards.total),
                        color: palette.cardStateMature
                    )
                }
            }
        }
    }

    // MARK: Up next

    @ViewBuilder
    private var upNextCard: some View {
        if let video = model.nextVideo {
            AmgiCard {
                VStack(alignment: .leading, spacing: AmgiSpacing.md) {
                    VStack(alignment: .leading, spacing: AmgiSpacing.xxs) {
                        Text("UP NEXT · \(video.subjectName.uppercased()) › \(video.systemName.uppercased())")
                            .amgiFont(.micro)
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(2)
                        Text(video.chapterName)
                            .amgiFont(.cardTitle)
                            .foregroundStyle(palette.textPrimary)
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: AmgiSpacing.sm) { upNextButtons(video) }
                        VStack(spacing: AmgiSpacing.sm) { upNextButtons(video) }
                    }
                    if let qbank = model.next, qbank.kind == .qbank, qbank.chapterID != video.chapterID {
                        Button {
                            sheet = .logQBank(qbank.chapterID)
                        } label: {
                            Label("QBank waiting: \(qbank.chapterName)", systemImage: "list.bullet.clipboard")
                                .amgiFont(.caption)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .foregroundStyle(palette.warning)
                    }
                }
            }
        } else if model.state.syllabus.subjects.isEmpty, model.loaded {
            emptySyllabusCard
        }
    }

    @ViewBuilder
    private func upNextButtons(_ item: PlanNextItem) -> some View {
        Button {
            Task { await model.set(.video, chapterID: item.chapterID, done: true, result: nil) }
        } label: {
            Label("Mark watched", systemImage: "checkmark")
                .amgiFont(.bodyEmphasis)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .tint(palette.accent)
        Button {
            sheet = .logQBank(item.chapterID)
        } label: {
            Label("Log QBank", systemImage: "list.bullet.clipboard")
                .amgiFont(.bodyEmphasis)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .tint(palette.accent)
    }

    private var emptySyllabusCard: some View {
        AmgiCard {
            VStack(alignment: .leading, spacing: AmgiSpacing.sm) {
                Text("No syllabus yet")
                    .amgiFont(.cardTitle)
                    .foregroundStyle(palette.textPrimary)
                Text("Chapters appear here automatically from decks tagged Marrow_ED8::Subject::System::Chapter. For other subjects, paste a chapter list.")
                    .amgiFont(.caption)
                    .foregroundStyle(palette.textSecondary)
                Button("Add a Subject…") { sheet = .addSubject }
                    .buttonStyle(.borderedProminent)
                    .frame(minHeight: 44)
            }
        }
    }

    // MARK: Cards due

    private var cardsCard: some View {
        let cards = model.cards
        return AmgiCard {
            VStack(alignment: .leading, spacing: AmgiSpacing.md) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: AmgiSpacing.xxs) {
                        Text("Flashcards due")
                            .amgiFont(.bodyEmphasis)
                            .foregroundStyle(palette.textPrimary)
                        Text("\(cards.newCount) new · \(cards.learnCount) learning · \(cards.reviewCount) review")
                            .amgiFont(.caption)
                            .foregroundStyle(palette.textSecondary)
                    }
                    Spacer()
                    Text("\(cards.total)")
                        .amgiFont(size: 34, weight: .bold, relativeTo: .title)
                        .monospacedDigit()
                        .foregroundStyle(palette.textPrimary)
                }
                if let deck = cards.sessionDeck, cards.total > 0 {
                    Button {
                        onStudyDeck(deck)
                    } label: {
                        Label("Begin Session", systemImage: "play.fill")
                            .amgiFont(.bodyEmphasis)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.cardStateMature)
                } else {
                    Label("All caught up for today", systemImage: "checkmark.circle.fill")
                        .amgiFont(.caption)
                        .foregroundStyle(palette.positive)
                }
                if !cards.dueDecks.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(cards.dueDecks) { deck in
                            Button {
                                onStudyDeck(deck.id)
                            } label: {
                                HStack {
                                    Text(deck.name)
                                        .amgiFont(.body)
                                        .foregroundStyle(palette.textPrimary)
                                        .lineLimit(1)
                                    Spacer()
                                    Text("\(deck.due)")
                                        .amgiFont(.captionBold, .monospacedDigits)
                                        .foregroundStyle(palette.textSecondary)
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(palette.textTertiary)
                                }
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            if deck.id != cards.dueDecks.last?.id { Divider() }
                        }
                    }
                }
            }
        }
    }

    // MARK: Weak areas

    @ViewBuilder
    private var weakAreasCard: some View {
        if !model.state.syllabus.subjects.isEmpty {
            let weak = model.weakChapters.filter { $0.weakness.level >= .watch }.prefix(3)
            AmgiCard {
                VStack(alignment: .leading, spacing: AmgiSpacing.sm) {
                    HStack {
                        Text("Weak areas")
                            .amgiFont(.bodyEmphasis)
                            .foregroundStyle(palette.textPrimary)
                        Spacer()
                        NavigationLink {
                            WeakAreasView(model: model, onStudyDeck: onStudyDeck)
                        } label: {
                            Text(model.weakness.isEmpty ? "Check" : "See all")
                                .amgiFont(.captionBold)
                                .frame(minHeight: 44)
                        }
                    }
                    if model.weakness.isEmpty {
                        Text("See which chapters your flashcards say need work.")
                            .amgiFont(.caption)
                            .foregroundStyle(palette.textSecondary)
                    } else if weak.isEmpty {
                        Label("No weak chapters right now", systemImage: "checkmark.circle.fill")
                            .amgiFont(.caption)
                            .foregroundStyle(palette.positive)
                    } else {
                        ForEach(Array(weak)) { item in
                            HStack {
                                Circle()
                                    .fill(item.weakness.level == .weak ? palette.danger : palette.warning)
                                    .frame(width: 8, height: 8)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.chapter.name)
                                        .amgiFont(.body)
                                        .foregroundStyle(palette.textPrimary)
                                        .lineLimit(1)
                                    Text(item.systemName)
                                        .amgiFont(.micro)
                                        .foregroundStyle(palette.textTertiary)
                                }
                                Spacer()
                                if let rate = item.weakness.failRate {
                                    Text("\(Int((rate * 100).rounded()))% failed")
                                        .amgiFont(.micro, .monospacedDigits)
                                        .foregroundStyle(palette.textSecondary)
                                }
                            }
                            .frame(minHeight: 36)
                        }
                    }
                    Button {
                        sheet = .addQuestions
                    } label: {
                        Label("Add QBank questions not in notes", systemImage: "text.viewfinder")
                            .amgiFont(.bodyEmphasis)
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .tint(palette.accent)
                }
            }
        }
    }

    // MARK: Syllabus

    @ViewBuilder
    private var syllabusSection: some View {
        if !model.state.syllabus.subjects.isEmpty {
            VStack(alignment: .leading, spacing: AmgiSpacing.sm) {
                PlanSectionHeader(title: "Syllabus")
                VStack(spacing: 0) {
                    ForEach(model.state.syllabus.subjects) { subject in
                        NavigationLink {
                            SubjectView(model: model, subjectID: subject.id)
                        } label: {
                            subjectRow(subject)
                        }
                        .buttonStyle(.plain)
                        if subject.id != model.state.syllabus.subjects.last?.id {
                            Divider().padding(.leading, AmgiSpacing.lg)
                        }
                    }
                }
                .background(RoundedRectangle(cornerRadius: AmgiRadius.hero, style: .continuous).fill(palette.surface))
            }
        }
    }

    private func subjectRow(_ subject: PlanSubject) -> some View {
        let tally = PlanMath.tally(subject.chapters, progress: model.state.progress)
        return VStack(alignment: .leading, spacing: AmgiSpacing.xs) {
            HStack {
                Text(subject.name)
                    .amgiFont(.bodyEmphasis)
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                Text("\(tally.videos)/\(tally.chapters) videos · \(tally.qbanks) QBanks")
                    .amgiFont(.caption, .monospacedDigits)
                    .foregroundStyle(palette.textSecondary)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.textTertiary)
            }
            PlanBar(value: tally.fraction, color: tally.complete == tally.chapters && tally.chapters > 0 ? palette.positive : palette.accent)
        }
        .padding(.horizontal, AmgiSpacing.lg)
        .padding(.vertical, AmgiSpacing.md)
        .frame(minHeight: 56)
        .contentShape(Rectangle())
    }
}

enum PlanSheet: Identifiable, Equatable {
    case setup
    case settings
    case addSubject
    case marrowHelp
    case addTask
    case addQuestions
    case logQBank(String)

    var id: String {
        switch self {
        case .setup: "setup"
        case .settings: "settings"
        case .addSubject: "addSubject"
        case .marrowHelp: "marrowHelp"
        case .addTask: "addTask"
        case .addQuestions: "addQuestions"
        case .logQBank(let id): "qbank-\(id)"
        }
    }
}
