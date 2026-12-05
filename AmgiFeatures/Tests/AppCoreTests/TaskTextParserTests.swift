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
        #expect(chapterName(p) == "07 Infectious diarrhoea")
        #expect(p.kind == .qbank)
        #expect(p.startMinutes == 18 * 60)
        #expect(p.durationMinutes == 90)
        #expect(p.day == calendar.date(from: DateComponents(year: 2026, month: 12, day: 4)))
    }

    @Test func subjectAlias_noSystems_rangeWithoutMeridiem() {
        let p = parse("Ortho 08 flashcards on friday 8-10")
        #expect(p.tagID == "Orthopaedics")
        #expect(chapterName(p) == "08 Pelvis and tests")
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
        #expect(subject.chapters.map(\.name) == ["Brachial plexus", "Axilla", "Shoulder joint"])
        #expect(subject.chapters.first?.tag == "Marrow_ED8::Anatomy::Upper_Limb::01_Brachial_plexus")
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
        #expect(chapterName(withKind) == "07 Infectious diarrhoea")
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
}
