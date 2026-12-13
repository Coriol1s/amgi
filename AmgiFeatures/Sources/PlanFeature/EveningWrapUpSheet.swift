//
//  EveningWrapUpSheet.swift
//  PlanFeature
//
//  Motivational Evening Wrap-Up: Day in Review, detailed completed chapters list
//  with V/Q/F circles, Exam Timeline Payoff, Clear the Slate, and Plan Tomorrow.
//  Deliberately excludes streak counts, fire badges, mood check-in, and lock state.
//

import AppCore
import AppShared
import Foundation
import SwiftUI
import Theme
import UI

struct EveningWrapUpSheet: View {
    let model: PlanModel
    let onPlanTomorrow: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @State private var studyTotals: FocusStudyTotals = .zero

    /// The day being recapped: yesterday when it's past midnight but before today's study start.
    private var recapDay: Date { model.wrapUpDay }
    private var isYesterday: Bool { model.isWrapUpOfYesterday }
    private var dayWord: String { isYesterday ? "yesterday" : "today" }

    private var todayChapters: [DailyChapterSummary] {
        PlanMath.chaptersWorkedOn(
            day: recapDay,
            in: model.state,
            chapterHasCards: { ch in model.hasCards(ch) ?? (!ch.allTags.isEmpty) },
            window: model.wrapUpWindow
        )
    }

    private var payoff: EveningPayoff {
        PlanMath.eveningPacePayoff(
            state: model.state,
            studiedTodaySeconds: isYesterday ? studyTotals.todaySeconds : model.todayStudySeconds,
            now: recapDay,
            window: model.wrapUpWindow
        )
    }

