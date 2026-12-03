//
//  PlanMathTests.swift
//  AppCoreTests
//

import Foundation
import Testing
@testable import AppCore

@Suite struct PlanMathTests {
    private let tags = [
        "Marrow_ED8::Medicine::Nephrology::02_Acute_kidney_injury",
        "Marrow_ED8::Medicine::Cardiology::02_Added_heart_sounds",
        "Marrow_ED8::Medicine::Cardiology::01_Cardiac_cycle",
        "Marrow_ED8::Medicine::Cardiology::99_PYQ_not_in_notes",
        "Marrow_ED8::Medicine::Nephrology::01_Renal_physiology",
        "unrelated::tag",
    ]

    private var deckNames: [String] {
        ["MangoMedic Medicine ED8::01 Cardiology", "MangoMedic Medicine ED8::02 Nephrology"]
    }

    @Test func subjectsFromTags_orderSystemsByDeckNumberAndSkipPYQ() throws {
        let subjects = SyllabusBuilder.subjects(fromTags: tags, deckNames: deckNames)
        let medicine = try #require(subjects.first)
        #expect(subjects.count == 1)
        #expect(medicine.name == "Medicine")
        #expect(medicine.systems.map(\.name) == ["Cardiology", "Nephrology"])
        #expect(medicine.systems[0].chapters.map(\.name) == ["01 Cardiac cycle", "02 Added heart sounds"])
        #expect(medicine.chapters.count == 4)
        #expect(medicine.cardQuery == "\"tag:Marrow_ED8::Medicine::*\"")
    }

    @Test func subjectsFromTags_acceptsSubjectWithoutSystemsAndIgnoresParentTags() throws {
        let subjects = SyllabusBuilder.subjects(fromTags: tags + [
            "Marrow_ED8",
            "Marrow_ED8::Medicine",
            "Marrow_ED8::Medicine::Cardiology",
            "Marrow_ED8::Orthopaedics",
            "Marrow_ED8::Orthopaedics::02_Fracture_healing",
            "Marrow_ED8::Orthopaedics::01_Bone_physiology",
            "Marrow_ED8::Orthopaedics::99_PYQ_not_in_notes",
        ], deckNames: deckNames)
        #expect(subjects.map(\.name) == ["Medicine", "Orthopaedics"])
        #expect(subjects[0].chapters.count == 4)
        let ortho = subjects[1]
        #expect(ortho.systems.map(\.name) == ["Orthopaedics"])
        #expect(ortho.chapters.map(\.name) == ["01 Bone physiology", "02 Fracture healing"])
    }

    @Test func pastedSubject_splitsSystemsAndStripsBullets() {
        let subject = SyllabusBuilder.subject(named: "Surgery", fromText: """
        # GI Surgery
        1. Esophagus
        - Stomach

        Breast:
        • Benign breast disease
        """)
        #expect(subject.systems.map(\.name) == ["GI Surgery", "Breast"])
        #expect(subject.systems[0].chapters.map(\.name) == ["Esophagus", "Stomach"])
        #expect(subject.systems[1].chapters.map(\.name) == ["Benign breast disease"])
        #expect(subject.source == .manual)
    }

    @Test func next_prefersPendingQBankThenUnwatchedVideo() {
        let subjects = SyllabusBuilder.subjects(fromTags: tags, deckNames: deckNames)
        var state = PlanState(syllabus: PlanSyllabus(subjects: subjects))
        let first = subjects[0].chapters[0].id
        #expect(PlanMath.next(in: state)?.chapterID == first)
        #expect(PlanMath.next(in: state)?.kind == .video)

        state.progress[first].set(.video, done: true)
        #expect(PlanMath.next(in: state)?.kind == .qbank)
        #expect(PlanMath.next(in: state, preferring: .video)?.chapterID == subjects[0].chapters[1].id)
    }

    @Test func streak_countsBackFromYesterdayWhenTodayIsEmpty() {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let days: Set<Date> = Set((1...3).compactMap { cal.date(byAdding: .day, value: -$0, to: today) })
        #expect(PlanMath.streak(activeDays: days) == 3)
        #expect(PlanMath.streak(activeDays: days.union([today])) == 4)
        #expect(PlanMath.streak(activeDays: []) == 0)
    }

    @Test func progressMerge_keepsNewerEditPerChapter() {
        let old = Date(timeIntervalSince1970: 100)
        let new = Date(timeIntervalSince1970: 200)
        let mine = PlanProgress(chapters: ["a": ChapterProgress(video: old, updatedAt: old)])
        let theirs = PlanProgress(chapters: [
            "a": ChapterProgress(video: new, qbank: new, updatedAt: new),
            "b": ChapterProgress(notes: new, updatedAt: new),
        ])
        let merged = mine.merged(with: theirs)
        #expect(merged.chapters["a"]?.qbank == new)
        #expect(merged.chapters["b"] != nil)
    }
}
