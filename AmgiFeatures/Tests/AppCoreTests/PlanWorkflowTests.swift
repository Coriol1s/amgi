//
//  PlanWorkflowTests.swift
//  AppCoreTests
//
//  Unit tests for remaining video workload, pace calculator projections,
//  spaced chapter revisions, Evening Wrap-Up chapters & pace payoff,
//  rest-of-day rebalancing, and backwards-compatible Codable decoding.
//

import Foundation
import Testing
@testable import AppCore

@Suite("Plan workflow calculations")
struct PlanWorkflowTests {
    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 10, minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private func sampleSyllabus() -> PlanSyllabus {
        let ch1 = PlanChapter(id: "c1", name: "01 Diarrhea", tag: "Marrow::Med::GI::01")
        let ch2 = PlanChapter(id: "c2", name: "02 Celiac", tag: "Marrow::Med::GI::02")
        let ch3 = PlanChapter(id: "c3", name: "03 IBD", tag: nil)
        let sys = PlanSystem(id: "s1", name: "Gastroenterology", chapters: [ch1, ch2, ch3])
        let med = PlanSubject(id: "med", name: "Medicine", source: .tags, systems: [sys])
        return PlanSyllabus(subjects: [med])
    }

    @Test func remainingVideoWorkload_usesImportedAndAverageEstimates() {
        let now = date(2026, 12, 8)
        var progress = PlanProgress()
        progress["c1"].set(.video, done: true, at: now) // Done -> excluded

        let settings = PlanSettings(videoPlaybackSpeed: 1.5, videoNotesBufferPercent: 25, videoRoundMinutes: 5)
        let durations = ["c1": 60, "c2": 48] // average = 54 raw min
        let state = PlanState(settings: settings, syllabus: sampleSyllabus(), progress: progress, videoDurations: durations)

        let workload = PlanMath.remainingVideoWorkload(in: state)
        #expect(workload.knownCount == 1)
        #expect(workload.estimatedCount == 1)
        #expect(workload.rawKnownMinutes == 48)
        #expect(workload.rawEstimatedMinutes == 54)
        #expect(workload.knownAdjustedMinutes == settings.suggestedVideoMinutes(forRawMinutes: 48))
        #expect(workload.estimatedAdjustedMinutes == settings.suggestedVideoMinutes(forRawMinutes: 54))
    }

    @Test func timeframeProjection_andInverseFinishDate_accountForStudyDaysAndDoneToday() {
        let now = date(2026, 12, 8, hour: 9)
        let target = date(2026, 12, 22, hour: 9) // 14 calendar days
        let settings = PlanSettings(videoPlaybackSpeed: 1.0, videoNotesBufferPercent: 0, videoRoundMinutes: 5)
        let state = PlanState(
            settings: settings,
            syllabus: sampleSyllabus(),
            progress: PlanProgress(),
            videoDurations: ["c1": 60, "c2": 60, "c3": 60]
        )

        let proj = PlanMath.timeframeProjection(
            state: state,
            targetDate: target,
            studyDaysPerWeek: 5,
            includeQBank: true,
            includeFlashcards: true,
            qbankMinutesPerChapter: 20,
            flashcardsMinutesPerDay: 30,
            studiedTodaySeconds: 45 * 60,
            now: now,
            calendar: calendar
        )

        #expect(proj.studyDaysLeft == 10)
        #expect(proj.remainingVideoMinutes == 180)
        #expect(proj.remainingQBankMinutes == 60) // 3 * 20
        #expect(proj.syllabusPerStudyDayMinutes == 24) // 240 / 10
        #expect(proj.requiredDailyMinutes == 54) // 24 + 30 cards
        #expect(proj.doneTodayMinutes == 45)
        #expect(proj.leftTodayMinutes == 9)

        let projected = PlanMath.projectedFinishDate(
            state: state,
            dailyMinutes: 54,
            studyDaysPerWeek: 5,
            includeQBank: true,
            includeFlashcards: true,
            qbankMinutesPerChapter: 20,
            flashcardsMinutesPerDay: 30,
            now: now,
            calendar: calendar
        )
        #expect(projected == target)
    }