    private var unfinishedTodayTasks: [PlanTask] {
        PlanSchedule.tasks(on: recapDay, in: model.tasks, progress: model.state.progress)
            .filter { !$0.isDone(in: model.state.progress) }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: AmgiSpacing.lg) {
                dayInReviewCard
                chaptersDetailCard
                examPayoffCard
                clearSlateCard
                planTomorrowCTA
            }
            .padding(AmgiSpacing.lg)
        }
        .background(palette.background)
        .navigationTitle("Evening Wrap-Up")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close") { dismiss() }
            }
        }
        .task {
            studyTotals = await model.todayStudyTotals(on: recapDay, window: model.wrapUpWindow)
            let touchedIDs = todayChapters.map(\.chapterID)
            let chapters = touchedIDs.compactMap { model.state.syllabus.location(of: $0)?.chapter }
            if !chapters.isEmpty {
                await model.loadCardCounts(chapters: chapters)
            }
        }
    }

    // MARK: - Day in Review

    private var dayInReviewCard: some View {
        let todayCounts = PlanMath.today(model.state.progress, now: recapDay, window: model.wrapUpWindow)
        let cardsDone = model.cards.reviewedToday
        let completedChaptersCount = todayChapters.filter(\.isChapterComplete).count

        return AmgiCard {
            VStack(alignment: .leading, spacing: AmgiSpacing.md) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: AmgiSpacing.xxs) {
                        Text("DAY IN REVIEW")
                            .amgiFont(.micro)
                            .foregroundStyle(palette.textSecondary)
                        Text(FocusFormat.duration(isYesterday ? studyTotals.todaySeconds : max(studyTotals.todaySeconds, model.todayStudySeconds)))
                            .amgiFont(size: 38, weight: .bold, tracking: -1, relativeTo: .largeTitle)
                            .monospacedDigit()
                            .foregroundStyle(palette.textPrimary)
                    }
                    Spacer()
                    Text((isYesterday ? "Yesterday · " : "") + recapDay.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))
                        .amgiFont(.caption)
                        .foregroundStyle(palette.textSecondary)
                }

                subjectProportionBar

                Text("\(todayCounts.videos) video\(todayCounts.videos == 1 ? "" : "s") · \(todayCounts.qbanks) QBank\(todayCounts.qbanks == 1 ? "" : "s") · \(isYesterday ? "" : "\(cardsDone) cards · ")\(completedChaptersCount) complete")
                    .amgiFont(.caption)
                    .foregroundStyle(palette.textSecondary)
            }
        }
    }

    @ViewBuilder
    private var subjectProportionBar: some View {
        let subjects = studyTotals.bySubject
        let total = max(1.0, subjects.reduce(0.0) { $0 + $1.seconds })
        if !subjects.isEmpty {
            VStack(alignment: .leading, spacing: AmgiSpacing.xs) {
                GeometryReader { geo in
                    HStack(spacing: 2) {
                        ForEach(subjects) { item in
                            let color = model.color(hex: item.colorHex) ?? palette.accent
                            Capsule()
                                .fill(color)
                                .frame(width: max(8, (geo.size.width - CGFloat(max(0, subjects.count - 1)) * 2) * CGFloat(item.seconds / total)))
                        }
                    }
                }
                .frame(height: 8)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: AmgiSpacing.md) {
                        ForEach(subjects.prefix(4)) { item in
                            let color = model.color(hex: item.colorHex) ?? palette.accent
                            HStack(spacing: 5) {
                                Circle().fill(color).frame(width: 7, height: 7)
                                Text("\(item.name) \(FocusFormat.duration(item.seconds))")
                                    .amgiFont(.micro, .monospacedDigits)
                                    .foregroundStyle(palette.textSecondary)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Detailed Chapters Worked On Today (with V / Q / F circles)

    private var chaptersDetailCard: some View {
        let items = todayChapters
        let qbankItems = PlanMath.qbankModulesWorkedOn(day: recapDay, in: model.state, window: model.wrapUpWindow)
        let completedCount = items.filter(\.isChapterComplete).count + qbankItems.count
        let totalTouched = items.count + qbankItems.count

        return AmgiCard {
            VStack(alignment: .leading, spacing: AmgiSpacing.md) {
                HStack {
                    Text("Chapters & QBanks \(dayWord)")
                        .amgiFont(.bodyEmphasis)
                        .foregroundStyle(palette.textPrimary)
                    Spacer()
                    if totalTouched > 0 {
                        Text("\(completedCount) completed · \(totalTouched) touched")
                            .amgiFont(.captionBold, .monospacedDigits)
                            .foregroundStyle(completedCount > 0 ? palette.positive : palette.textSecondary)
                    }
                }

                if items.isEmpty && qbankItems.isEmpty {
                    Text(isYesterday ? "Nothing was completed yesterday." : "Chapters and QBank modules you complete today will appear here.")
                        .amgiFont(.caption)
                        .foregroundStyle(palette.textSecondary)
                } else {
                    VStack(spacing: AmgiSpacing.xs) {
                        ForEach(items) { item in
                            chapterDetailRow(item)
                        }
                        ForEach(qbankItems) { q in
                            qbankDetailRow(q)
                        }
                    }
                }
            }
        }
    }

    private func qbankDetailRow(_ item: DailyQBankSummary) -> some View {
        let subjectColor = model.color(for: model.subjectTags.tag(forSubjectName: item.subjectName)) ?? palette.warning
        return HStack(alignment: .center, spacing: AmgiSpacing.sm) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(subjectColor)
                        .frame(width: 7, height: 7)
                    Text("\(item.subjectName) · \(item.systemName)")
                        .amgiFont(.micro)
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                }

                Text(item.title)
                    .amgiFont(.bodyEmphasis)
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(2)

                if let q = item.result, q.total > 0 {
                    Text("QBank \(q.correct)/\(q.total) (\(q.fraction.percentText))")
                        .amgiFont(.micro, .monospacedDigits)
                        .foregroundStyle(q.fraction >= 0.6 ? palette.positive : palette.warning)
                } else if item.questionCount > 0 {
                    Text("QBank \(item.questionCount) MCQs")
                        .amgiFont(.micro, .monospacedDigits)
                        .foregroundStyle(palette.positive)
                }
            }

            Spacer(minLength: AmgiSpacing.xs)

            Text("Q")
                .amgiFont(.micro)
                .foregroundStyle(palette.positive)
                .frame(width: 26, height: 26)
                .background(Circle().fill(palette.positive.opacity(0.18)))
                .overlay(Circle().strokeBorder(palette.positive.opacity(0.55), lineWidth: 1))
                .accessibilityLabel("QBank: done")
        }
        .padding(AmgiSpacing.sm)
        .background(
            RoundedRectangle(cornerRadius: AmgiRadius.inset, style: .continuous)
                .fill(palette.surfaceElevated)
        )
    }

    private func chapterDetailRow(_ item: DailyChapterSummary) -> some View {
        let subjectColor = model.color(for: model.subjectTags.tag(forSubjectName: item.subjectName)) ?? palette.accent
        return HStack(alignment: .center, spacing: AmgiSpacing.sm) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(subjectColor)
                        .frame(width: 7, height: 7)
                    Text("\(item.subjectName) · \(item.systemName)")
                        .amgiFont(.micro)
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                }

                Text(item.chapterName)
                    .amgiFont(.bodyEmphasis)
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(2)

                if !item.usesIndependentQBank, let q = item.qbankResult, q.total > 0 {
                    Text("QBank \(q.correct)/\(q.total) (\(q.fraction.percentText))")
                        .amgiFont(.micro, .monospacedDigits)
                        .foregroundStyle(q.fraction >= 0.6 ? palette.positive : palette.warning)
                }
            }

            Spacer(minLength: AmgiSpacing.xs)

            ChapterStageCircles(
                videoDone: item.videoDone,
                qbankDone: item.qbankDone,
                flashcardsDone: item.flashcardsDone,
                showQBank: !item.usesIndependentQBank,
                showFlashcards: item.hasCards,
                size: 26
            )
        }
        .padding(AmgiSpacing.sm)
        .background(
            RoundedRectangle(cornerRadius: AmgiRadius.inset, style: .continuous)
                .fill(palette.surfaceElevated)
        )
    }

    // MARK: - Exam Timeline Payoff

    private var examPayoffCard: some View {
        let p = payoff
        return AmgiCard {
            VStack(alignment: .leading, spacing: AmgiSpacing.xs) {
                Text("Exam timeline payoff")
                    .amgiFont(.bodyEmphasis)
                    .foregroundStyle(palette.positive)

                if p.minutesSaved > 0 {
                    Text("\(isYesterday ? "Today's" : "Tomorrow's") required pace dropped from \(durationLabel(p.beforeDailyMinutes)) to \(durationLabel(p.afterDailyMinutes)) (−\(durationLabel(p.minutesSaved))/day).")
                        .amgiFont(.caption)
                        .foregroundStyle(palette.textPrimary)
                } else {
                    Text("\(isYesterday ? "Today's" : "Tomorrow's") target pace sits at \(durationLabel(p.afterDailyMinutes))/day across your remaining syllabus.")
                        .amgiFont(.caption)
                        .foregroundStyle(palette.textSecondary)
                }
            }
        }
    }

    // MARK: - Clear the Slate

    private var clearSlateCard: some View {
        let undone = unfinishedTodayTasks
        return AmgiCard {
            VStack(alignment: .leading, spacing: AmgiSpacing.sm) {
                HStack {
                    Text("Clear the slate")
                        .amgiFont(.bodyEmphasis)
                        .foregroundStyle(palette.textPrimary)
                    Spacer()
                    Text("\(undone.count) left")
                        .amgiFont(.captionBold, .monospacedDigits)
                        .foregroundStyle(undone.isEmpty ? palette.positive : palette.textSecondary)
                }

                if undone.isEmpty {
                    Label(isYesterday ? "All clear from yesterday" : "All clear for tonight", systemImage: "checkmark.circle.fill")
                        .amgiFont(.caption)
                        .foregroundStyle(palette.positive)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(undone.prefix(4)) { task in
                            Text("· \(task.title)")
                                .amgiFont(.caption)
                                .foregroundStyle(palette.textSecondary)
                                .lineLimit(1)
                        }
                        if undone.count > 4 {
                            Text("+\(undone.count - 4) more")
                                .amgiFont(.micro)
                                .foregroundStyle(palette.textTertiary)
                        }
                    }

                    Button {
                        let list = undone
                        let toToday = isYesterday
                        Task {
                            if toToday {
                                await model.moveTasksToTodayFreeTime(list)
                            } else {
                                await model.moveTasksToTomorrowFreeTime(list)
                            }
                        }
                    } label: {
                        Text(isYesterday ? "Move all to today's study time" : "Move all to tomorrow's free time")
                            .amgiFont(.captionBold)
                            .foregroundStyle(palette.link)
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

    private var planTomorrowCTA: some View {
        Button {
            dismiss()
            onPlanTomorrow()
        } label: {
            Text(isYesterday ? "Plan Today ›" : "Plan Tomorrow ›")
                .amgiFont(.bodyEmphasis)
                .foregroundStyle(palette.background)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(Capsule().fill(palette.accent))
        }
        .buttonStyle(.plain)
    }

    private func durationLabel(_ minutes: Int) -> String {
        let h = minutes / 60
        let m = minutes % 60
        if h == 0 { return "\(m)m" }
        if m == 0 { return "\(h)h" }
        return "\(h)h \(m)m"
    }
}
