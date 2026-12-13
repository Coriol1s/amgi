//
//  TaskTextParserTests.swift
//  AppCoreTests
//

import Foundation
import Testing
@testable import AppCore

@Suite struct TaskTextParserTests {
    private var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        return cal
    }

    /// Thursday 3 December 2026, 9 pm.
    private var now: Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 21))!
    }

    private var syllabus: PlanSyllabus {
        PlanSyllabus(subjects: SyllabusBuilder.subjects(fromTags: [
            "Marrow_ED8::Medicine::Gastroenterology::01_Diarrhea",
            "Marrow_ED8::Medicine::Gastroenterology::07_Infectious_diarrhoea",
            "Marrow_ED8::Medicine::Cardiology::01_Cardiac_cycle",
            "Marrow_ED8::Medicine::Cardiology::03_Aortic_stenosis",
            "Marrow_ED8::Orthopaedics::08_Pelvis_and_tests",
        ]))
    }

    private func parse(_ text: String) -> TaskTextParse {
        TaskTextParser.parse(text, syllabus: syllabus, tags: SubjectTagList(), now: now, calendar: calendar)
    }

    private func chapterName(_ p: TaskTextParse) -> String? {
        p.chapterID.flatMap { syllabus.location(of: $0)?.chapter.name }
    }

    @Test func fullSentence_fillsEverything() {
        let p = parse("Medicine GIT 01 video today from 8am to 10am")
        #expect(p.tagID == "Medicine")
        #expect(chapterName(p) == "01 Diarrhea")
        #expect(p.kind == .video)
        #expect(p.day == calendar.startOfDay(for: now))
        #expect(p.startMinutes == 8 * 60)
        #expect(p.durationMinutes == 120)
        #expect(p.leftover.isEmpty)
    }

    @Test func numberWithoutSystem_offersEveryMatch() {
        let p = parse("Medicine 01 video today")
        #expect(p.chapterIDs.count == 2)
        #expect(p.chapterID == nil)
    }

    @Test func chapterByName_andDuration() {
        let p = parse("infectious diarrhoea qbank tomorrow 6pm for 1.5h")
        #expect(chapterName(p) == "07 Infectious Diarrhoea")
        #expect(p.kind == .qbank)
        #expect(p.startMinutes == 18 * 60)
        #expect(p.durationMinutes == 90)
        #expect(p.day == calendar.date(from: DateComponents(year: 2026, month: 12, day: 4)))
    }

    @Test func subjectAlias_noSystems_rangeWithoutMeridiem() {
        let p = parse("Ortho 08 flashcards on friday 8-10")
        #expect(p.tagID == "Orthopaedics")
        #expect(chapterName(p) == "08 Pelvis and Tests")
        #expect(p.kind == .flashcards)
        #expect(p.startMinutes == 8 * 60)
        #expect(p.durationMinutes == 120)
    }

    @Test func dates_dayFirst() {
        #expect(parse("Cardio 03 video 5/12").day == calendar.date(from: DateComponents(year: 2026, month: 12, day: 5)))
        #expect(parse("Cardio 03 video 12 jan").day == calendar.date(from: DateComponents(year: 2027, month: 1, day: 12)))
    }

    @Test func plainTask_keepsTitle() {
        let p = parse("Read Harrison 8pm for 2 hours")
        #expect(p.leftover == "Read Harrison")
        #expect(p.startMinutes == 20 * 60)
        #expect(p.durationMinutes == 120)
        #expect(p.chapterIDs.isEmpty)
    }

    @Test func subjectNames_mapToTags() {
        let tags = SubjectTagList()
        #expect(tags.tags.count == 19)
        #expect(tags.tag(forSubjectName: "Obstetrics and Gynaecology")?.id == "OBG")
        #expect(tags.tag(forSubjectName: "OBGYN")?.id == "OBG")
        #expect(tags.tag(forSubjectName: "Paediatrics")?.id == "Pediatrics")
        #expect(tags.tag(forSubjectName: "Forensic Medicine")?.id == "Forensic Medicine")
    }

    @Test func timeline_overlappingTasksShareTheWidth() {
        let day = now
        let a = PlanTask(title: "a", day: day, reminderMinutes: 480, durationMinutes: 120)
        let b = PlanTask(title: "b", day: day, reminderMinutes: 540, durationMinutes: 60)
        let c = PlanTask(title: "c", day: day, reminderMinutes: 600, durationMinutes: 30)
        let slots = Dictionary(uniqueKeysWithValues: PlanSchedule.timeline([a, b, c]).map { ($0.taskID, $0) })
        #expect(slots[a.id]?.columns == 2)
        #expect(slots[b.id]?.column == 1)
        #expect(slots[c.id]?.columns == 1)
    }

    @Test func timeline_shortTasksAndStudiedBlocksNeverOverlap() {
        let day = now
        // 15 minutes, drawn at least 30 minutes tall: the next task, 15
        // minutes later, must not sit under it.
        let a = PlanTask(title: "a", day: day, reminderMinutes: 480, durationMinutes: 15)
        let b = PlanTask(title: "b", day: day, reminderMinutes: 495, durationMinutes: 60)
        let plain = Dictionary(uniqueKeysWithValues: PlanSchedule.timeline([a, b]).map { ($0.taskID, $0) })
        #expect(plain[a.id]?.columns == 1)
        let drawn = Dictionary(uniqueKeysWithValues: PlanSchedule.timeline([a, b], minimumMinutes: 30).map { ($0.taskID, $0) })
        #expect(drawn[a.id]?.columns == 2)
        #expect(drawn[a.id]?.column != drawn[b.id]?.column)

        // Studying drawn for `a` at 8:20 to 9:20 also claims its column.
        let c = PlanTask(title: "c", day: day, reminderMinutes: 540, durationMinutes: 30)
        let studied = Dictionary(uniqueKeysWithValues: PlanSchedule.timeline([a, c], extents: [a.id: 500...560]).map { ($0.taskID, $0) })
        #expect(studied[a.id]?.columns == 2)
        #expect(studied[a.id]?.column != studied[c.id]?.column)
        // The slot keeps its planned times.
        #expect(studied[a.id]?.start == 480)
        #expect(studied[a.id]?.end == 495)
    }

    @Test func pastedContents_dropsPageNumbersAndTagsChapters() {
        let subject = SyllabusBuilder.subject(named: "Anatomy", fromText: """
        Contents
        UPPER LIMB
        1. Brachial plexus ............ 12
        Axilla .......... 20-25
        Chapter 3: Shoulder joint   31
        """)
        #expect(subject.systems.map(\.name) == ["Upper Limb"])
        #expect(subject.chapters.map(\.name) == ["Brachial Plexus", "Axilla", "Shoulder Joint"])
        #expect(subject.chapters.first?.tag == "Marrow_ED8::Anatomy::Upper_Limb::01_Brachial_Plexus")
    }

    @Test func cardsTaggedLater_joinThePastedSubject() {
        let pasted = SyllabusBuilder.subject(named: "Anatomy", fromText: "# Upper Limb\nBrachial plexus")
        let fromTags = SyllabusBuilder.subjects(fromTags: [
            "Marrow_ED8::Anatomy::Upper_Limb::01_Brachial_plexus",
            "Marrow_ED8::Anatomy::Upper_Limb::09_Extra",
        ])
        let merged = SyllabusBuilder.merge(existing: PlanSyllabus(subjects: [pasted]), rebuiltFromTags: fromTags)
        #expect(merged.subjects.count == 1)
        #expect(merged.subjects[0].chapters.count == 2)
    }

    @Test func weakness_fromQBankAlone() {
        let low = ChapterWeakness(seen: 0, reviewed30: 0, failed30: 0, forgotten: 0, trouble: 0, qbank: QBankResult(correct: 9, total: 20))
        #expect(low.source == .qbank)
        #expect(low.level == .weak)
        let high = ChapterWeakness(seen: 0, reviewed30: 0, failed30: 0, forgotten: 0, trouble: 0, qbank: QBankResult(correct: 17, total: 20))
        #expect(high.level == .strong)
    }

    @Test func multiWordKinds_doNotLeaveStrayWordsInTitle() {
        let qbank = TaskTextParser.parse(
            "Medicine GIT 01 question bank today 9pm",
            syllabus: syllabus,
            tags: SubjectTagList(),
            now: now,
            calendar: calendar
        )
        #expect(qbank.kind == .qbank)
        #expect(qbank.chapterID == "tags::Medicine::Gastroenterology::01_Diarrhea")
        #expect(qbank.remainder.isEmpty)

        let cards = TaskTextParser.parse(
            "diarrhea flash cards tomorrow 8am",
            syllabus: syllabus,
            tags: SubjectTagList(),
            now: now,
            calendar: calendar
        )
        #expect(cards.kind == .flashcards)
        #expect(cards.chapterID == "tags::Medicine::Gastroenterology::01_Diarrhea")
        #expect(cards.remainder.isEmpty)
    }

    @Test func fallbackPickerContext_narrowsChapterNumberAndWords() {
        let withSystem = TaskTextParser.parse(
            "01 video today",
            syllabus: syllabus,
            tags: SubjectTagList(),
            defaultSubjectID: "tags::Medicine",
            defaultSystemID: "tags::Medicine::Gastroenterology",
            now: now,
            calendar: calendar
        )
        #expect(chapterName(withSystem) == "01 Diarrhea")

        let withKind = TaskTextParser.parse(
            "infectious diarrhoea today 8am",
            syllabus: syllabus,
            tags: SubjectTagList(),
            defaultKind: .video,
            now: now,
            calendar: calendar
        )
        #expect(chapterName(withKind) == "07 Infectious Diarrhoea")
    }

    @Test func resolveChapter_linksManualAndFormattedTitlesSafely() {
        let formatted = syllabus.resolveChapter(title: "01 Diarrhea — Video")
        #expect(formatted?.chapterID == "Marrow_ED8::Medicine::Gastroenterology::01_Diarrhea")
        #expect(formatted?.kind == .video)

        let manualName = syllabus.resolveChapter(title: "Aortic stenosis", tagID: "Medicine", kind: .video)
        #expect(manualName?.chapterID == "Marrow_ED8::Medicine::Cardiology::03_Aortic_stenosis")
        #expect(manualName?.kind == .video)

        // Ambiguous across systems: never guess.
        let ambiguous = syllabus.resolveChapter(title: "Medicine 01", tagID: "Medicine", kind: .video)
        #expect(ambiguous == nil)

        // Plain custom task without syllabus context stays unlinked.
        let custom = syllabus.resolveChapter(title: "Buy groceries")
        #expect(custom == nil)
    }

    @Test func rescheduleToFreeTime_placesInNextGapAndRespectsStudyHours() {
        let dayStart = calendar.startOfDay(for: now) // 2026-12-03 00:00
        let current = calendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 10, minute: 5))! // 10:05 AM

        // Existing busy block 10:15 - 11:00 AM
        let blocker = PlanTask(id: "busy", title: "Busy", day: dayStart, reminderMinutes: 10 * 60 + 15, durationMinutes: 45)
        let overdue = PlanTask(id: "overdue", title: "Catch up", day: calendar.date(byAdding: .day, value: -1, to: dayStart)!, durationMinutes: 30)

        let slots = PlanSchedule.rescheduleToFreeTime(
            [overdue],
            allTasks: [blocker, overdue],
            studyStartMinutes: 8 * 60,
            studyEndMinutes: 24 * 60,
            now: current,
            calendar: calendar
        )
        let placed = slots["overdue"]
        #expect(placed?.day == dayStart)
        #expect(placed?.startMinutes == 11 * 60)

        // When today's window is too short, roll to tomorrow's studyStartMinutes.
        let nearMidnight = calendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 23, minute: 50))!
        let nextDaySlot = PlanSchedule.nextFreeSlot(
            durationMinutes: 45,
            existing: [],
            studyStartMinutes: 9 * 60,
            studyEndMinutes: 24 * 60,
            after: nearMidnight,
            calendar: calendar
        )
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: dayStart)!
        #expect(nextDaySlot.day == tomorrow)
        #expect(nextDaySlot.startMinutes == 9 * 60)

        // Late-night study hours past midnight (8:00 AM - 2:00 AM = 1560): at 12:20 AM Dec 4, slot opens at 12:20 AM (5-min grid); 12:22 AM rounds up to 12:25 AM.
        let lateNight = calendar.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 0, minute: 20))!
        let dec4 = calendar.startOfDay(for: lateNight)
        let lateSlot = PlanSchedule.nextFreeSlot(
            durationMinutes: 60,
            existing: [],
            studyStartMinutes: 8 * 60,
            studyEndMinutes: 26 * 60,
            after: lateNight,
            calendar: calendar
        )
        #expect(lateSlot.day == dec4)
        #expect(lateSlot.startMinutes == 20)

        let oddLateNight = calendar.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 0, minute: 22))!
        let oddLateSlot = PlanSchedule.nextFreeSlot(
            durationMinutes: 60,
            existing: [],
            studyStartMinutes: 8 * 60,
            studyEndMinutes: 26 * 60,
            after: oddLateNight,
            calendar: calendar
        )
        #expect(oddLateSlot.day == dec4)
        #expect(oddLateSlot.startMinutes == 25)
    }

    @Test func missedToday_returnsOnlyUndonePastTodayTasks() {
        let dayStart = calendar.startOfDay(for: now) // 9:00 PM on Dec 3
        let earlierUndone = PlanTask(id: "m1", title: "Morning video", day: dayStart, reminderMinutes: 9 * 60, durationMinutes: 30)
        let earlierDone = PlanTask(id: "d1", title: "Done video", day: dayStart, reminderMinutes: 10 * 60, durationMinutes: 30, completedAt: now)
        let upcoming = PlanTask(id: "u1", title: "Night review", day: dayStart, reminderMinutes: 21 * 60 + 30, durationMinutes: 30)
        let untimed = PlanTask(id: "a1", title: "Any time", day: dayStart, reminderMinutes: nil)

        let missed = PlanSchedule.missedToday(
            in: PlanTaskList(tasks: [earlierUndone, earlierDone, upcoming, untimed]),
            progress: PlanProgress(),
            now: now,
            calendar: calendar
        )
        #expect(missed.map(\.id) == ["m1"])
    }

    @Test func nextPerSystem_andNextStepAfterFinishing_handleCardsAndZeroCards() {
        let medGI = PlanSystem(id: "sys-gi", name: "GI", chapters: [
            PlanChapter(id: "c1", name: "01 Diarrhea", tag: "tag1"),
            PlanChapter(id: "c2", name: "02 Celiac", tag: nil),
        ])
        let medCardio = PlanSystem(id: "sys-cardio", name: "Cardiology", chapters: [
            PlanChapter(id: "c3", name: "01 Valve", tag: nil),
        ])
        let pathHeme = PlanSystem(id: "sys-heme", name: "Hematology", chapters: [
            PlanChapter(id: "p1", name: "01 Anemia", tag: "tagP1"),
        ])
        let syllabus = PlanSyllabus(subjects: [
            PlanSubject(id: "sub-med", name: "Medicine", source: .manual, systems: [medGI, medCardio]),
            PlanSubject(id: "sub-path", name: "Pathology", source: .manual, systems: [pathHeme]),
        ])

        var progress = PlanProgress()
        progress["c1"].set(.video, done: true, at: now) // GI c1 awaits QBank -> Flashcards
        progress["p1"].set(.video, done: true, at: now.addingTimeInterval(60))
        progress["p1"].set(.qbank, done: true, at: now.addingTimeInterval(120)) // Path p1 awaits Flashcards

        let settings = PlanSettings(trackedSystemIDs: ["sys-cardio"], hiddenSystemIDs: ["sys-heme"])
        let state = PlanState(settings: settings, syllabus: syllabus, progress: progress)

        let items = PlanMath.nextPerSystem(in: state) { $0.id == "p1" || $0.id == "c1" }
        #expect(items.map(\.systemID) == ["sys-gi", "sys-cardio"])
        #expect(items[0].chapterID == "c1")
        #expect(items[0].nextKind == .qbank)
        #expect(items[1].chapterID == "c3")
        #expect(items[1].nextKind == .video)

        // When QBank finishes on zero-card chapter c2, video + qbank complete the chapter -> chains to next chapter.
        progress["c2"].set(.video, done: true, at: now)
        progress["c2"].set(.qbank, done: true, at: now)
        let stateAfterZeroCard = PlanState(settings: settings, syllabus: syllabus, progress: progress)
        let step = PlanMath.nextStepAfterFinishing(chapterID: "c2", in: stateAfterZeroCard) { $0.id == "c1" }
        #expect(step?.remainingKinds.isEmpty == true)
        #expect(step?.nextChapterID == "c1")

        // On c1 (has cards) after video, remainingKinds contains qbank + flashcards.
        let stepWithCards = PlanMath.nextStepAfterFinishing(chapterID: "c1", in: stateAfterZeroCard) { $0.id == "c1" }
        #expect(stepWithCards?.remainingKinds == [.qbank, .flashcards])
    }

    @Test func nextPerSystem_supportsWholeSubjectRowsAlongsideSystems() {
        let medGI = PlanSystem(id: "sys-gi", name: "GI", chapters: [
            PlanChapter(id: "c1", name: "01 Diarrhea", tag: nil),
        ])
        let medCardio = PlanSystem(id: "sys-cardio", name: "Cardiology", chapters: [
            PlanChapter(id: "c2", name: "01 Valve", tag: nil),
        ])
        let medPulmo = PlanSystem(id: "sys-pulmo", name: "Pulmonology", chapters: [
            PlanChapter(id: "c3", name: "01 Asthma", tag: nil),
        ])
        let med = PlanSubject(id: "sub-med", name: "Medicine", source: .manual, systems: [medGI, medCardio, medPulmo])
        let syllabus = PlanSyllabus(subjects: [med])

        var progress = PlanProgress()
        progress["c1"].set(.video, done: true, at: now)
        progress["c1"].set(.qbank, done: true, at: now) // GI c1 complete -> subject should pick Cardio c2

        let settings = PlanSettings(
            trackedSubjectIDs: ["sub-med"],
            trackedSystemIDs: ["sys-pulmo"]
        )
        let items = PlanMath.nextPerSystem(in: PlanState(settings: settings, syllabus: syllabus, progress: progress)) { _ in false }
        #expect(items.count == 2)
        #expect(items.contains { $0.isSubjectLevel && $0.subjectID == "sub-med" && $0.chapterID == "c2" && $0.id == "subject::sub-med" })
        #expect(items.contains { !$0.isSubjectLevel && $0.systemID == "sys-pulmo" && $0.chapterID == "c3" && $0.id == "sys-pulmo" })
    }

    @Test func freeSlotPhrases_areParsedWithoutPollutingTitle() {
        let p1 = parse("Medicine GIT 01 video next free time")
        #expect(p1.wantsNextFreeSlot)
        #expect(chapterName(p1) == "01 Diarrhea")
        #expect(p1.kind == .video)
        #expect(p1.startMinutes == nil)
        #expect(p1.leftover.isEmpty)

        let p2 = parse("infectious diarrhoea qbank tomorrow in free slot")
        #expect(p2.wantsNextFreeSlot)
        #expect(chapterName(p2) == "07 Infectious Diarrhoea")
        #expect(p2.kind == .qbank)
        #expect(p2.day == calendar.date(from: DateComponents(year: 2026, month: 12, day: 4)))
        #expect(p2.leftover.isEmpty)
    }
}