    @Test func dueSpacedRevisions_progressThroughIntervalsAndClearAfterLastStage() {
        let completed = date(2026, 12, 1, hour: 18)
        var progress = PlanProgress()
        progress["c1"].set(.video, done: true, at: completed)
        progress["c1"].set(.qbank, done: true, at: completed)

        let settings = PlanSettings(spacedRevisionIntervals: [7, 21])
        let syllabus = sampleSyllabus()

        // Day 6 -> not due yet
        let day6 = date(2026, 12, 7)
        #expect(PlanMath.dueSpacedRevisions(in: PlanState(settings: settings, syllabus: syllabus, progress: progress), on: day6, calendar: calendar).isEmpty)

        // Day 7 -> 1st revisit due (7d)
        let day7 = date(2026, 12, 8)
        let due1 = PlanMath.dueSpacedRevisions(in: PlanState(settings: settings, syllabus: syllabus, progress: progress), on: day7, calendar: calendar)
        #expect(due1.count == 1)
        #expect(due1[0].intervalDays == 7)
        #expect(due1[0].daysOverdue == 0)

        // Mark revised on day 7 -> waits 21 days until Dec 29
        progress["c1"].markRevised(at: day7)
        #expect(PlanMath.dueSpacedRevisions(in: PlanState(settings: settings, syllabus: syllabus, progress: progress), on: date(2026, 12, 28), calendar: calendar).isEmpty)
        let due2 = PlanMath.dueSpacedRevisions(in: PlanState(settings: settings, syllabus: syllabus, progress: progress), on: date(2026, 12, 29), calendar: calendar)
        #expect(due2.count == 1)
        #expect(due2[0].intervalDays == 21)

        // Mark final revision -> queue clears
        progress["c1"].markRevised(at: date(2026, 12, 29))
        #expect(PlanMath.dueSpacedRevisions(in: PlanState(settings: settings, syllabus: syllabus, progress: progress), on: date(2027, 2, 1), calendar: calendar).isEmpty)
    }

    @Test func chaptersWorkedOn_listsCompletedFirstWithVQFStages() {
        let todayMorning = date(2026, 12, 8, hour: 9)
        let todayNoon = date(2026, 12, 8, hour: 12)
        let yesterday = date(2026, 12, 7, hour: 20)

        var progress = PlanProgress()
        // c1 completed today (V + Q + F)
        progress["c1"].set(.video, done: true, at: todayMorning)
        progress["c1"].set(.qbank, done: true, at: todayMorning)
        progress["c1"].qbankResult = QBankResult(correct: 18, total: 20)
        progress["c1"].set(.flashcards, done: true, at: todayNoon)
        // c2 partially done today (only V)
        progress["c2"].set(.video, done: true, at: todayNoon)
        // c3 done yesterday -> excluded
        progress["c3"].set(.video, done: true, at: yesterday)

        let state = PlanState(syllabus: sampleSyllabus(), progress: progress)
        let list = PlanMath.chaptersWorkedOn(day: todayNoon, in: state, calendar: calendar)
        #expect(list.map(\.chapterID) == ["c1", "c2"])
        #expect(list[0].isChapterComplete)
        #expect(list[0].videoDone && list[0].qbankDone && list[0].flashcardsDone)
        #expect(!list[1].isChapterComplete)
        #expect(list[1].videoDone && !list[1].qbankDone)
    }

