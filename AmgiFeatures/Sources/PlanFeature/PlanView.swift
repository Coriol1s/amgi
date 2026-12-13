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
package import Foundation
package import SwiftUI
import Theme
import UI

package struct PlanView: View {
    /// Opens the reviewer for a deck (RootView's full-screen review cover).
    let onStudyDeck: (DeckID) -> Void
    let refreshID: UUID
    /// Switches to the Calendar tab, where tasks are planned.
    let onOpenCalendar: () -> Void

    package init(refreshID: UUID, onStudyDeck: @escaping (DeckID) -> Void, onOpenCalendar: @escaping () -> Void = {}) {
        self.refreshID = refreshID
        self.onStudyDeck = onStudyDeck
        self.onOpenCalendar = onOpenCalendar
    }

    @Dependency(\.collectionStore) private var store
    @Environment(\.palette) private var palette
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.cardFraming) private var cardFraming
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var model = PlanModel.shared
    @State private var sheet: PlanSheet?
    @AppStorage("vitals.plan.syllabusAsMap") private var syllabusAsMap = true

    private var defaultPlanTarget: PlanReminderTargetDay {
        Calendar.current.component(.hour, from: Date()) >= 18 ? .tomorrow : .today
    }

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
            if model.refreshing && model.loaded {
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Updating…")
                            .amgiFont(.micro)
                            .foregroundStyle(palette.textSecondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            if !model.state.syllabus.subjects.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        sheet = .chapterSearch
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("Find chapter")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Add QBank Questions…", systemImage: "text.viewfinder") { sheet = .addQuestions }
                    Button("Import Video Lengths…", systemImage: "film.stack") { sheet = .importVideoDurations }
                    Button("Add a Subject…", systemImage: "plus") { sheet = .addSubject }
                    Button("Catch Up from Screenshots…", systemImage: "checklist.checked") { sheet = .catchUp }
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
        .task(id: TaskKey(generation: store.generation, refresh: refreshID)) {
            await model.loadIfNeeded(key: "\(store.generation)|\(refreshID)")
        }
        .onChange(of: model.needsSetup, initial: true) { _, needs in
            if needs, sheet == nil { sheet = .setup }
        }
        .onChange(of: model.pendingPlanDayTarget, initial: true) { _, target in
            if let target {
                sheet = .planDay(target)
                model.pendingPlanDayTarget = nil
            }
        }
        .onChange(of: FocusModel.shared.active == nil) { _, isIdle in
            if isIdle {
                Task { await model.refreshTodayStudySeconds() }
            }
        }
        .sheet(item: $sheet) { which in
            NavigationStack { sheetContent(which) }
        }
        .overlay(alignment: .top) { celebrationBanner }
        .overlay(alignment: .bottom) { toastBanner }
        .sensoryFeedback(.success, trigger: model.celebration?.id)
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
        case .editTask(let task):
            TaskComposerView(model: model, target: .edit(task), onStudyDeck: onStudyDeck)
        case .addQuestions:
            AddQuestionsView(plan: model)
        case .catchUp:
            CatchUpView(model: model)
        case .upNextSystems:
            UpNextSystemsSheet(model: model)
        case .importVideoDurations:
            VideoDurationImportView(model: model)
        case .paceCalculator:
            PaceCalculatorSheet(model: model)
        case .planDay(let target):
            PlanDaySheet(model: model, initialTarget: target)
        case .eveningWrapUp:
            EveningWrapUpSheet(model: model) {
                Task {
                    try? await Task.sleep(for: .milliseconds(350))
                    sheet = .planDay(model.isWrapUpOfYesterday ? .today : .tomorrow)
                }
            }
        case .chapterSearch:
            GlobalChapterSearchView(model: model) { chapterID in
                Task {
                    try? await Task.sleep(for: .milliseconds(350))
                    sheet = .logQBank(chapterID)
                }
            }
        case .spacedRevisions:
            SpacedRevisionSheet(model: model)
        }
    }

    // MARK: Layout

    @ViewBuilder
    private var content: some View {
        if sizeClass == .regular {
            // iPad: two columns with Up Next promoted to top right.
            VStack(spacing: AmgiSpacing.md) {
                if let message = model.errorMessage { errorBanner(message) }
                if !model.state.syllabus.subjects.isEmpty { searchPill }
                HStack(alignment: .top, spacing: AmgiSpacing.xl) {
                    VStack(spacing: AmgiSpacing.lg) {
                        countdownCard
                        todayPlanCard
                        goalsCard
                    }
                    .frame(maxWidth: .infinity)
                    VStack(spacing: AmgiSpacing.lg) {
                        upNextCard
                        cardsCard
                        weakAreasCard
                        syllabusSection
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(.top, AmgiSpacing.md)
        } else {
            VStack(spacing: AmgiSpacing.lg) {
                if let message = model.errorMessage { errorBanner(message) }
                if !model.state.syllabus.subjects.isEmpty { searchPill }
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

    private var searchPill: some View {
        Button {
            sheet = .chapterSearch
        } label: {
            HStack(spacing: AmgiSpacing.sm) {
                Image(systemName: "magnifyingglass")
                    .amgiFont(.captionBold)
                Text("Search chapters across all subjects…")
                    .amgiFont(.caption)
                Spacer()
            }
            .foregroundStyle(palette.textTertiary)
            .padding(.horizontal, AmgiSpacing.md)
            .frame(minHeight: 40)
            .background(Capsule().fill(palette.surface))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Search chapters across all subjects")
    }

    private func errorBanner(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .amgiFont(.caption)
            .foregroundStyle(palette.danger)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Celebration and toast

    @ViewBuilder
    private var celebrationBanner: some View {
        if let c = model.celebration {
            HStack(spacing: AmgiSpacing.md) {
                Image(systemName: c.level == .chapter ? "checkmark.seal.fill" : "trophy.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(c.level == .chapter ? palette.positive : palette.warning)
                    .symbolEffect(.bounce, value: c.id)
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.heading).amgiFont(.bodyEmphasis)
                    Text(c.title).amgiFont(.caption).foregroundStyle(palette.textSecondary)
                }
                Spacer()
            }
            .padding(AmgiSpacing.lg)
            .background(RoundedRectangle(cornerRadius: AmgiRadius.hero, style: .continuous).fill(palette.surfaceElevated))
            .amgiChromeShadow(RoundedRectangle(cornerRadius: AmgiRadius.hero, style: .continuous))
            .padding(.horizontal, AmgiSpacing.lg)
            .padding(.top, AmgiSpacing.sm)
            .transition(.move(edge: .top).combined(with: .opacity))
            .onTapGesture { model.celebration = nil }
            .task(id: c.id) {
                try? await Task.sleep(for: .seconds(c.level == .chapter ? 2.5 : 4))
                withAnimation(AmgiMotion.standard) { model.celebration = nil }
            }
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder
    private var toastBanner: some View {
        if let toast = model.toast {
            Text(toast)
                .amgiFont(.caption)
                .padding(.horizontal, AmgiSpacing.lg)
                .padding(.vertical, AmgiSpacing.sm)
                .background(Capsule().fill(palette.surfaceElevated))
                .amgiChromeShadow(Capsule())
                .padding(.bottom, AmgiSpacing.lg)
                .transition(.opacity)
                .task(id: toast) {
                    try? await Task.sleep(for: .seconds(3))
                    withAnimation(AmgiMotion.standard) { model.toast = nil }
                }
        }
    }

    // MARK: Countdown

    private var countdownCard: some View {
        AmgiCard {
            VStack(alignment: .leading, spacing: AmgiSpacing.md) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: AmgiSpacing.xxs) {
                        Text("\(model.state.settings.examName.uppercased()) IN · \(model.state.settings.roundName.uppercased())")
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
                if tally.chapters > 0 || !model.state.syllabus.subjects.isEmpty {
                    let overallFrac = model.overallFraction
                    let workload = model.videoWorkload
                    VStack(alignment: .leading, spacing: AmgiSpacing.xs) {
                        HStack {
                            Text("Syllabus \(overallFrac.percentText)")
                                .amgiFont(.captionBold)
                            Spacer()
                            Text("\(tally.complete) of \(tally.chapters) chapters · \(hoursLabel(workload.totalAdjustedMinutes)) video left")
                                .amgiFont(.caption, .monospacedDigits)
                                .foregroundStyle(palette.textSecondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .foregroundStyle(palette.textPrimary)
                        PlanBar(value: overallFrac, color: palette.accent, height: 6)
                        paceLine

                        Divider().padding(.vertical, 2)

                        HStack(spacing: AmgiSpacing.sm) {
                            if let proj = model.currentProjection {
                                HStack(spacing: 4) {
                                    if proj.leftTodayMinutes == 0, proj.doneTodayMinutes > 0 {
                                        Text("Goal met today")
                                            .foregroundStyle(palette.positive)
                                    } else {
                                        Text("Need \(hoursLabel(proj.leftTodayMinutes)) today")
                                            .foregroundStyle(palette.textPrimary)
                                    }
                                    if proj.doneTodayMinutes > 0 {
                                        Text("(\(hoursLabel(proj.doneTodayMinutes)) done)")
                                            .foregroundStyle(palette.textTertiary)
                                    }
                                }
                                .amgiFont(.captionBold, .monospacedDigits)
                                .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            Button("Adjust timeframe ›") {
                                sheet = .paceCalculator
                            }
                            .amgiFont(.captionBold)
                            .foregroundStyle(palette.link)
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private var paceBadge: some View {
        let status = model.pace.status
        return HStack(spacing: 6) {
            Circle()
                .fill(status.color(palette))
                .frame(width: 6, height: 6)
            Text(status.label)
                .amgiFont(.captionBold)
                .foregroundStyle(status.color(palette))
        }
        .fixedSize()
    }

    @ViewBuilder
    private var paceLine: some View {
        let pace = model.pace
        if let needed = pace.neededPerDay, pace.status != .done {
            Text("Need \(needed.formatted(.number.precision(.fractionLength(1)))) chapters/day · last 7d: \(pace.recentPerDay.formatted(.number.precision(.fractionLength(1))))")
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
                    Text("Nothing planned for today yet. Tap Plan Day to slot chapters in free time.")
                        .amgiFont(.caption)
                        .foregroundStyle(palette.textSecondary)
                } else {
                    VStack(spacing: 0) {
                        ForEach(tasks.prefix(8)) { task in
                            TaskRow(
                                task: task,
                                isDone: model.isDone(task),
                                isOverdue: model.isOverdue(task),
                                tagColor: model.color(for: task),
                                tagName: model.tag(for: task)?.name,
                                onToggle: { Task { await model.toggleTask(task) } },
                                onPlay: { Task { await FocusModel.shared.start(task) } },
                                isTiming: FocusModel.shared.isActive(task)
                            )
                            .contentShape(Rectangle())
                            .onTapGesture { sheet = .editTask(task) }
                        }
                    }
                    if tasks.count > 8 {
                        Button("+\(tasks.count - 8) more in Calendar") { onOpenCalendar() }
                            .amgiFont(.caption)
                            .frame(minHeight: 36)
                    }
                }

                HStack(spacing: AmgiSpacing.sm) {
                    Button {
                        sheet = .planDay(defaultPlanTarget)
                    } label: {
                        Text("Plan Day")
                            .amgiFont(.bodyEmphasis)
                            .foregroundStyle(colorScheme == .dark ? palette.link : palette.accent)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(
                                RoundedRectangle(cornerRadius: AmgiRadius.control, style: .continuous)
                                    .fill(palette.accent.opacity(colorScheme == .dark ? 0.18 : 0.14))
                            )
                    }
                    .buttonStyle(.plain)

                    Button {
                        sheet = .eveningWrapUp
                    } label: {
                        Text("Evening Wrap-Up")
                            .amgiFont(.bodyEmphasis)
                            .foregroundStyle(palette.textPrimary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(
                                RoundedRectangle(cornerRadius: AmgiRadius.control, style: .continuous)
                                    .fill(palette.surfaceElevated)
                            )
                    }
                    .buttonStyle(.plain)
                }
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
                    Text("\(streak)-day streak")
                        .amgiFont(.captionBold, .monospacedDigits)
                        .foregroundStyle(streak > 0 ? palette.textPrimary : palette.textSecondary)
                }
                let today = model.today
                let settings = model.state.settings
                let cards = model.cards
                let studiedMinutes = Int(model.todayStudySeconds / 60)
                let goalMinutes = max(0, settings.dailyStudyMinutes)
                HStack(spacing: AmgiSpacing.xs) {
                    PlanGoalRing(label: "Videos", done: today.videos, goal: settings.dailyVideoGoal, color: palette.accent)
                    PlanGoalRing(label: "QBanks", done: today.qbanks, goal: settings.dailyQBankGoal, color: palette.warning)
                    PlanGoalRing(
                        label: "Cards",
                        done: cards.reviewedToday,
                        goal: max(1, cards.reviewedToday + cards.total),
                        color: palette.cardStateMature
                    )
                    PlanGoalRing(
                        label: "Hours",
                        done: studiedMinutes,
                        goal: goalMinutes,
                        color: palette.positive,
                        valueText: goalMinutes > 0
                            ? "\(FocusFormat.duration(model.todayStudySeconds))/\(FocusFormat.duration(TimeInterval(goalMinutes * 60)))"
                            : FocusFormat.duration(model.todayStudySeconds)
                    )
                }
            }
        }
    }

    // MARK: Up next

    @ViewBuilder
    private var upNextCard: some View {
        if model.state.syllabus.subjects.isEmpty, model.loaded {
            emptySyllabusCard
        } else {
            let items = model.nextPerSystem
            AmgiCard {
                VStack(alignment: .leading, spacing: AmgiSpacing.md) {
                    HStack(alignment: .center) {
                        Text("Up next")
                            .amgiFont(.bodyEmphasis)
                            .foregroundStyle(palette.textPrimary)
                        Spacer()
                        Button {
                            sheet = .upNextSystems
                        } label: {
                            Label("Subjects", systemImage: "slider.horizontal.3")
                                .amgiFont(.captionBold)
                                .foregroundStyle(palette.accent)
                                .padding(.horizontal, AmgiSpacing.sm)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(palette.accent.opacity(0.12)))
                        }
                        .buttonStyle(.plain)
                    }

                    if items.isEmpty {
                        if let video = model.nextVideo {
                            VStack(alignment: .leading, spacing: AmgiSpacing.sm) {
                                Text("\(video.subjectName.uppercased()) › \(video.systemName.uppercased())")
                                    .amgiFont(.micro)
                                    .foregroundStyle(palette.textSecondary)
                                    .lineLimit(2)
                                Text(video.chapterName)
                                    .amgiFont(.cardTitle)
                                    .foregroundStyle(palette.textPrimary)
                                ViewThatFits(in: .horizontal) {
                                    HStack(spacing: AmgiSpacing.sm) { upNextButtons(video) }
                                    VStack(spacing: AmgiSpacing.sm) { upNextButtons(video) }
                                }
                            }
                        } else {
                            VStack(alignment: .leading, spacing: AmgiSpacing.sm) {
                                Text("Choose which subjects or systems you want to track in Up Next.")
                                    .amgiFont(.caption)
                                    .foregroundStyle(palette.textSecondary)
                                Button("Choose Subjects & Systems…") { sheet = .upNextSystems }
                                    .amgiFont(.bodyEmphasis)
                            }
                        }
                    } else {
                        VStack(spacing: AmgiSpacing.sm) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                if index > 0 {
                                    Divider()
                                }
                                upNextRow(item)
                            }
                        }
                    }
                }
            }
            .task(id: items.map(\.chapterID)) {
                await model.loadCardCountsForUpNext()
            }
        }
    }

    private func upNextRow(_ item: PlanMath.SystemNextItem) -> some View {
        let subjectColor = model.color(for: model.subjectTags.tag(forSubjectName: item.subjectName)) ?? palette.accent
        let kindColor: Color = switch item.nextKind {
        case .video: palette.accent
        case .qbank: palette.warning
        case .flashcards: palette.cardStateMature
        case .notes: palette.textSecondary
        }

        return HStack(alignment: .center, spacing: AmgiSpacing.sm) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(subjectColor)
                        .frame(width: 8, height: 8)
                    Text(item.isSubjectLevel ? "\(item.subjectName) · \(item.systemName)" : "\(item.subjectName) › \(item.systemName)")
                        .amgiFont(.micro)
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                }

                Text(item.chapterName)
                    .amgiFont(.bodyEmphasis)
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(2)

                HStack(spacing: AmgiSpacing.xs) {
                    Label(item.nextKind.title, systemImage: item.nextKind.symbol)
                        .amgiFont(.micro)
                        .foregroundStyle(kindColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(kindColor.opacity(0.14)))

                    if item.nextKind == .video, let raw = model.rawVideoMinutes(for: item.chapterID) {
                        Text("\(raw)m")
                            .amgiFont(.micro, .monospacedDigits)
                            .foregroundStyle(palette.textSecondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(palette.surfaceElevated))
                    }

                    ChapterStageCircles(
                        videoDone: item.videoDone,
                        qbankDone: item.qbankDone,
                        flashcardsDone: item.flashcardsDone,
                        showQBank: !item.usesIndependentQBank,
                        showFlashcards: item.hasCards
                    )
                }
            }

            Spacer(minLength: 0)

            Button {
                Task { await FocusModel.shared.startImmediateChapter(chapterID: item.chapterID, kind: item.nextKind) }
            } label: {
                Image(systemName: "play.fill")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(kindColor)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(kindColor.opacity(0.14)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Start timer for \(item.chapterName) \(item.nextKind.title)")

            Menu {
                Button("Schedule in Free Time", systemImage: "calendar.badge.plus") {
                    Task { await model.scheduleInNextFreeSlot(chapterID: item.chapterID, kind: item.nextKind) }
                }
                switch item.nextKind {
                case .video:
                    Button("Mark Watched", systemImage: "checkmark.circle") {
                        Task { await model.set(.video, chapterID: item.chapterID, done: true, result: nil) }
                    }
                case .qbank:
                    Button("Log QBank Score…", systemImage: "list.bullet.clipboard") {
                        sheet = .logQBank(item.chapterID)
                    }
                case .flashcards:
                    Button("Study Flashcards", systemImage: "rectangle.stack") {
                        Task {
                            if let deck = await model.chapterDeck(chapterID: item.chapterID) {
                                onStudyDeck(deck)
                            }
                        }
                    }
                    Button("Mark Flashcards Done", systemImage: "checkmark.circle") {
                        Task { await model.set(.flashcards, chapterID: item.chapterID, done: true, result: nil) }
                    }
                case .notes:
                    Button("Mark Done", systemImage: "checkmark.circle") {
                        Task { await model.set(.notes, chapterID: item.chapterID, done: true, result: nil) }
                    }
                }
                Divider()
                if item.isSubjectLevel {
                    Button("Remove \(item.subjectName) from Up Next", systemImage: "eye.slash", role: .destructive) {
                        Task { await model.setSubjectTracking(subjectID: item.subjectID, tracked: false) }
                    }
                } else {
                    Button("Hide System from Up Next", systemImage: "eye.slash", role: .destructive) {
                        Task { await model.setSystemVisibility(systemID: item.systemID, shown: false) }
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 20))
                    .foregroundStyle(palette.textSecondary)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Options for \(item.isSubjectLevel ? item.subjectName : item.systemName)")
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func upNextButtons(_ item: PlanNextItem) -> some View {
        Button {
            Task { await FocusModel.shared.startImmediateChapter(chapterID: item.chapterID, kind: .video) }
        } label: {
            Label("Start", systemImage: "play.fill")
                .amgiFont(.bodyEmphasis)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .tint(palette.accent)
        Button {
            Task { await model.set(.video, chapterID: item.chapterID, done: true, result: nil) }
        } label: {
            Label("Mark watched", systemImage: "checkmark")
                .amgiFont(.bodyEmphasis)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .tint(palette.accent)
        if model.state.syllabus.location(of: item.chapterID)?.subject.usesIndependentQBank != true {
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
                            .foregroundStyle(colorScheme == .dark ? palette.link : palette.background)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(
                                RoundedRectangle(cornerRadius: AmgiRadius.control, style: .continuous)
                                    .fill(colorScheme == .dark ? palette.accent.opacity(0.18) : palette.accent)
                            )
                    }
                    .buttonStyle(.plain)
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
                                        .amgiFont(.captionBold)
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
            let dueRevisions = model.dueRevisions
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
                            Text(model.weakness.isEmpty && model.weakChapters.isEmpty ? "Check" : "See all")
                                .amgiFont(.captionBold)
                                .frame(minHeight: 44)
                        }
                    }
                    if model.weakness.isEmpty && model.weakChapters.isEmpty {
                        Text("See which chapters your QBank scores and flashcards say need work.")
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
                                } else if let q = item.weakness.qbank, q.total > 0 {
                                    Text("QBank \(Int((q.fraction * 100).rounded()))%")
                                        .amgiFont(.micro, .monospacedDigits)
                                        .foregroundStyle(palette.textSecondary)
                                }
                            }
                            .frame(minHeight: 36)
                        }
                    }

                    if !dueRevisions.isEmpty {
                        Button {
                            sheet = .spacedRevisions
                        } label: {
                            HStack {
                                Text("Due for spaced revision")
                                    .amgiFont(.captionBold)
                                    .foregroundStyle(palette.textPrimary)
                                Spacer()
                                Text("\(dueRevisions.count) chapter\(dueRevisions.count == 1 ? "" : "s") ›")
                                    .amgiFont(.captionBold, .monospacedDigits)
                                    .foregroundStyle(palette.link)
                            }
                            .padding(.horizontal, AmgiSpacing.md)
                            .frame(minHeight: 40)
                            .background(
                                RoundedRectangle(cornerRadius: AmgiRadius.control, style: .continuous)
                                    .fill(palette.surfaceElevated)
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        sheet = .addQuestions
                    } label: {
                        Label("Add QBank questions not in notes", systemImage: "text.viewfinder")
                            .amgiFont(.bodyEmphasis)
                            .foregroundStyle(palette.textPrimary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(
                                RoundedRectangle(cornerRadius: AmgiRadius.control, style: .continuous)
                                    .fill(palette.surfaceElevated)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: Syllabus

    @ViewBuilder
    private var syllabusSection: some View {
        if !model.state.syllabus.subjects.isEmpty {
            let workload = model.videoWorkload
            VStack(alignment: .leading, spacing: AmgiSpacing.sm) {
                HStack {
                    PlanSectionHeader(
                        title: "Syllabus",
                        trailing: workload.remainingChapters > 0 ? "\(hoursLabel(workload.totalAdjustedMinutes)) left" : nil
                    )
                    Picker("View", selection: $syllabusAsMap) {
                        Image(systemName: "square.grid.2x2").tag(true).accessibilityLabel("Map")
                        Image(systemName: "list.bullet").tag(false).accessibilityLabel("List")
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 110)
                }
                if syllabusAsMap {
                    subjectMap
                } else {
                VStack(spacing: 0) {
                    ForEach(model.state.syllabus.subjects) { subject in
                        NavigationLink {
                            SubjectView(model: model, subjectID: subject.id, onStudyDeck: onStudyDeck)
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
    }

    /// All subjects as tiles that fill up as you go.
    private var subjectMap: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: AmgiSpacing.sm)], spacing: AmgiSpacing.sm) {
            ForEach(model.state.syllabus.subjects) { subject in
                let tally = PlanMath.tally(subject.chapters, progress: model.state.progress)
                let qb = PlanMath.qbankTally(for: subject, progress: model.state.progress)
                let frac = PlanMath.subjectFraction(subject, progress: model.state.progress)
                let subWorkload = model.videoWorkload(for: subject.chapters)
                let done = (tally.chapters > 0 || qb.modulesTotal > 0) && frac >= 1
                NavigationLink {
                    SubjectView(model: model, subjectID: subject.id, onStudyDeck: onStudyDeck)
                } label: {
                    ZStack(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: AmgiRadius.hero, style: .continuous).fill(palette.surface)
                        GeometryReader { geo in
                            VStack {
                                Spacer(minLength: 0)
                                Rectangle()
                                    .fill((done ? palette.positive : palette.accent).opacity(0.22))
                                    .frame(height: geo.size.height * frac)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: AmgiRadius.hero, style: .continuous))
                        VStack(spacing: 4) {
                            Text(subject.name)
                                .amgiFont(.captionBold)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                                .minimumScaleFactor(0.8)
                            Text(done ? "Done" : (subWorkload.totalAdjustedMinutes > 0 ? "\(frac.percentText) · \(hoursLabel(subWorkload.totalAdjustedMinutes))" : frac.percentText))
                                .amgiFont(.micro, .monospacedDigits)
                                .foregroundStyle(done ? palette.positive : palette.textSecondary)
                                .lineLimit(1)
                        }
                        .foregroundStyle(palette.textPrimary)
                        .padding(AmgiSpacing.sm)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(height: 84)
                    .overlay {
                        let strokeColor: Color = cardFraming == .hairline
                            ? (colorScheme == .dark ? palette.border : palette.separator)
                            : .clear
                        RoundedRectangle(cornerRadius: AmgiRadius.hero, style: .continuous)
                            .strokeBorder(strokeColor)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(subject.name), \(frac.percentText) done")
            }
        }
    }

    private func subjectRow(_ subject: PlanSubject) -> some View {
        let tally = PlanMath.tally(subject.chapters, progress: model.state.progress)
        let qb = PlanMath.qbankTally(for: subject, progress: model.state.progress)
        let frac = PlanMath.subjectFraction(subject, progress: model.state.progress)
        let subWorkload = model.videoWorkload(for: subject.chapters)
        let done = (tally.chapters > 0 || qb.modulesTotal > 0) && frac >= 1
        return VStack(alignment: .leading, spacing: AmgiSpacing.xs) {
            HStack {
                Text(subject.name)
                    .amgiFont(.bodyEmphasis)
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                Text("\(tally.videos)/\(tally.chapters) videos · \(qb.modulesDone)/\(qb.modulesTotal) QBanks" + (subWorkload.totalAdjustedMinutes > 0 ? " · \(hoursLabel(subWorkload.totalAdjustedMinutes))" : ""))
                    .amgiFont(.caption, .monospacedDigits)
                    .foregroundStyle(palette.textSecondary)
                Image(systemName: "chevron.right")
                    .amgiFont(.captionBold)
                    .foregroundStyle(palette.textTertiary)
            }
            PlanBar(value: frac, color: done ? palette.positive : palette.accent)
        }
        .padding(.horizontal, AmgiSpacing.lg)
        .padding(.vertical, AmgiSpacing.md)
        .frame(minHeight: 56)
        .contentShape(Rectangle())
    }

    private func hoursLabel(_ minutes: Int) -> String {
        let h = minutes / 60
        let m = minutes % 60
        if h == 0 { return "\(m)m" }
        if m == 0 { return "\(h)h" }
        return "\(h)h \(m)m"
    }
}

enum PlanSheet: Identifiable, Equatable {
    case setup
    case settings
    case addSubject
    case marrowHelp
    case editTask(PlanTask)
    case addQuestions
    case catchUp
    case logQBank(String)
    case upNextSystems
    case importVideoDurations
    case paceCalculator
    case planDay(PlanReminderTargetDay)
    case eveningWrapUp
    case chapterSearch
    case spacedRevisions

    var id: String {
        switch self {
        case .setup: "setup"
        case .settings: "settings"
        case .addSubject: "addSubject"
        case .marrowHelp: "marrowHelp"
        case .editTask(let task): "task-\(task.id)"
        case .addQuestions: "addQuestions"
        case .catchUp: "catchUp"
        case .logQBank(let id): "qbank-\(id)"
        case .upNextSystems: "upNextSystems"
        case .importVideoDurations: "importVideoDurations"
        case .paceCalculator: "paceCalculator"
        case .planDay(let target): "planDay-\(target.rawValue)"
        case .eveningWrapUp: "eveningWrapUp"
        case .chapterSearch: "chapterSearch"
        case .spacedRevisions: "spacedRevisions"
        }
    }
}
