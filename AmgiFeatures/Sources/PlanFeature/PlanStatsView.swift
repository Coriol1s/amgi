//
//  PlanStatsView.swift
//  PlanFeature
//
//  The Stats tab's Overview, Syllabus and QBank sections, built from the
//  plan (with card reviews mixed into the activity heatmap). The
//  Flashcards section is the existing stats dashboard.
//

package import AnkiKit
import AnkiClients
import AppCore
import AppShared
import Charts
import Dependencies
package import SwiftUI
import Theme
import UI

package enum PlanStatsSection: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case syllabus = "Syllabus"
    case qbank = "QBank"
    package var id: String { rawValue }
}

package struct PlanStatsView: View {
    let section: PlanStatsSection
    let refreshID: UUID
    let onStudyDeck: (DeckID) -> Void

    package init(section: PlanStatsSection, refreshID: UUID, onStudyDeck: @escaping (DeckID) -> Void) {
        self.section = section
        self.refreshID = refreshID
        self.onStudyDeck = onStudyDeck
    }

    @State private var model = PlanModel.shared
    @State private var loadedKey: UUID?
    @State private var reviewTotals: [Int] = []
    @State private var rounds: [RoundFraction] = []
    @State private var studyTotals: FocusStudyTotals = .zero
    @State private var showSettings = false
    @Environment(\.palette) private var palette
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Dependency(\.statsClient) private var statsClient

    package var body: some View {
        ScrollView {
            Group {
                switch section {
                case .overview:
                    overviewLayout
                case .syllabus:
                    LazyVGrid(columns: columns, alignment: .leading, spacing: AmgiSpacing.lg) {
                        syllabus
                    }
                case .qbank:
                    LazyVGrid(columns: columns, alignment: .leading, spacing: AmgiSpacing.lg) {
                        qbank
                    }
                }
            }
            .padding(AmgiSpacing.lg)
            .frame(maxWidth: 1100)
            .frame(maxWidth: .infinity)
        }
        .background(palette.background)
        .task(id: refreshID) { await load() }
        .sheet(isPresented: $showSettings, onDismiss: { Task { await load(force: true) } }) {
            NavigationStack {
                PlanSettingsView(model: model, isFirstRun: false)
            }
        }
    }

    private var columns: [GridItem] {
        sizeClass == .regular
            ? [GridItem(.flexible(), spacing: AmgiSpacing.lg, alignment: .top), GridItem(.flexible(), spacing: AmgiSpacing.lg, alignment: .top)]
            : [GridItem(.flexible())]
    }

    private func load(force: Bool = false) async {
        guard force || loadedKey != refreshID else { return }
        loadedKey = refreshID
        if !model.loaded || force {
            await model.load()
        }
        if let graphs = try? await statsClient.fetchGraphs("", 84) {
            reviewTotals = StreakCalculator.lastNDaysTotals(reviews: graphs.reviews.count, days: 84)
        }
        var list: [RoundFraction] = []
        let chapters = model.state.syllabus.allChapters
        for round in 1...max(1, model.state.settings.currentRound) {
            let progress = round == model.state.settings.currentRound
                ? model.state.progress
                : ((try? await PlanRepository.progress(round: round)) ?? PlanProgress())
            list.append(RoundFraction(round: round, fraction: PlanMath.tally(chapters, progress: progress).fraction))
        }
        rounds = list

        var candidateDays: [Date] = [Date()]
        for task in model.tasks.tasks {
            if let day = task.day { candidateDays.append(day) }
            if let completed = task.completedAt { candidateDays.append(completed) }
        }
        let allSessions = await FocusRepository.allSessions(includingDays: candidateDays)
        studyTotals = FocusStudyTotals.compute(
            sessions: allSessions,
            tasks: model.tasks,
            progress: model.state.progress,
            syllabus: model.state.syllabus,
            tags: model.subjectTags
        )
    }

    private struct RoundFraction: Identifiable {
        var round: Int
        var fraction: Double
        var id: Int { round }
    }

    // MARK: - Shared pieces

    private func card<Content: View>(_ title: String, subtitle: String? = nil, @ViewBuilder content: @escaping () -> Content) -> some View {
        AmgiCard {
            VStack(alignment: .leading, spacing: AmgiSpacing.md) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).amgiFont(.bodyEmphasis).foregroundStyle(palette.textPrimary)
                    if let subtitle {
                        Text(subtitle).amgiFont(.caption).foregroundStyle(palette.textSecondary)
                    }
                }
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var calendar: Calendar { .current }

    /// Plan items (videos, QBanks, notes) marked done on each of the last
    /// `days` days, oldest first.
    private func planTotals(days: Int) -> [Int] {
        let today = calendar.startOfDay(for: Date())
        var counts = [Int](repeating: 0, count: days)
        for p in model.state.progress.chapters.values {
            for date in [p.video, p.qbank, p.notes, p.flashcards].compactMap({ $0 }) {
                let offset = PlanMath.days(from: date, to: today)
                if offset >= 0, offset < days { counts[days - 1 - offset] += 1 }
            }
        }
        for qm in model.state.progress.qbankModules.values {
            if let date = qm.completedAt {
                let offset = PlanMath.days(from: date, to: today)
                if offset >= 0, offset < days { counts[days - 1 - offset] += 1 }
            }
        }
        return counts
    }

    // MARK: - Overview

    /// Two independent vertical columns on iPad so cards of different heights
    /// pack cleanly without empty row gaps.
    @ViewBuilder
    private var overviewLayout: some View {
        if sizeClass == .regular {
            HStack(alignment: .top, spacing: AmgiSpacing.lg) {
                VStack(spacing: AmgiSpacing.lg) {
                    examCard
                    timeStudiedCard
                    readinessCard
                }
                .frame(maxWidth: .infinity)
                VStack(spacing: AmgiSpacing.lg) {
                    activityCard
                    plannedCard
                }
                .frame(maxWidth: .infinity)
            }
        } else {
            VStack(spacing: AmgiSpacing.lg) {
                examCard
                timeStudiedCard
                activityCard
                readinessCard
                plannedCard
            }
        }
    }

    private var examCard: some View {
        let tally = model.tally
        return card("Exam", subtitle: model.state.settings.roundName) {
            HStack(alignment: .firstTextBaseline, spacing: AmgiSpacing.xl) {
                stat(model.daysLeft.map { "\($0)" } ?? "–", "days left")
                stat(tally.fraction.percentText, "syllabus")
                stat("\(model.streak)", "day streak")
            }
            paceText
        }
    }

    private var timeStudiedCard: some View {
        AmgiCard {
            VStack(alignment: .leading, spacing: AmgiSpacing.md) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Time studied")
                            .amgiFont(.bodyEmphasis)
                            .foregroundStyle(palette.textPrimary)
                        Text("Timer time from completed tasks")
                            .amgiFont(.caption)
                            .foregroundStyle(palette.textSecondary)
                    }
                    Spacer()
                    Button {
                        showSettings = true
                    } label: {
                        Label("Goal", systemImage: "slider.horizontal.3")
                            .amgiFont(.captionBold)
                            .foregroundStyle(palette.accent)
                            .padding(.horizontal, AmgiSpacing.sm)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(palette.accent.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                }

                HStack(alignment: .firstTextBaseline, spacing: AmgiSpacing.xl) {
                    stat(FocusFormat.duration(studyTotals.totalSeconds), "total")
                    stat(FocusFormat.duration(studyTotals.weekSeconds), "this week")
                    stat(FocusFormat.duration(studyTotals.todaySeconds), "today")
                }

                if model.state.settings.dailyStudyMinutes > 0 {
                    let goalSeconds = TimeInterval(model.state.settings.dailyStudyMinutes * 60)
                    VStack(alignment: .leading, spacing: AmgiSpacing.xs) {
                        HStack {
                            Text("Today's goal")
                                .amgiFont(.captionBold)
                                .foregroundStyle(palette.textSecondary)
                            Spacer()
                            Text("\(FocusFormat.duration(studyTotals.todaySeconds)) / \(FocusFormat.duration(goalSeconds))")
                                .amgiFont(.captionBold, .monospacedDigits)
                                .foregroundStyle(palette.textPrimary)
                        }
                        PlanBar(value: min(1, studyTotals.todaySeconds / max(1, goalSeconds)), color: palette.positive)
                    }
                }

                if !studyTotals.bySubject.isEmpty {
                    let maxSeconds = max(1, studyTotals.bySubject.map(\.seconds).max() ?? 1)
                    Divider()
                    VStack(alignment: .leading, spacing: AmgiSpacing.sm) {
                        Text("By subject")
                            .amgiFont(.captionBold)
                            .foregroundStyle(palette.textSecondary)
                        ForEach(studyTotals.bySubject) { item in
                            let barColor = item.colorHex.flatMap(FocusStyle.hex) ?? palette.accent
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(item.name)
                                        .amgiFont(.captionBold)
                                        .foregroundStyle(palette.textPrimary)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(FocusFormat.duration(item.seconds))
                                        .amgiFont(.caption, .monospacedDigits)
                                        .foregroundStyle(palette.textSecondary)
                                }
                                PlanBar(value: item.seconds / maxSeconds, color: barColor)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var activityCard: some View {
        card("Study activity", subtitle: "Last 12 weeks: videos, QBanks and card reviews together") {
            heatmap
        }
    }

    private var readinessCard: some View {
        card("Readiness by subject", subtitle: "Videos, QBank score and card retention, weakest first") {
            readiness
        }
    }

    private var plannedCard: some View {
        card("Planned vs done", subtitle: "Planner tasks per week") {
            plannedChart
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).amgiFont(size: 28, weight: .bold, relativeTo: .title).monospacedDigit()
            Text(label).amgiFont(.micro).foregroundStyle(palette.textSecondary)
        }
    }

    @ViewBuilder
    private var paceText: some View {
        let pace = model.pace
        if let needed = pace.neededPerDay, pace.remainingChapters > 0, pace.recentPerDay > 0 {
            let daysAtPace = Double(pace.remainingChapters) / pace.recentPerDay
            let finish = calendar.date(byAdding: .day, value: Int(daysAtPace.rounded(.up)), to: Date()) ?? Date()
            Text("At your current pace you'd finish on \(finish.formatted(date: .abbreviated, time: .omitted)). Target: \(model.state.settings.effectiveTargetDate?.formatted(date: .abbreviated, time: .omitted) ?? "–") (\(needed.formatted(.number.precision(.fractionLength(1)))) chapters a day needed).")
                .amgiFont(.caption)
                .foregroundStyle(pace.status.color(palette))
        } else if pace.remainingChapters > 0 {
            Text("Mark a few chapters done to see when you'd finish at your pace.")
                .amgiFont(.caption)
                .foregroundStyle(palette.textSecondary)
        }
    }

    private var heatmap: some View {
        let plan = planTotals(days: 84)
        let reviews = reviewTotals.count == 84 ? reviewTotals : [Int](repeating: 0, count: 84)
        // Weight a video or QBank like 20 card reviews so both show.
        let combined = zip(plan, reviews).map { Double($0) * 20 + Double($1) }
        let maxValue = max(1, combined.max() ?? 1)
        return HStack(alignment: .top, spacing: 3) {
            ForEach(0..<12, id: \.self) { week in
                VStack(spacing: 3) {
                    ForEach(0..<7, id: \.self) { day in
                        let i = week * 7 + day
                        let v = combined[i]
                        Capsule()
                            .fill(v == 0 ? palette.border : palette.positive.opacity(0.25 + 0.75 * v / maxValue))
                            .aspectRatio(1, contentMode: .fit)
                    }
                }
            }
        }
        .frame(maxWidth: 420)
        .accessibilityElement()
        .accessibilityLabel("Active on \(combined.filter { $0 > 0 }.count) of the last 84 days")
    }

    private struct ReadinessRow: Identifiable {
        var id: String
        var name: String
        var videos: Double
        var qbank: Double?
        var retention: Double?
        var readiness: Double
    }

    private var readinessRows: [ReadinessRow] {
        model.state.syllabus.subjects.map { subject in
            let tally = PlanMath.tally(subject.chapters, progress: model.state.progress)
            let results = subject.chapters.compactMap { model.state.progress[$0.id].qbankResult }
            let correct = results.reduce(0) { $0 + $1.correct }, total = results.reduce(0) { $0 + $1.total }
            let qbank = total > 0 ? Double(correct) / Double(total) : nil
            let combined = ChapterWeakness.combine(subject.chapters.compactMap { model.weakness[$0.id] })
            let retention = combined?.failRate.map { 1 - $0 }
            let videos = tally.chapters > 0 ? Double(tally.videos) / Double(tally.chapters) : 0
            let parts = [videos] + [qbank, retention].compactMap { $0 }
            return ReadinessRow(id: subject.id, name: subject.name, videos: videos, qbank: qbank, retention: retention,
                                readiness: parts.reduce(0, +) / Double(parts.count))
        }
        .sorted { $0.readiness < $1.readiness }
    }

    private var readiness: some View {
        VStack(spacing: AmgiSpacing.md) {
            if model.state.syllabus.subjects.isEmpty {
                Text("No subjects yet.").amgiFont(.caption).foregroundStyle(palette.textSecondary)
            }
            ForEach(readinessRows) { row in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(row.name).amgiFont(.body)
                        Spacer()
                        Text(row.readiness.percentText).amgiFont(.captionBold, .monospacedDigits)
                    }
                    PlanBar(value: row.readiness, color: row.readiness < 0.4 ? palette.danger : row.readiness < 0.7 ? palette.warning : palette.positive)
                    Text([
                        "Videos \(row.videos.percentText)",
                        row.qbank.map { "QBank \($0.percentText)" },
                        row.retention.map { "Cards \($0.percentText)" },
                    ].compactMap { $0 }.joined(separator: " · "))
                    .amgiFont(.micro)
                    .foregroundStyle(palette.textSecondary)
                }
            }
            if model.weakness.isEmpty {
                Text("Card retention appears after you check Weak areas in the Plan tab.")
                    .amgiFont(.micro)
                    .foregroundStyle(palette.textTertiary)
            }
        }
    }

    private struct WeekCount: Identifiable {
        var id: Date { week }
        var week: Date
        var planned: Int
        var done: Int
    }

    private var weekCounts: [WeekCount] {
        let thisWeek = PlanSchedule.week(containing: Date())
        return (0..<6).reversed().compactMap { back -> WeekCount? in
            guard let start = calendar.date(byAdding: .day, value: -7 * back, to: thisWeek[0]) else { return nil }
            let days = (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
            let c = PlanSchedule.plannedVersusDone(days, list: model.tasks, progress: model.state.progress)
            return WeekCount(week: start, planned: c.planned, done: c.done)
        }
    }

    private var plannedChart: some View {
        Chart {
            ForEach(weekCounts) { w in
                BarMark(x: .value("Week", w.week, unit: .weekOfYear), y: .value("Tasks", w.planned))
                    .foregroundStyle(palette.border)
                BarMark(x: .value("Week", w.week, unit: .weekOfYear), y: .value("Tasks", w.done))
                    .foregroundStyle(palette.positive)
            }
        }
        .chartXAxis { AxisMarks(values: .stride(by: .weekOfYear)) { _ in AxisValueLabel(format: .dateTime.day().month(.abbreviated)) } }
        .frame(height: 160)
        .accessibilityLabel("Planned and done tasks for the last six weeks")
    }

    // MARK: - Syllabus

    @ViewBuilder
    private var syllabus: some View {
        card("Chapters finished over time", subtitle: "Against the steady pace that meets your target") {
            progressChart
        }
        card("By subject") {
            VStack(spacing: AmgiSpacing.md) {
                ForEach(model.state.syllabus.subjects) { subject in
                    let t = PlanMath.tally(subject.chapters, progress: model.state.progress)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(subject.name).amgiFont(.body)
                            Spacer()
                            Text("\(t.complete)/\(t.chapters)").amgiFont(.caption, .monospacedDigits).foregroundStyle(palette.textSecondary)
                        }
                        PlanBar(value: t.fraction, color: palette.accent)
                    }
                }
            }
        }
        card("Revision rounds") {
            VStack(spacing: AmgiSpacing.sm) {
                ForEach(rounds) { r in
                    HStack {
                        Text(PlanSettings.roundName(r.round)).amgiFont(.body)
                        Spacer()
                        Text(r.fraction.percentText).amgiFont(.captionBold, .monospacedDigits)
                    }
                    PlanBar(value: r.fraction, color: r.round == model.state.settings.currentRound ? palette.accent : palette.positive)
                }
            }
        }
    }

    private struct DayPoint: Identifiable {
        var id: Date { day }
        var day: Date
        var value: Double
        var series: String
    }

    private var progressPoints: [DayPoint] {
        let dates = model.state.progress.chapters.values.compactMap(\.completedAt).map { calendar.startOfDay(for: $0) }.sorted()
        guard let first = dates.first else { return [] }
        var points: [DayPoint] = []
        var count = 0
        var day = first
        let today = calendar.startOfDay(for: Date())
        var index = 0
        while day <= today {
            while index < dates.count, dates[index] <= day { count += 1; index += 1 }
            points.append(DayPoint(day: day, value: Double(count), series: "Done"))
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        let total = Double(model.tally.chapters)
        if let target = model.state.settings.effectiveTargetDate, target > first {
            points.append(DayPoint(day: first, value: 0, series: "Needed"))
            points.append(DayPoint(day: calendar.startOfDay(for: target), value: total, series: "Needed"))
        }
        return points
    }

    @ViewBuilder
    private var progressChart: some View {
        let points = progressPoints
        if points.isEmpty {
            Text("Finish a chapter (video and QBank) to start this chart.")
                .amgiFont(.caption)
                .foregroundStyle(palette.textSecondary)
        } else {
            Chart(points) { p in
                LineMark(x: .value("Day", p.day), y: .value("Chapters", p.value))
                    .foregroundStyle(by: .value("Series", p.series))
                    .lineStyle(StrokeStyle(lineWidth: p.series == "Needed" ? 1.5 : 2.5, dash: p.series == "Needed" ? [5, 4] : []))
            }
            .chartForegroundStyleScale(["Done": palette.accent, "Needed": palette.textTertiary])
            .frame(height: 200)
        }
    }

    // MARK: - QBank

    private struct ScorePoint: Identifiable {
        var id: Date { week }
        var week: Date
        var score: Double
        var questions: Int
    }

    private var weeklyScores: [ScorePoint] {
        var byWeek: [Date: (Int, Int)] = [:]
        for p in model.state.progress.chapters.values {
            guard let date = p.qbank, let r = p.qbankResult, r.total > 0 else { continue }
            let week = PlanSchedule.week(containing: date).first ?? date
            let current = byWeek[week] ?? (0, 0)
            byWeek[week] = (current.0 + r.correct, current.1 + r.total)
        }
        return byWeek.keys.sorted().map { week in
            let (c, t) = byWeek[week] ?? (0, 1)
            return ScorePoint(week: week, score: Double(c) / Double(max(1, t)), questions: t)
        }
    }

    private struct ChapterScore: Identifiable {
        var id: String
        var chapter: PlanChapter
        var system: String
        var result: QBankResult
        var cardFail: Double?
    }

    private var chapterScores: [ChapterScore] {
        model.state.syllabus.subjects.flatMap { subject in
            subject.systems.flatMap { system in
                system.chapters.compactMap { chapter -> ChapterScore? in
                    guard let r = model.state.progress[chapter.id].qbankResult, r.total > 0 else { return nil }
                    return ChapterScore(id: chapter.id, chapter: chapter, system: system.name, result: r, cardFail: model.weakness[chapter.id]?.failRate)
                }
            }
        }
    }

    @ViewBuilder
    private var qbank: some View {
        let scores = weeklyScores
        card("Score over time", subtitle: "Average QBank score per week") {
            if scores.isEmpty {
                Text("Log QBank scores (Log QBank on the Plan tab) to see trends.")
                    .amgiFont(.caption)
                    .foregroundStyle(palette.textSecondary)
            } else {
                Chart(scores) { s in
                    LineMark(x: .value("Week", s.week, unit: .weekOfYear), y: .value("Score", s.score * 100))
                        .foregroundStyle(palette.accent)
                    PointMark(x: .value("Week", s.week, unit: .weekOfYear), y: .value("Score", s.score * 100))
                        .foregroundStyle(palette.accent)
                }
                .chartYScale(domain: 0...100)
                .frame(height: 180)
                Chart(scores) { s in
                    BarMark(x: .value("Week", s.week, unit: .weekOfYear), y: .value("Questions", s.questions))
                        .foregroundStyle(palette.warning)
                }
                .frame(height: 110)
                Text("Questions logged per week").amgiFont(.micro).foregroundStyle(palette.textSecondary)
            }
        }
        let weakest = chapterScores.filter { $0.result.fraction < 0.6 }.sorted { $0.result.fraction < $1.result.fraction }
        card("Chapters under 60%", subtitle: weakest.isEmpty ? "None so far" : nil) {
            VStack(spacing: AmgiSpacing.sm) {
                ForEach(weakest.prefix(10)) { s in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(s.chapter.name).amgiFont(.body)
                            Text(s.system).amgiFont(.micro).foregroundStyle(palette.textTertiary)
                        }
                        Spacer()
                        Text("\(s.result.correct)/\(s.result.total)")
                            .amgiFont(.captionBold, .monospacedDigits)
                            .foregroundStyle(palette.danger)
                        if let tag = s.chapter.tag {
                            Button {
                                Task {
                                    if let id = await model.buildWeakDeck(tag: tag, title: s.chapter.name) { onStudyDeck(id) }
                                }
                            } label: {
                                Image(systemName: "play.fill").frame(width: 44, height: 44)
                            }
                            .buttonStyle(.bordered)
                            .accessibilityLabel("Study weak cards in \(s.chapter.name)")
                        }
                    }
                }
            }
        }
        // QBank score and card results that disagree.
        let mismatches = chapterScores.filter { s in
            guard let fail = s.cardFail else { return false }
            return (s.result.fraction < 0.6 && fail < 0.15) || (s.result.fraction >= 0.8 && fail > 0.3)
        }
        card("QBank vs cards", subtitle: "Chapters where the two disagree") {
            if mismatches.isEmpty {
                Text(model.weakness.isEmpty ? "Check Weak areas in the Plan tab first." : "Nothing stands out.")
                    .amgiFont(.caption)
                    .foregroundStyle(palette.textSecondary)
            }
            ForEach(mismatches) { s in
                let failText = s.cardFail.map { "\(Int(((1 - $0) * 100).rounded()))%" } ?? "–"
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.chapter.name).amgiFont(.body)
                    Text("QBank \(s.result.fraction.percentText) · cards \(failText) right")
                        .amgiFont(.micro, .monospacedDigits)
                        .foregroundStyle(palette.textSecondary)
                    Text(s.result.fraction < 0.6
                         ? "You remember the facts but miss how questions use them — try more questions here."
                         : "Questions go well but the cards slip — keep up the reviews.")
                        .amgiFont(.micro)
                        .foregroundStyle(palette.warning)
                }
            }
        }
    }
}