    @Test func eveningPacePayoff_showsDailyMinutesSavedAfterTodayProgress() {
        let now = date(2026, 12, 8, hour: 21)
        let target = date(2026, 12, 18, hour: 21)
        var progress = PlanProgress()
        progress["c1"].set(.video, done: true, at: now)
        progress["c1"].set(.qbank, done: true, at: now)

        let settings = PlanSettings(
            syllabusTargetDate: target,
            videoPlaybackSpeed: 1.0,
            videoNotesBufferPercent: 0,
            videoRoundMinutes: 5,
            calculatorQBankMinutesPerChapter: 30,
            calculatorFlashcardsMinutesPerDay: 0
        )
        let state = PlanState(
            settings: settings,
            syllabus: sampleSyllabus(),
            progress: progress,
            videoDurations: ["c1": 120, "c2": 60, "c3": 60]
        )

        let payoff = PlanMath.eveningPacePayoff(state: state, now: now, calendar: calendar)
        #expect(payoff.completedTodayCount == 1)
        #expect(payoff.beforeDailyMinutes > payoff.afterDailyMinutes)
        #expect(payoff.minutesSaved == payoff.beforeDailyMinutes - payoff.afterDailyMinutes)
    }

    @Test func rebalanceToday_cascadesUndoneTimedTasksFromNowAndRollsOverflow() {
        let now = date(2026, 12, 8, hour: 22, minute: 5) // 10:05 PM -> next free starts 10:15 PM
        let dayStart = calendar.startOfDay(for: now)

        let completedAnchor = PlanTask(
            id: "done1",
            title: "Done morning",
            day: dayStart,
            reminderMinutes: 10 * 60,
            durationMinutes: 60,
            completedAt: now
        )
        let blockerLater = PlanTask(
            id: "doneLater",
            title: "Busy 10:30",
            day: dayStart,
            reminderMinutes: 22 * 60 + 30,
            durationMinutes: 30,
            completedAt: now
        )
        let undone1 = PlanTask(id: "u1", title: "Task 1", day: dayStart, reminderMinutes: 9 * 60, durationMinutes: 60)
        let undone2 = PlanTask(id: "u2", title: "Task 2", day: dayStart, reminderMinutes: 14 * 60, durationMinutes: 60)

        let slots = PlanSchedule.rebalanceToday(
            in: PlanTaskList(tasks: [completedAnchor, blockerLater, undone1, undone2]),
            progress: PlanProgress(),
            studyStartMinutes: 8 * 60,
            studyEndMinutes: 24 * 60,
            now: now,
            calendar: calendar
        )

        #expect(slots["done1"] == nil)
        #expect(slots["u1"]?.day == dayStart)
        #expect(slots["u1"]?.startMinutes == 23 * 60) // avoids 10:30–11:00 completed anchor!
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: dayStart)!
        #expect(slots["u2"]?.day == tomorrow)
        #expect(slots["u2"]?.startMinutes == 8 * 60)
    }

    @Test func backwardsCompatibleCodable_decodesMinimalLegacyPayloads() throws {
        let legacySettingsJSON = Data(#"{"examName":"INI CET"}"#.utf8)
        let decodedSettings = try JSONDecoder().decode(PlanSettings.self, from: legacySettingsJSON)
        #expect(decodedSettings.examName == "INI CET")
        #expect(decodedSettings.studyDaysPerWeek == 7)
        #expect(decodedSettings.calculatorIncludeQBank == true)
        #expect(decodedSettings.spacedRevisionIntervals == [7, 21, 45])

        let legacyProgressJSON = Data(#"{}"#.utf8)
        let decodedProgress = try JSONDecoder().decode(ChapterProgress.self, from: legacyProgressJSON)
        #expect(decodedProgress.revisionCount == 0)
        #expect(decodedProgress.lastRevisedAt == nil)

        let legacyReminderJSON = Data(#"{"morningEnabled":false,"morningMinutes":480,"eveningEnabled":true,"eveningMinutes":1230,"autoSync":false}"#.utf8)
        let decodedReminder = try JSONDecoder().decode(PlanReminderSettings.self, from: legacyReminderJSON)
        #expect(decodedReminder.morningEnabled == false)
        #expect(decodedReminder.planPromptEnabled == false)
        #expect(decodedReminder.planPromptTarget == .tomorrow)
    }
}
