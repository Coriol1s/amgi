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

    @Test func studyDayWindow_countsPostMidnightWorkTowardPreviousDay() {
        // Dec 13 study day with an 8:00 start runs until Dec 14 08:00.
        let dec13 = date(2026, 12, 13, hour: 12)
        let window = PlanMath.studyDayWindow(of: dec13, studyStartMinutes: 8 * 60, calendar: calendar)
        var progress = PlanProgress()
        progress["c1"].set(.video, done: true, at: date(2026, 12, 13, hour: 22))
        progress["c2"].set(.video, done: true, at: date(2026, 12, 14, hour: 0, minute: 40))
        progress["c3"].set(.video, done: true, at: date(2026, 12, 14, hour: 9))
        let state = PlanState(syllabus: sampleSyllabus(), progress: progress)
        let list = PlanMath.chaptersWorkedOn(day: dec13, in: state, window: window, calendar: calendar)
        #expect(Set(list.map(\.chapterID)) == ["c1", "c2"])
        #expect(PlanMath.today(progress, now: dec13, window: window, calendar: calendar).videos == 2)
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
        let now = date(2026, 12, 8, hour: 22, minute: 5) // 10:05 PM -> next free starts 10:05 PM on 5-min grid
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

    @Test func planDayBaseDraft_excludesBreaksFromCarryOversAndLeavesAnchorsUnchecked() {
        let yesterday = date(2026, 12, 7, hour: 10)
        let today = date(2026, 12, 8, hour: 9)

        let ch1 = PlanChapter(id: "c1", name: "01 Diarrhea", tag: "Marrow::Med::GI::01")
        let ch2 = PlanChapter(id: "c2", name: "02 Celiac", tag: "Marrow::Med::GI::02")
        let qb1 = PlanQBankModule(
            id: "qb1",
            number: 1,
            title: "Diarrhea & Malabsorption",
            systemName: "Gastrointestinal System",
            systemID: "s1",
            questionCount: 20,
            linkedChapterIDs: ["c1"]
        )
        let sys = PlanSystem(id: "s1", name: "Gastroenterology", chapters: [ch1, ch2])
        let med = PlanSubject(id: "med", name: "Medicine", source: .tags, systems: [sys], qbankModules: [qb1])

        var progress = PlanProgress()
        progress["c1"].set(.video, done: true, at: yesterday) // ch1 watched -> qb1 ready, ch2 next anchor

        let overdueBreak = PlanTask(
            id: "old-break",
            title: "Break",
            day: yesterday,
            reminderMinutes: 12 * 60,
            durationMinutes: 15,
            isBreak: true
        )
        let overdueTask = PlanTask(
            id: "old-study",
            title: "Revise Liver",
            day: yesterday,
            reminderMinutes: 14 * 60,
            durationMinutes: 30,
            kind: .notes
        )

        let state = PlanState(
            settings: PlanSettings(),
            syllabus: PlanSyllabus(subjects: [med]),
            progress: progress
        )
        let items = PlanMath.planDayBaseDraft(
            targetDay: today,
            state: state,
            tasks: PlanTaskList(tasks: [overdueBreak, overdueTask]),
            tags: SubjectTagList(),
            cardsDue: 25,
            now: today,
            calendar: calendar
        )

        #expect(!items.contains(where: { $0.id == "carry-old-break" }))
        let carry = items.first(where: { $0.id == "carry-old-study" })
        #expect(carry?.isSelectedByDefault == true)

        let flashcards = items.first(where: {
            if case .flashcardsDue = $0.category { return true }
            return false
        })
        #expect(flashcards?.isSelectedByDefault == true)

        let anchorLecture = items.first(where: { $0.chapterID == "c2" && $0.kind == .video })
        #expect(anchorLecture != nil)
        #expect(anchorLecture?.isSelectedByDefault == false)

        let readyQBank = items.first(where: { $0.qbankModuleID == "qb1" })
        #expect(readyQBank != nil)
        #expect(readyQBank?.isSelectedByDefault == false)
    }

    @Test func planDayAdaptiveFollowUps_unlocksNextLectureAndTwoQBanksAndChains() {
        let ch1 = PlanChapter(id: "c1", name: "01 GI Basics", tag: "Marrow::Med::GI::01")
        let ch2 = PlanChapter(id: "c2", name: "02 Diarrhea", tag: "Marrow::Med::GI::02")
        let ch3 = PlanChapter(id: "c3", name: "03 IBD", tag: "Marrow::Med::GI::03")
        let qb1 = PlanQBankModule(
            id: "qb1",
            number: 1,
            title: "Diarrhea MCQs",
            systemName: "GI",
            systemID: "s1",
            questionCount: 15,
            linkedChapterIDs: ["c2"]
        )
        let qb2 = PlanQBankModule(
            id: "qb2",
            number: 2,
            title: "GI Basics MCQs",
            systemName: "GI",
            systemID: "s1",
            questionCount: 18,
            linkedChapterIDs: ["c1"]
        )
        let qb3 = PlanQBankModule(
            id: "qb3",
            number: 3,
            title: "IBD MCQs",
            systemName: "GI",
            systemID: "s1",
            questionCount: 20,
            linkedChapterIDs: ["c3"]
        )
        let sys = PlanSystem(id: "s1", name: "GI", chapters: [ch1, ch2, ch3])
        let med = PlanSubject(id: "med", name: "Medicine", source: .tags, systems: [sys], qbankModules: [qb1, qb2, qb3])
        let state = PlanState(settings: PlanSettings(), syllabus: PlanSyllabus(subjects: [med]), progress: PlanProgress())

        // Selecting c1 + c2 unlocks next sequential lecture c3 and up to 2 related QBanks
        let firstWave = PlanMath.planDayAdaptiveFollowUps(
            in: state,
            alreadyScheduledChapterIDs: [],
            selectedLectureChapterIDs: ["c1"],
            existingDraftChapterKindKeys: ["c1|video"],
            existingDraftQBankIDs: [],
            activeSystemKeys: ["med|s1"],
            tags: SubjectTagList()
        )
        #expect(firstWave.contains(where: { $0.chapterID == "c2" && $0.kind == .video && !$0.isSelectedByDefault }))
        let unlockedQBanks = firstWave.filter { $0.qbankModuleID != nil }
        #expect(!unlockedQBanks.isEmpty && unlockedQBanks.count <= 2)
        #expect(unlockedQBanks.contains(where: { $0.qbankModuleID == "qb2" }))

        // Checking c2 chains and unlocks c3
        let secondWave = PlanMath.planDayAdaptiveFollowUps(
            in: state,
            alreadyScheduledChapterIDs: [],
            selectedLectureChapterIDs: ["c1", "c2"],
            existingDraftChapterKindKeys: ["c1|video", "c2|video"],
            existingDraftQBankIDs: [],
            activeSystemKeys: ["med|s1"],
            tags: SubjectTagList()
        )
        #expect(secondWave.contains(where: { $0.chapterID == "c3" && $0.kind == .video }))
    }

    @Test func reconcileAutoBreaks_insertsAtNinetyMinutesAndRespectsSuppression() {
        let t1 = PlanDayDraftItem(
            id: "t1", title: "Lecture 1", subtitle: "", durationMinutes: 50,
            subjectTagID: nil, chapterID: "c1", kind: .video, category: .upNext(chapterID: "c1", kind: .video), isSelectedByDefault: true
        )
        let t2 = PlanDayDraftItem(
            id: "t2", title: "Lecture 2", subtitle: "", durationMinutes: 45,
            subjectTagID: nil, chapterID: "c2", kind: .video, category: .upNext(chapterID: "c2", kind: .video), isSelectedByDefault: true
        )
        let t3 = PlanDayDraftItem(
            id: "t3", title: "QBank", subtitle: "", durationMinutes: 30,
            subjectTagID: nil, chapterID: nil, kind: .qbank, category: .custom, isSelectedByDefault: true
        )

        // Two 50+45 = 95m selected tasks cross 90m threshold -> auto-break after t2
        let res = PlanMath.reconcileAutoBreaks(
            items: [t1, t2, t3],
            selectedIDs: ["t1", "t2", "t3"],
            defaultBreakMinutes: 20
        )
        #expect(res.items.map(\.id) == ["t1", "t2", "autobreak-after-t2", "t3"])
        #expect(res.items[2].isBreak)
        #expect(res.items[2].durationMinutes == 20)
        #expect(res.selectedIDs.contains("autobreak-after-t2"))

        // Suppressing that auto-break prevents respawn
        let suppressed = PlanMath.reconcileAutoBreaks(
            items: [t1, t2, t3],
            selectedIDs: ["t1", "t2", "t3"],
            defaultBreakMinutes: 20,
            suppressedAutoBreakAfterIDs: ["t2"]
        )
        #expect(!suppressed.items.contains(where: { $0.isBreak }))

        // Manual placement inserts after the latest checked task
        let insertIdxAll = PlanMath.recommendedBreakInsertIndex(in: [t1, t2, t3], selectedIDs: ["t1", "t2", "t3"])
        #expect(insertIdxAll == 3)
        let insertIdxTwo = PlanMath.recommendedBreakInsertIndex(in: [t1, t2, t3], selectedIDs: ["t1", "t2"])
        #expect(insertIdxTwo == 2)
    }

    @Test func slotPlanDayItems_pinsExplicitTimesFirstAndFlowsAutoInOrder() {
        let day = date(2026, 12, 8, hour: 8, minute: 0)
        let blocker = PlanTask(
            id: "blocker",
            title: "Morning Rounds",
            day: day,
            reminderMinutes: 10 * 60, // 10:00 - 11:00
            durationMinutes: 60
        )
        let inputs: [PlanSchedule.PlanDaySlotInput] = [
            .init(id: "auto1", durationMinutes: 45, pinnedStartMinutes: nil),
            .init(id: "brk", durationMinutes: 15, pinnedStartMinutes: 11 * 60), // Pinned 11:00 - 11:15
            .init(id: "auto2", durationMinutes: 45, pinnedStartMinutes: nil),
        ]

        let slots = PlanSchedule.slotPlanDayItems(
            inputs,
            day: day,
            existingTasks: [blocker],
            studyStartMinutes: 9 * 60,
            studyEndMinutes: 22 * 60,
            now: day,
            calendar: calendar
        )

        #expect(slots["brk"]?.startMinutes == 11 * 60)
        #expect(slots["brk"]?.durationMinutes == 15)
        // auto1 fits at 9:00-9:45 before blocker (10:00-11:00)
        #expect(slots["auto1"]?.startMinutes == 9 * 60)
        // auto2 cannot fit in 9:45-10:00 and pinned break occupies 11:00-11:15, so auto2 lands at 11:15
        #expect(slots["auto2"]?.startMinutes == 11 * 60 + 15)
    }

    @Test func breakEndBriefing_tracksTaskCompletionStrictlyIndependentOfClockTime() {
        let day = date(2026, 12, 8, hour: 9, minute: 0)
        let t1 = PlanTask(id: "t1", title: "Done Lecture", day: day, reminderMinutes: 9 * 60, durationMinutes: 45, completedAt: day)
        let brk = PlanTask(id: "b1", title: "Break", day: day, reminderMinutes: 9 * 60 + 45, durationMinutes: 15, isBreak: true)
        let t2 = PlanTask(id: "t2", title: "Next QBank", day: day, reminderMinutes: 10 * 60, durationMinutes: 30, kind: .qbank)
        let list = PlanTaskList(tasks: [t1, brk, t2])
        let state = PlanState(settings: PlanSettings(examName: "INICET"), syllabus: sampleSyllabus(), progress: PlanProgress())

        let morningTime = date(2026, 12, 8, hour: 10, minute: 0)
        let lateNightTime = date(2026, 12, 8, hour: 23, minute: 0)

        let bMorning = PlanMath.breakEndBriefing(for: brk, state: state, tasks: list, studiedSecondsToday: 2700, cardsDue: 10, now: morningTime, calendar: calendar)
        let bNight = PlanMath.breakEndBriefing(for: brk, state: state, tasks: list, studiedSecondsToday: 2700, cardsDue: 10, now: lateNightTime, calendar: calendar)

        // Breaks excluded: 1 completed of 2 non-break tasks -> 50%, headline identical regardless of clock time
        #expect(bMorning.completedTasksCount == 1)
        #expect(bMorning.totalPlannedTasksCount == 2)
        #expect(bMorning.percentComplete == 50)
        #expect(bMorning.headline == bNight.headline)
        #expect(bMorning.subline == bNight.subline)
        #expect(bMorning.nextTask?.id == "t2")
        #expect(bMorning.projectedFinishTime == date(2026, 12, 8, hour: 10, minute: 30))
    }

    @Test func mostRecentlyStudiedSystem_picksLatestActivityAcrossSubjectsAndBuildsQuery() {
        let older = date(2026, 12, 5, hour: 14)
        let newer = date(2026, 12, 8, hour: 19)

        let cardioCh = PlanChapter(id: "cv1", name: "01 ECG", tag: "Marrow::Med::CVS::01")
        let giCh = PlanChapter(id: "gi1", name: "01 Diarrhea", tag: "Marrow::Med::GI::01")
        let cvSys = PlanSystem(id: "cvs", name: "Cardiovascular System", chapters: [cardioCh])
        let giSys = PlanSystem(id: "gi", name: "Gastrointestinal System", chapters: [giCh])
        let giQB = PlanQBankModule(id: "qb-gi", number: 1, title: "Diarrhea", systemID: "gi", questionCount: 12)
        let med = PlanSubject(id: "med", name: "Medicine", source: .tags, systems: [cvSys, giSys], qbankModules: [giQB])

        var progress = PlanProgress()
        progress["cv1"].set(.video, done: true, at: older)
        progress[qbankModule: "qb-gi"] = QBankModuleProgress(completedAt: newer, result: QBankResult(correct: 10, total: 12), updatedAt: newer)

        let state = PlanState(settings: PlanSettings(), syllabus: PlanSyllabus(subjects: [med]), progress: progress)
        let scope = PlanMath.mostRecentlyStudiedSystem(in: state)

        #expect(scope?.subjectID == "med")
        #expect(scope?.systemID == "gi")
        #expect(scope?.systemName == "Gastrointestinal System")
        #expect(scope?.lastActivityAt == newer)
        #expect(scope?.tagQuery?.contains("Marrow::Med::GI::") == true)
    }

    @Test func fiveMinuteGrid_rescheduleAndSlotPlanDayItemsRoundTo5Min() {
        let dayStart = date(2026, 12, 8, hour: 0, minute: 0)
        let nowOdd = date(2026, 12, 8, hour: 10, minute: 2)
        let nextSlot = PlanSchedule.nextFreeSlot(
            durationMinutes: 25,
            existing: [],
            studyStartMinutes: 8 * 60,
            studyEndMinutes: 24 * 60,
            after: nowOdd,
            calendar: calendar
        )
        #expect(nextSlot.day == dayStart)
        #expect(nextSlot.startMinutes == 10 * 60 + 5)

        let planNow = date(2026, 12, 8, hour: 9, minute: 1)
        let slotted = PlanSchedule.slotPlanDayItems(
            [.init(id: "t1", durationMinutes: 20)],
            day: dayStart,
            existingTasks: [],
            studyStartMinutes: 8 * 60,
            studyEndMinutes: 24 * 60,
            now: planNow,
            calendar: calendar
        )
        #expect(slotted["t1"]?.startMinutes == 9 * 60 + 5)
    }

    @Test func reflowAfterEdit_moveFirstTaskShiftsFollowingUpAndDown() {
        let day = date(2026, 12, 8, hour: 0, minute: 0)
        let t1 = PlanTask(id: "t1", title: "Task 1", day: day, reminderMinutes: 9 * 60, durationMinutes: 60)
        let t2 = PlanTask(id: "t2", title: "Task 2", day: day, reminderMinutes: 10 * 60, durationMinutes: 60)
        let t3 = PlanTask(id: "t3", title: "Task 3", day: day, reminderMinutes: 11 * 60, durationMinutes: 60)

        let movedDown = PlanSchedule.reflowAfterEdit(
            editedTaskID: "t1",
            oldStartMinutes: 9 * 60,
            oldDurationMinutes: 60,
            newStartMinutes: 9 * 60 + 15,
            newDurationMinutes: 60,
            day: day,
            allTasks: [t1, t2, t3],
            progress: PlanProgress(),
            allowReorder: false,
            calendar: calendar
        )
        #expect(movedDown["t1"]?.startMinutes == 9 * 60 + 15)
        #expect(movedDown["t2"]?.startMinutes == 10 * 60 + 15)
        #expect(movedDown["t3"]?.startMinutes == 11 * 60 + 15)

        let s1 = PlanTask(id: "t1", title: "Task 1", day: day, reminderMinutes: 9 * 60 + 15, durationMinutes: 60)
        let s2 = PlanTask(id: "t2", title: "Task 2", day: day, reminderMinutes: 10 * 60 + 15, durationMinutes: 60)
        let s3 = PlanTask(id: "t3", title: "Task 3", day: day, reminderMinutes: 11 * 60 + 15, durationMinutes: 60)
        let movedUp = PlanSchedule.reflowAfterEdit(
            editedTaskID: "t1",
            oldStartMinutes: 9 * 60 + 15,
            oldDurationMinutes: 60,
            newStartMinutes: 9 * 60,
            newDurationMinutes: 60,
            day: day,
            allTasks: [s1, s2, s3],
            progress: PlanProgress(),
            allowReorder: false,
            calendar: calendar
        )
        #expect(movedUp["t1"]?.startMinutes == 9 * 60)
        #expect(movedUp["t2"]?.startMinutes == 10 * 60)
        #expect(movedUp["t3"]?.startMinutes == 11 * 60)
    }

    @Test func reflowAfterEdit_moveMiddleTaskCascadesFollowingAndPushesEarlierOnlyOnOverlap() {
        let day = date(2026, 12, 8, hour: 0, minute: 0)
        let t1 = PlanTask(id: "t1", title: "Task 1", day: day, reminderMinutes: 9 * 60, durationMinutes: 60)
        let t2 = PlanTask(id: "t2", title: "Task 2", day: day, reminderMinutes: 10 * 60, durationMinutes: 60)
        let t3 = PlanTask(id: "t3", title: "Task 3", day: day, reminderMinutes: 11 * 60, durationMinutes: 60)

        let downChanges = PlanSchedule.reflowAfterEdit(
            editedTaskID: "t2",
            oldStartMinutes: 10 * 60,
            oldDurationMinutes: 60,
            newStartMinutes: 10 * 60 + 15,
            newDurationMinutes: 60,
            day: day,
            allTasks: [t1, t2, t3],
            progress: PlanProgress(),
            allowReorder: false,
            calendar: calendar
        )
        #expect(downChanges["t1"] == nil)
        #expect(downChanges["t2"]?.startMinutes == 10 * 60 + 15)
        #expect(downChanges["t3"]?.startMinutes == 11 * 60 + 15)

        let upOverlap = PlanSchedule.reflowAfterEdit(
            editedTaskID: "t2",
            oldStartMinutes: 10 * 60,
            oldDurationMinutes: 60,
            newStartMinutes: 9 * 60 + 45,
            newDurationMinutes: 60,
            day: day,
            allTasks: [t1, t2, t3],
            progress: PlanProgress(),
            allowReorder: false,
            calendar: calendar
        )
        #expect(upOverlap["t1"]?.startMinutes == 8 * 60 + 45)
        #expect(upOverlap["t2"]?.startMinutes == 9 * 60 + 45)
        #expect(upOverlap["t3"]?.startMinutes == 10 * 60 + 45)

        let t1Gap = PlanTask(id: "t1", title: "Task 1", day: day, reminderMinutes: 8 * 60 + 30, durationMinutes: 30)
        let upNoOverlap = PlanSchedule.reflowAfterEdit(
            editedTaskID: "t2",
            oldStartMinutes: 10 * 60,
            oldDurationMinutes: 60,
            newStartMinutes: 9 * 60 + 45,
            newDurationMinutes: 60,
            day: day,
            allTasks: [t1Gap, t2, t3],
            progress: PlanProgress(),
            allowReorder: false,
            calendar: calendar
        )
        #expect(upNoOverlap["t1"] == nil)
        #expect(upNoOverlap["t2"]?.startMinutes == 9 * 60 + 45)
        #expect(upNoOverlap["t3"]?.startMinutes == 10 * 60 + 45)
    }

    @Test func reflowAfterEdit_resizeDurationClosesGapAndShiftsFollowing() {
        let day = date(2026, 12, 8, hour: 0, minute: 0)
        let t1 = PlanTask(id: "t1", title: "Task 1", day: day, reminderMinutes: 9 * 60, durationMinutes: 60)
        let t2 = PlanTask(id: "t2", title: "Task 2", day: day, reminderMinutes: 10 * 60, durationMinutes: 60)
        let t3 = PlanTask(id: "t3", title: "Task 3", day: day, reminderMinutes: 11 * 60, durationMinutes: 60)

        let shorter = PlanSchedule.reflowAfterEdit(
            editedTaskID: "t1",
            oldStartMinutes: 9 * 60,
            oldDurationMinutes: 60,
            newStartMinutes: 9 * 60,
            newDurationMinutes: 50,
            day: day,
            allTasks: [t1, t2, t3],
            progress: PlanProgress(),
            allowReorder: false,
            calendar: calendar
        )
        #expect(shorter["t1"]?.durationMinutes == 50)
        #expect(shorter["t2"]?.startMinutes == 9 * 60 + 50)
        #expect(shorter["t3"]?.startMinutes == 10 * 60 + 50)

        let longer = PlanSchedule.reflowAfterEdit(
            editedTaskID: "t1",
            oldStartMinutes: 9 * 60,
            oldDurationMinutes: 60,
            newStartMinutes: 9 * 60,
            newDurationMinutes: 65,
            day: day,
            allTasks: [t1, t2, t3],
            progress: PlanProgress(),
            allowReorder: false,
            calendar: calendar
        )
        #expect(longer["t1"]?.durationMinutes == 65)
        #expect(longer["t2"]?.startMinutes == 10 * 60 + 5)
        #expect(longer["t3"]?.startMinutes == 11 * 60 + 5)
    }

    @Test func reflowAfterEdit_allowReorderSwapsAndPacksWithoutGaps() {
        let day = date(2026, 12, 8, hour: 0, minute: 0)
        let t1 = PlanTask(id: "t1", title: "Task 1", day: day, reminderMinutes: 9 * 60, durationMinutes: 60)
        let t2 = PlanTask(id: "t2", title: "Task 2", day: day, reminderMinutes: 10 * 60, durationMinutes: 60)
        let t3 = PlanTask(id: "t3", title: "Task 3", day: day, reminderMinutes: 11 * 60, durationMinutes: 60)

        let swapDown = PlanSchedule.reflowAfterEdit(
            editedTaskID: "t1",
            oldStartMinutes: 9 * 60,
            oldDurationMinutes: 60,
            newStartMinutes: 10 * 60 + 35,
            newDurationMinutes: 60,
            day: day,
            allTasks: [t1, t2, t3],
            progress: PlanProgress(),
            allowReorder: true,
            calendar: calendar
        )
        #expect(swapDown["t2"]?.startMinutes == 9 * 60)
        #expect(swapDown["t1"]?.startMinutes == 10 * 60)
        #expect(swapDown["t3"] == nil)

        let swapUp = PlanSchedule.reflowAfterEdit(
            editedTaskID: "t3",
            oldStartMinutes: 11 * 60,
            oldDurationMinutes: 60,
            newStartMinutes: 9 * 60 + 25,
            newDurationMinutes: 60,
            day: day,
            allTasks: [t1, t2, t3],
            progress: PlanProgress(),
            allowReorder: true,
            calendar: calendar
        )
        #expect(swapUp["t3"]?.startMinutes == 9 * 60)
        #expect(swapUp["t1"]?.startMinutes == 10 * 60)
        #expect(swapUp["t2"]?.startMinutes == 11 * 60)

        let movePastAll = PlanSchedule.reflowAfterEdit(
            editedTaskID: "t1",
            oldStartMinutes: 9 * 60,
            oldDurationMinutes: 60,
            newStartMinutes: 13 * 60,
            newDurationMinutes: 60,
            day: day,
            allTasks: [t1, t2, t3],
            progress: PlanProgress(),
            allowReorder: true,
            calendar: calendar
        )
        #expect(movePastAll["t2"]?.startMinutes == 9 * 60)
        #expect(movePastAll["t3"]?.startMinutes == 10 * 60)
        #expect(movePastAll["t1"]?.startMinutes == 13 * 60)

        let moveIntoOpenMorning = PlanSchedule.reflowAfterEdit(
            editedTaskID: "t2",
            oldStartMinutes: 10 * 60,
            oldDurationMinutes: 60,
            newStartMinutes: 7 * 60,
            newDurationMinutes: 60,
            day: day,
            allTasks: [t1, t2, t3],
            progress: PlanProgress(),
            allowReorder: true,
            calendar: calendar
        )
        #expect(moveIntoOpenMorning["t2"]?.startMinutes == 7 * 60)
        #expect(moveIntoOpenMorning["t1"] == nil)
        #expect(moveIntoOpenMorning["t3"]?.startMinutes == 10 * 60)
    }

    @Test func reflowAfterEdit_keepsCompletedTasksAnchored() {
        let day = date(2026, 12, 8, hour: 0, minute: 0)
        let t1 = PlanTask(id: "t1", title: "Task 1", day: day, reminderMinutes: 9 * 60, durationMinutes: 30)
        let doneAnchor = PlanTask(id: "done", title: "Completed", day: day, reminderMinutes: 9 * 60 + 30, durationMinutes: 30, completedAt: day)
        let t2 = PlanTask(id: "t2", title: "Task 2", day: day, reminderMinutes: 10 * 60, durationMinutes: 60)

        let expanded = PlanSchedule.reflowAfterEdit(
            editedTaskID: "t1",
            oldStartMinutes: 9 * 60,
            oldDurationMinutes: 30,
            newStartMinutes: 9 * 60,
            newDurationMinutes: 45,
            day: day,
            allTasks: [t1, doneAnchor, t2],
            progress: PlanProgress(),
            allowReorder: false,
            calendar: calendar
        )
        #expect(expanded["done"] == nil)
        #expect(expanded["t2"]?.startMinutes == 10 * 60 + 15)

        let shrinkAnchor = PlanTask(id: "done2", title: "Anchor", day: day, reminderMinutes: 9 * 60 + 45, durationMinutes: 30, completedAt: day)
        let shrinkT1 = PlanTask(id: "s1", title: "First", day: day, reminderMinutes: 8 * 60 + 30, durationMinutes: 60)
        let shrinkT2 = PlanTask(id: "s2", title: "Later", day: day, reminderMinutes: 10 * 60 + 15, durationMinutes: 30)
        let shrunk = PlanSchedule.reflowAfterEdit(
            editedTaskID: "s1",
            oldStartMinutes: 8 * 60 + 30,
            oldDurationMinutes: 60,
            newStartMinutes: 8 * 60 + 30,
            newDurationMinutes: 30,
            day: day,
            allTasks: [shrinkT1, shrinkAnchor, shrinkT2],
            progress: PlanProgress(),
            allowReorder: false,
            calendar: calendar
        )
        #expect(shrunk["done2"] == nil)
        #expect(shrunk["s2"] == nil) // Stays past 9:45-10:15 anchor rather than overlapping it
    }

    @Test func planDayAdaptiveFollowUps_includesSelectedLectureFlashcardsAt30SecondsPerCard() {
        #expect(PlanMath.estimatedFlashcardsMinutes(cardCount: 10) == 5)
        #expect(PlanMath.estimatedFlashcardsMinutes(cardCount: 25) == 15)
        #expect(PlanMath.estimatedFlashcardsMinutes(cardCount: 40) == 20)
        #expect(PlanMath.estimatedFlashcardsMinutes(cardCount: 65) == 35)

        let c1 = PlanChapter(id: "c1", name: "01 Pituitary", tag: "Med::Endo::01")
        let c2 = PlanChapter(id: "c2", name: "02 Thyroid", tag: "Med::Endo::02")
        let c3 = PlanChapter(id: "c3", name: "03 Adrenal", tag: nil)
        let sys = PlanSystem(id: "s1", name: "Endocrine System", chapters: [c1, c2, c3])
        let med = PlanSubject(id: "med", name: "Medicine", source: .tags, systems: [sys])
        let state = PlanState(settings: PlanSettings(), syllabus: PlanSyllabus(subjects: [med]), progress: PlanProgress())

        let counts: [String: Int] = ["c1": 25, "c2": 65, "c3": 0]
        let followUps = PlanMath.planDayAdaptiveFollowUps(
            in: state,
            alreadyScheduledChapterIDs: [],
            selectedLectureChapterIDs: ["c1", "c2", "c3"],
            existingDraftChapterKindKeys: ["c1|video", "c2|video", "c3|video"],
            existingDraftQBankIDs: [],
            activeSystemKeys: ["med|s1"],
            tags: SubjectTagList(),
            chapterHasCards: { (counts[$0.id] ?? 0) > 0 },
            chapterCardCount: { counts[$0.id] }
        )

        let fc1 = followUps.first { $0.chapterID == "c1" && $0.kind == .flashcards }
        let fc2 = followUps.first { $0.chapterID == "c2" && $0.kind == .flashcards }
        let fc3 = followUps.first { $0.chapterID == "c3" && $0.kind == .flashcards }
        #expect(fc1?.durationMinutes == 15)
        #expect(fc1?.subtitle.contains("25 cards") == true)
        #expect(fc2?.durationMinutes == 35)
        #expect(fc2?.subtitle.contains("65 cards") == true)
        #expect(fc3 == nil)
    }

    @Test func recommendedBreakInsertIndex_slotsAfterLatestCheckedTaskAndAfterPinnedTask() {
        let day = date(2026, 12, 8, hour: 0, minute: 0)
        let items = [
            PlanDayDraftItem(id: "i0", title: "Carry", subtitle: "", durationMinutes: 30, subjectTagID: nil, chapterID: nil, kind: nil, category: .custom, isSelectedByDefault: false),
            PlanDayDraftItem(id: "i1", title: "Lecture 1", subtitle: "", durationMinutes: 45, subjectTagID: nil, chapterID: "c1", kind: .video, category: .upNext(chapterID: "c1", kind: .video), isSelectedByDefault: true),
            PlanDayDraftItem(id: "i2", title: "Lecture 2", subtitle: "", durationMinutes: 45, subjectTagID: nil, chapterID: nil, kind: .video, category: .custom, isSelectedByDefault: false),
        ]

        // Only i1 checked -> custom break inserts at index 2 (after i1, never at 0)
        #expect(PlanMath.recommendedBreakInsertIndex(in: items, selectedIDs: ["i1"]) == 2)
        // Nothing checked -> appends at end
        #expect(PlanMath.recommendedBreakInsertIndex(in: items, selectedIDs: []) == items.count)

        // When previous checked task is pinned at 14:00-14:45, an Auto break inserted right after it slots at 14:45 (not 8:00 AM start of day)
        let slotted = PlanSchedule.slotPlanDayItems(
            [
                .init(id: "i1", durationMinutes: 45, pinnedStartMinutes: 14 * 60),
                .init(id: "brk", durationMinutes: 15, pinnedStartMinutes: nil),
            ],
            day: day,
            existingTasks: [],
            studyStartMinutes: 8 * 60,
            studyEndMinutes: 22 * 60,
            now: day,
            calendar: calendar
        )
        #expect(slotted["i1"]?.startMinutes == 14 * 60)
        #expect(slotted["brk"]?.startMinutes == 14 * 60 + 45)
    }

    @Test func reflowAfterInsert_pushesCollidingTasksAndBreaksIgnoringStudyHours() {
        let day = date(2026, 12, 8, hour: 0, minute: 0)
        let nextDay = calendar.date(byAdding: .day, value: 1, to: day)!

        // Early morning insert before 8 AM study window pushes both task & break down seamlessly
        let t1 = PlanTask(id: "t1", title: "Morning Task", day: day, reminderMinutes: 6 * 60 + 30, durationMinutes: 30)
        let b1 = PlanTask(id: "b1", title: "Tea Break", day: day, reminderMinutes: 7 * 60, durationMinutes: 15, isBreak: true)
        let t2 = PlanTask(id: "t2", title: "Unrelated Later", day: day, reminderMinutes: 10 * 60, durationMinutes: 45)

        let earlyInsert = PlanSchedule.reflowAfterInsert(
            insertedTaskID: "new1",
            startMinutes: 6 * 60 + 15,
            durationMinutes: 45, // 6:15 - 7:00 -> pushes t1 to 7:00 and b1 to 7:30; t2 untouched
            day: day,
            allTasks: [t1, b1, t2],
            progress: PlanProgress(),
            calendar: calendar
        )
        #expect(earlyInsert["new1"]?.startMinutes == 6 * 60 + 15)
        #expect(earlyInsert["t1"]?.startMinutes == 7 * 60)
        #expect(earlyInsert["b1"]?.startMinutes == 7 * 60 + 30)
        #expect(earlyInsert["t2"] == nil)

        // Late-night insert past 12 AM pushes colliding task onto next day at 00:15
        let lateExisting = PlanTask(id: "late", title: "Late Task", day: day, reminderMinutes: 23 * 60 + 45, durationMinutes: 30)
        let midnightInsert = PlanSchedule.reflowAfterInsert(
            insertedTaskID: "newLate",
            startMinutes: 23 * 60 + 30,
            durationMinutes: 45, // 23:30 - 00:15 next day
            day: day,
            allTasks: [lateExisting],
            progress: PlanProgress(),
            calendar: calendar
        )
        #expect(midnightInsert["late"]?.day == nextDay)
        #expect(midnightInsert["late"]?.startMinutes == 15)
    }

    @Test func reflowAfterActualEnd_handlesShorterAndLongerCompletionForTasksAndBreaksIgnoringStudyHours() {
        let day = date(2026, 12, 8, hour: 0, minute: 0)
        let nextDay = calendar.date(byAdding: .day, value: 1, to: day)!

        let t1 = PlanTask(id: "t1", title: "First Block", day: day, reminderMinutes: 6 * 60, durationMinutes: 60) // 6:00-7:00 (before 8 AM!)
        let b1 = PlanTask(id: "b1", title: "Break", day: day, reminderMinutes: 7 * 60, durationMinutes: 15, isBreak: true)
        let t2 = PlanTask(id: "t2", title: "Second Block", day: day, reminderMinutes: 7 * 60 + 15, durationMinutes: 45)

        // Finished 20m early at 6:40 -> t1 shrinks to 40m, break pulls up to 6:40, t2 pulls up to 6:55
        let earlyFinish = PlanSchedule.reflowAfterActualEnd(
            taskID: "t1",
            actualEndMinutes: 6 * 60 + 40,
            day: day,
            allTasks: [t1, b1, t2],
            progress: PlanProgress(),
            calendar: calendar
        )
        #expect(earlyFinish["t1"]?.durationMinutes == 40)
        #expect(earlyFinish["b1"]?.startMinutes == 6 * 60 + 40)
        #expect(earlyFinish["t2"]?.startMinutes == 6 * 60 + 55)

        // Running long past midnight: tLate (23:10-23:40) + break (23:40-23:55) + tFollow (23:55-00:15) -> actualEnd at 23:50 shifts break to 23:50 and tFollow to 00:05 next day
        let tLate = PlanTask(id: "tl", title: "Late Block", day: day, reminderMinutes: 23 * 60 + 10, durationMinutes: 30)
        let bLate = PlanTask(id: "bl", title: "Late Break", day: day, reminderMinutes: 23 * 60 + 40, durationMinutes: 15, isBreak: true)
        let tFollow = PlanTask(id: "tf", title: "Night Cards", day: day, reminderMinutes: 23 * 60 + 55, durationMinutes: 20)
        let lateFinish = PlanSchedule.reflowAfterActualEnd(
            taskID: "tl",
            actualEndMinutes: 23 * 60 + 50,
            day: day,
            allTasks: [tLate, bLate, tFollow],
            progress: PlanProgress(),
            calendar: calendar
        )
        #expect(lateFinish["tl"]?.durationMinutes == 40)
        #expect(lateFinish["bl"]?.startMinutes == 23 * 60 + 50)
        #expect(lateFinish["tf"]?.day == nextDay)
        #expect(lateFinish["tf"]?.startMinutes == 5)
    }

    @Test func reflowAfterEdit_moveAndResizeBreakAdjustsSurroundingTasks() {
        let day = date(2026, 12, 8, hour: 0, minute: 0)
        let t1 = PlanTask(id: "t1", title: "Morning Lecture", day: day, reminderMinutes: 7 * 60, durationMinutes: 45)
        let brk = PlanTask(id: "brk", title: "Break", day: day, reminderMinutes: 7 * 60 + 45, durationMinutes: 15, isBreak: true)
        let t2 = PlanTask(id: "t2", title: "QBank", day: day, reminderMinutes: 8 * 60, durationMinutes: 30)

        // Resize break longer 15m -> 25m shifts t2 from 8:00 to 8:10
        let resizedBreak = PlanSchedule.reflowAfterEdit(
            editedTaskID: "brk",
            oldStartMinutes: 7 * 60 + 45,
            oldDurationMinutes: 15,
            newStartMinutes: 7 * 60 + 45,
            newDurationMinutes: 25,
            day: day,
            allTasks: [t1, brk, t2],
            progress: PlanProgress(),
            allowReorder: false,
            calendar: calendar
        )
        #expect(resizedBreak["brk"]?.durationMinutes == 25)
        #expect(resizedBreak["t2"]?.startMinutes == 8 * 60 + 10)
        #expect(resizedBreak["t1"] == nil)

        // Drag break up earlier before t1 (ignoring 8 AM study window) swaps order and packs tightly
        let movedBreak = PlanSchedule.reflowAfterEdit(
            editedTaskID: "brk",
            oldStartMinutes: 7 * 60 + 45,
            oldDurationMinutes: 15,
            newStartMinutes: 7 * 60 + 5,
            newDurationMinutes: 15,
            day: day,
            allTasks: [t1, brk, t2],
            progress: PlanProgress(),
            allowReorder: true,
            calendar: calendar
        )
        #expect(movedBreak["brk"]?.startMinutes == 7 * 60)
        #expect(movedBreak["t1"]?.startMinutes == 7 * 60 + 15)
        #expect(movedBreak["t2"] == nil)
    }

    @Test func reflowForOvertime_expandsTaskAndShiftsFollowingTasksAndBreaks() {
        let day = date(2026, 12, 8, hour: 0, minute: 0)
        let t1 = PlanTask(id: "t1", title: "Lecture", day: day, reminderMinutes: 6 * 60, durationMinutes: 45)
        let b1 = PlanTask(id: "b1", title: "Break", day: day, reminderMinutes: 6 * 60 + 45, durationMinutes: 15, isBreak: true)
        let t2 = PlanTask(id: "t2", title: "QBank", day: day, reminderMinutes: 7 * 60, durationMinutes: 30)

        let overtime = PlanSchedule.reflowForOvertime(
            taskID: "t1",
            newDurationMinutes: 57, // rounds up to 60m -> +15m
            day: day,
            allTasks: [t1, b1, t2],
            progress: PlanProgress(),
            calendar: calendar
        )
        #expect(overtime["t1"]?.durationMinutes == 60)
        #expect(overtime["b1"]?.startMinutes == 7 * 60)
        #expect(overtime["t2"]?.startMinutes == 7 * 60 + 15)
    }

    @Test func rebalanceToday_ignoreStudyHoursPacksFromEarlyMorningAndPastMidnight() {
        let earlyNow = date(2026, 12, 8, hour: 6, minute: 12) // before 8 AM window
        let dayStart = calendar.startOfDay(for: earlyNow)
        let u1 = PlanTask(id: "u1", title: "Early Block", day: dayStart, reminderMinutes: 7 * 60, durationMinutes: 30)
        let b1 = PlanTask(id: "b1", title: "Break", day: dayStart, reminderMinutes: 7 * 60 + 30, durationMinutes: 15, isBreak: true)

        let slots = PlanSchedule.rebalanceToday(
            in: PlanTaskList(tasks: [u1, b1]),
            progress: PlanProgress(),
            studyStartMinutes: 8 * 60,
            studyEndMinutes: 24 * 60,
            ignoreStudyHours: true,
            now: earlyNow,
            calendar: calendar
        )
        #expect(slots["u1"]?.day == dayStart)
        #expect(slots["u1"]?.startMinutes == 6 * 60 + 15) // ignores 8:00 AM floor!
        #expect(slots["b1"]?.startMinutes == 6 * 60 + 45)

        // Late-night rebalance at 23:48 packs starting at 23:50 and rolls overflow to tomorrow 00:00 (not 8 AM!)
        let lateNow = date(2026, 12, 8, hour: 23, minute: 48)
        let n1 = PlanTask(id: "n1", title: "Last Block", day: dayStart, reminderMinutes: 22 * 60, durationMinutes: 10)
        let n2 = PlanTask(id: "n2", title: "Post-Midnight Block", day: dayStart, reminderMinutes: 22 * 60 + 30, durationMinutes: 30)
        let lateSlots = PlanSchedule.rebalanceToday(
            in: PlanTaskList(tasks: [n1, n2]),
            progress: PlanProgress(),
            studyStartMinutes: 8 * 60,
            studyEndMinutes: 24 * 60,
            ignoreStudyHours: true,
            now: lateNow,
            calendar: calendar
        )
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: dayStart)!
        #expect(lateSlots["n1"]?.day == dayStart)
        #expect(lateSlots["n1"]?.startMinutes == 23 * 60 + 50)
        #expect(lateSlots["n2"]?.day == tomorrow)
        #expect(lateSlots["n2"]?.startMinutes == 0)
    }

    // MARK: Rest breaks (90-minute rule) on rebalance

    private func restBreakFixture(_ now: Date, durations: [Int]) -> (tasks: [PlanTask], slots: [String: PlanSchedule.FreeSlot]) {
        let dayStart = calendar.startOfDay(for: now)
        var tasks: [PlanTask] = []
        var slots: [String: PlanSchedule.FreeSlot] = [:]
        var cursor = 10 * 60
        for (i, minutes) in durations.enumerated() {
            let task = PlanTask(id: "t\(i)", title: "Task \(i)", day: dayStart, reminderMinutes: cursor, durationMinutes: minutes)
            tasks.append(task)
            slots[task.id] = PlanSchedule.FreeSlot(day: dayStart, startMinutes: cursor, durationMinutes: minutes)
            cursor += minutes
        }
        return (tasks, slots)
    }

    @Test func restBreaks_addsOneAfterNinetyMinutesWhenMoreStudyFollows() {
        let now = date(2026, 12, 8, hour: 10)
        let fixture = restBreakFixture(now, durations: [45, 45, 30])
        let breaks = PlanSchedule.restBreaks(
            for: fixture.tasks,
            slots: fixture.slots,
            allTasks: fixture.tasks,
            progress: PlanProgress(),
            breakMinutes: 15,
            calendar: calendar
        )
        #expect(breaks.count == 1)
        #expect(breaks.first?.isBreak == true)
        #expect(breaks.first?.durationMinutes == 15)
        #expect(breaks.first?.breakStartedAt == nil)
        // Sorts straight after the second task, ahead of the third.
        #expect(breaks.first?.reminderMinutes == 10 * 60 + 45 + 1)
    }

    @Test func restBreaks_skipsShortRunsAndTheLastItem() {
        let now = date(2026, 12, 8, hour: 10)
        let short = restBreakFixture(now, durations: [45, 30])
        #expect(PlanSchedule.restBreaks(
            for: short.tasks, slots: short.slots, allTasks: short.tasks,
            progress: PlanProgress(), breakMinutes: 15, calendar: calendar
        ).isEmpty)

        // 90 minutes land on the final item: nothing follows, so no break.
        let tail = restBreakFixture(now, durations: [45, 45])
        #expect(PlanSchedule.restBreaks(
            for: tail.tasks, slots: tail.slots, allTasks: tail.tasks,
            progress: PlanProgress(), breakMinutes: 15, calendar: calendar
        ).isEmpty)
    }

    @Test func restBreaks_countsStudyJustFinishedAndResetsAtBreaks() {
        let now = date(2026, 12, 8, hour: 11)
        let dayStart = calendar.startOfDay(for: now)
        let done = PlanTask(id: "done", title: "Done", day: dayStart, reminderMinutes: 9 * 60 + 30, durationMinutes: 60, completedAt: now)
        let a = PlanTask(id: "a", title: "A", day: dayStart, reminderMinutes: 10 * 60 + 30, durationMinutes: 30)
        let b = PlanTask(id: "b", title: "B", day: dayStart, reminderMinutes: 11 * 60, durationMinutes: 30)
        let slots = [
            "a": PlanSchedule.FreeSlot(day: dayStart, startMinutes: 10 * 60 + 30, durationMinutes: 30),
            "b": PlanSchedule.FreeSlot(day: dayStart, startMinutes: 11 * 60, durationMinutes: 30),
        ]
        // 60 done minutes right before + 30 for A = 90, and B follows.
        let breaks = PlanSchedule.restBreaks(
            for: [a, b], slots: slots, allTasks: [done, a, b],
            progress: PlanProgress(), breakMinutes: 10, calendar: calendar
        )
        #expect(breaks.count == 1)
        #expect(breaks.first?.reminderMinutes == 10 * 60 + 30 + 1)

        // An existing break between them resets the count.
        let rest = PlanTask(id: "rest", title: "Break", day: dayStart, reminderMinutes: 10 * 60 + 30, durationMinutes: 10, isBreak: true)
        let withBreak = [
            "rest": PlanSchedule.FreeSlot(day: dayStart, startMinutes: 10 * 60 + 30, durationMinutes: 10),
            "b": PlanSchedule.FreeSlot(day: dayStart, startMinutes: 10 * 60 + 40, durationMinutes: 30),
        ]
        #expect(PlanSchedule.restBreaks(
            for: [rest, b], slots: withBreak, allTasks: [done, rest, b],
            progress: PlanProgress(), breakMinutes: 10, calendar: calendar
        ).isEmpty)
    }

    @Test func rebalanceToday_leavesAStartedBreakAlone() {
        let now = date(2026, 12, 8, hour: 10)
        let dayStart = calendar.startOfDay(for: now)
        var running = PlanTask(id: "run", title: "Break", day: dayStart, reminderMinutes: 10 * 60, durationMinutes: 15, isBreak: true)
        running.breakStartedAt = now
        let planned = PlanTask(id: "p", title: "Planned", day: dayStart, reminderMinutes: 9 * 60, durationMinutes: 30)
        let slots = PlanSchedule.rebalanceToday(
            in: PlanTaskList(tasks: [running, planned]),
            progress: PlanProgress(),
            ignoreStudyHours: true,
            now: now,
            calendar: calendar
        )
        #expect(slots["run"] == nil)
        // The planned task goes after the running break rather than on top of it.
        #expect((slots["p"]?.startMinutes ?? 0) >= 10 * 60 + 15)
    }

    // MARK: Completion reflow and cross-midnight cascade

    @Test func completion_beforeSlotMovesBlockAndPullsLaterTasksUp() {
        let now = date(2026, 12, 8, hour: 14)
        let day = calendar.startOfDay(for: now)
        let early = PlanTask(id: "early", title: "E", day: day, reminderMinutes: 20 * 60, durationMinutes: 30)
        let next = PlanTask(id: "next", title: "N", day: day, reminderMinutes: 20 * 60 + 30, durationMinutes: 30)
        let changes = PlanSchedule.reflowAfterCompletion(
            taskID: "early",
            actualStart: date(2026, 12, 8, hour: 13, minute: 30),
            actualEnd: now,
            allTasks: [early, next],
            progress: PlanProgress(),
            now: now,
            calendar: calendar
        )
        #expect(changes["early"]?.startMinutes == 13 * 60 + 30)
        #expect(changes["early"]?.durationMinutes == 30)
        // The freed 30 minutes pull the next task up, never before now.
        #expect(changes["next"]?.startMinutes == 20 * 60)
    }

    @Test func completion_lateShiftsLaterTasksDown() {
        let now = date(2026, 12, 8, hour: 10, minute: 20)
        let day = calendar.startOfDay(for: now)
        let running = PlanTask(id: "run", title: "R", day: day, reminderMinutes: 9 * 60 + 30, durationMinutes: 30)
        let next = PlanTask(id: "next", title: "N", day: day, reminderMinutes: 10 * 60, durationMinutes: 30)
        let changes = PlanSchedule.reflowAfterCompletion(
            taskID: "run",
            actualStart: date(2026, 12, 8, hour: 9, minute: 30),
            actualEnd: now,
            allTasks: [running, next],
            progress: PlanProgress(),
            now: now,
            calendar: calendar
        )
        #expect(changes["run"]?.durationMinutes == 50)
        #expect(changes["next"]?.startMinutes == 10 * 60 + 20)
    }

    @Test func completion_withoutTimerKeepsPlannedLengthAndEndsAtTheTick() {
        let now = date(2026, 12, 8, hour: 14)
        let day = calendar.startOfDay(for: now)
        let task = PlanTask(id: "t", title: "T", day: day, reminderMinutes: 12 * 60 + 50, durationMinutes: 50)
        let changes = PlanSchedule.reflowAfterCompletion(
            taskID: "t",
            actualStart: now,
            actualEnd: now,
            allTasks: [task],
            progress: PlanProgress(),
            now: now,
            keepDuration: true,
            calendar: calendar
        )
        // Planned 12:50 for 50 minutes, ticked at 2 pm: it moves to end at 2 pm, not stretch to it.
        #expect(changes["t"]?.durationMinutes == 50)
        #expect(changes["t"]?.startMinutes == 13 * 60 + 10)
    }

    @Test func focusSessionUnion_newestEditWinsAndDeletionSticks() {
        let start = date(2026, 12, 8, hour: 9)
        let original = FocusSession(
            id: "s", taskID: "t", title: "T", kind: nil, chapterID: nil, subjectTagID: nil,
            startedAt: start, endedAt: start.addingTimeInterval(1800), activeSeconds: 1800, device: "a"
        )
        var edited = original
        edited.activeSeconds = 3600
        edited.updatedAt = start.addingTimeInterval(60)
        #expect(FocusSession.union([edited], [original]).first?.activeSeconds == 3600)
        let deleted = edited.tombstone(now: start.addingTimeInterval(120))
        let merged = FocusSession.union([deleted], [original, edited])
        #expect(FocusSession.live(merged).isEmpty)
    }

    @Test func cascade_pushesNextDayTasksWhenTailSpillsPastMidnight() {
        let day = date(2026, 12, 8, hour: 0)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: day) ?? day
        let late = PlanTask(id: "late", title: "L", day: day, reminderMinutes: 23 * 60, durationMinutes: 60)
        let after = PlanTask(id: "after", title: "A", day: tomorrow, reminderMinutes: 0, durationMinutes: 30)
        let changes = PlanSchedule.reflowAfterEdit(
            editedTaskID: "late",
            oldStartMinutes: 23 * 60,
            oldDurationMinutes: 60,
            newStartMinutes: 23 * 60,
            newDurationMinutes: 90,
            day: day,
            allTasks: [late, after],
            progress: PlanProgress(),
            calendar: calendar
        )
        #expect(changes["after"]?.startMinutes == 30)
    }
}
