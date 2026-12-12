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

    @Test func planDayDraft_meetsDailyVideoGoalWithSequentialLecturesFromSingleSystem() {
        let now = date(2026, 12, 8, hour: 9)
        let chapters = (1...4).map { idx in
            PlanChapter(id: "c\(idx)", name: "0\(idx) Endo Topic \(idx)", tag: "Med::Endo::0\(idx)")
        }
        let sys = PlanSystem(id: "s1", name: "Endocrine System", chapters: chapters)
        let qb = PlanQBankModule(
            id: "qb1",
            number: 1,
            title: "General Principles",
            systemName: "Endocrine System",
            systemID: "s1",
            questionCount: 15,
            schemaTopics: [],
            linkedChapterIDs: ["c1"]
        )
        let med = PlanSubject(id: "med", name: "Medicine", source: .tags, systems: [sys], qbankModules: [qb])
        var settings = PlanSettings(videoPlaybackSpeed: 1.0, videoNotesBufferPercent: 0, videoRoundMinutes: 5)
        settings.dailyVideoGoal = 3
        settings.dailyQBankGoal = 0
        settings.dailyStudyMinutes = 300

        let durations = ["c1": 30, "c2": 30, "c3": 30, "c4": 30]
        let initialState = PlanState(
            settings: settings,
            syllabus: PlanSyllabus(subjects: [med]),
            progress: PlanProgress(),
            videoDurations: durations
        )

        let draft = PlanMath.planDayDraft(
            targetDay: now,
            state: initialState,
            tasks: PlanTaskList(),
            tags: SubjectTagList(),
            cardsDue: 0,
            now: now,
            calendar: calendar
        )
        let videoItems = draft.filter { $0.kind == .video }
        let selectedVideos = videoItems.filter(\.isSelectedByDefault)
        let selectedQBanks = draft.filter { $0.kind == .qbank && $0.isSelectedByDefault }
        #expect(videoItems.map(\.chapterID) == ["c1", "c2", "c3", "c4"])
        #expect(selectedVideos.map(\.chapterID) == ["c1", "c2", "c3"])
        #expect(selectedQBanks.isEmpty)

        // Watching 1 video today leaves 2 more videos toward dailyVideoGoal = 3.
        var progress = PlanProgress()
        progress["c1"].set(.video, done: true, at: now)
        let afterOneState = PlanState(
            settings: settings,
            syllabus: PlanSyllabus(subjects: [med]),
            progress: progress,
            videoDurations: durations
        )
        let afterOneDraft = PlanMath.planDayDraft(
            targetDay: now,
            state: afterOneState,
            tasks: PlanTaskList(),
            tags: SubjectTagList(),
            cardsDue: 0,
            now: now,
            calendar: calendar
        )
        let afterOneSelectedVideos = afterOneDraft.filter { $0.kind == .video && $0.isSelectedByDefault }
        #expect(afterOneSelectedVideos.map(\.chapterID) == ["c2", "c3"])
    }

    @Test func planDayDraft_filtersOutUnrelatedLinkedQBanksAndPrioritizesWatchedAndPlanned() {
        let now = date(2026, 12, 8, hour: 9)
        let yesterday = date(2026, 12, 7, hour: 15)
        let chapters = (1...12).map { idx in
            PlanChapter(id: "c\(idx)", name: String(format: "%02d Topic %d", idx, idx), tag: "Med::Endo::\(idx)")
        }
        let sys = PlanSystem(id: "s1", name: "Endocrine System", chapters: chapters)

        let qbWatched = PlanQBankModule(
            id: "qbWatched",
            number: 1,
            title: "Module Watched",
            systemName: "Endocrine System",
            systemID: "s1",
            questionCount: 15,
            schemaTopics: [],
            linkedChapterIDs: ["c1"]
        )
        let qbCovered = PlanQBankModule(
            id: "qbCovered",
            number: 2,
            title: "Module Covered By Planned",
            systemName: "Endocrine System",
            systemID: "s1",
            questionCount: 15,
            schemaTopics: [],
            linkedChapterIDs: ["c1", "c2"]
        )
        let qbPartial = PlanQBankModule(
            id: "qbPartial",
            number: 3,
            title: "Module Partial",
            systemName: "Endocrine System",
            systemID: "s1",
            questionCount: 15,
            schemaTopics: [],
            linkedChapterIDs: ["c1", "c12"]
        )
        let qbOption = PlanQBankModule(
            id: "qbOption",
            number: 4,
            title: "Module Draft Option",
            systemName: "Endocrine System",
            systemID: "s1",
            questionCount: 15,
            schemaTopics: [],
            linkedChapterIDs: ["c5"]
        )
        let qbUnrelated = PlanQBankModule(
            id: "qbUnrelated",
            number: 5,
            title: "Module Unrelated Future",
            systemName: "Endocrine System",
            systemID: "s1",
            questionCount: 15,
            schemaTopics: [],
            linkedChapterIDs: ["c12"]
        )

        let med = PlanSubject(
            id: "med",
            name: "Medicine",
            source: .tags,
            systems: [sys],
            qbankModules: [qbUnrelated, qbOption, qbPartial, qbCovered, qbWatched]
        )

        var progress = PlanProgress()
        progress["c1"].set(.video, done: true, at: yesterday)
        progress["c1"].set(.flashcards, done: true, at: yesterday)

        var settings = PlanSettings(videoPlaybackSpeed: 1.0, videoNotesBufferPercent: 0, videoRoundMinutes: 5)
        settings.dailyVideoGoal = 1
        settings.dailyQBankGoal = 2
        settings.dailyStudyMinutes = 300

        let state = PlanState(
            settings: settings,
            syllabus: PlanSyllabus(subjects: [med]),
            progress: progress
        )

        // Direct ranking check
        let ranked = PlanMath.relevantQBankCandidates(
            in: state,
            scheduledChapterIDs: ["c2"],
            selectedDraftChapterIDs: ["c3"],
            optionDraftChapterIDs: ["c5"],
            activeSystemKeys: ["med|s1"],
            includeUnrelated: false
        )
        #expect(ranked.map(\.module.id) == ["qbWatched", "qbCovered", "qbPartial", "qbOption"])
        #expect(ranked.map(\.relevance) == [.allWatched, .coveredByWatchedAndPlanned, .partialWatchedOrPlanned, .matchesDraftOption])

        let withUnrelated = PlanMath.relevantQBankCandidates(
            in: state,
            scheduledChapterIDs: ["c2"],
            selectedDraftChapterIDs: ["c3"],
            optionDraftChapterIDs: ["c5"],
            activeSystemKeys: ["med|s1"],
            includeUnrelated: true
        )
        #expect(withUnrelated.last?.module.id == "qbUnrelated")
        #expect(withUnrelated.last?.relevance == .unrelated)

        // Plan Day draft check: c2 is already scheduled today, so c3 is selected and c5 is an option; c12 is excluded.
        let plannedC2 = PlanTask(
            title: PlanTask.chapterTitle("02 Topic 2", kind: .video),
            day: now,
            chapterID: "c2",
            kind: .video
        )
        let draft = PlanMath.planDayDraft(
            targetDay: now,
            state: state,
            tasks: PlanTaskList(tasks: [plannedC2]),
            tags: SubjectTagList(),
            cardsDue: 0,
            now: now,
            calendar: calendar
        )
        let qbankIDs = draft.compactMap(\.qbankModuleID)
        #expect(!qbankIDs.contains("qbUnrelated"))
        #expect(qbankIDs.contains("qbWatched"))
        #expect(qbankIDs.contains("qbCovered"))
        let selectedQBankIDs = draft.filter { $0.qbankModuleID != nil && $0.isSelectedByDefault }.compactMap(\.qbankModuleID)
        #expect(selectedQBankIDs == ["qbWatched", "qbCovered"])
    }

    @Test func planDayDraft_respectsDailyStudyMinutesAndNextUnscheduledLecture() {
        let now = date(2026, 12, 8, hour: 9)
        let chapters = (1...3).map { idx in
            PlanChapter(id: "c\(idx)", name: "0\(idx) Topic \(idx)", tag: "Med::Cardio::0\(idx)")
        }
        let sys = PlanSystem(id: "s1", name: "Cardiology", chapters: chapters)
        let med = PlanSubject(id: "med", name: "Medicine", source: .tags, systems: [sys])
        let durations = ["c1": 60, "c2": 60, "c3": 60]

        var tightSettings = PlanSettings(videoPlaybackSpeed: 1.0, videoNotesBufferPercent: 0, videoRoundMinutes: 5)
        tightSettings.dailyVideoGoal = 3
        tightSettings.dailyQBankGoal = 0
        tightSettings.dailyStudyMinutes = 65

        let tightState = PlanState(
            settings: tightSettings,
            syllabus: PlanSyllabus(subjects: [med]),
            progress: PlanProgress(),
            videoDurations: durations
        )
        let tightDraft = PlanMath.planDayDraft(
            targetDay: now,
            state: tightState,
            tasks: PlanTaskList(),
            tags: SubjectTagList(),
            cardsDue: 0,
            now: now,
            calendar: calendar
        )
        #expect(tightDraft.filter { $0.kind == .video && $0.isSelectedByDefault }.map(\.chapterID) == ["c1"])

        var roomySettings = tightSettings
        roomySettings.dailyStudyMinutes = 200
        let roomyState = PlanState(
            settings: roomySettings,
            syllabus: PlanSyllabus(subjects: [med]),
            progress: PlanProgress(),
            videoDurations: durations
        )
        let roomyDraft = PlanMath.planDayDraft(
            targetDay: now,
            state: roomyState,
            tasks: PlanTaskList(),
            tags: SubjectTagList(),
            cardsDue: 0,
            now: now,
            calendar: calendar
        )
        #expect(roomyDraft.filter { $0.kind == .video && $0.isSelectedByDefault }.map(\.chapterID) == ["c1", "c2", "c3"])

        let nextLecture = PlanMath.nextUnscheduledLectureDraft(
            in: roomyState,
            excludingChapterIDs: ["c1", "c2"],
            tags: SubjectTagList()
        )
        #expect(nextLecture?.chapterID == "c3")
        #expect(nextLecture?.kind == .video)
    }
}
