//
//  QBankIndexExtractorTests.swift
//  AppCoreTests
//

import Foundation
import Testing
@testable import AppCore

@Suite("QBank Index Extractor & Syllabus Repair")
struct QBankIndexExtractorTests {

    @Test func extractsMarrowQBankLayoutWithNumbersAndMCQCounts() {
        let lines: [LectureOCRLine] = [
            // Navigation header + filter pills (should be ignored)
            LectureOCRLine(text: "Medicine", minX: 0.45, minY: 0.05, maxX: 0.55, maxY: 0.08),
            LectureOCRLine(text: "All", minX: 0.22, minY: 0.12, maxX: 0.27, maxY: 0.15),
            LectureOCRLine(text: "Completed", minX: 0.47, minY: 0.12, maxX: 0.55, maxY: 0.15),
            // System header
            LectureOCRLine(text: "ENDOCRINE SYSTEM", minX: 0.17, minY: 0.17, maxX: 0.30, maxY: 0.19),
            // Card 3
            LectureOCRLine(text: "3", minX: 0.18, minY: 0.24, maxX: 0.20, maxY: 0.26),
            LectureOCRLine(text: "General Principles of Endocrinology", minX: 0.29, minY: 0.22, maxX: 0.55, maxY: 0.24),
            LectureOCRLine(text: "4.5", minX: 0.31, minY: 0.25, maxX: 0.33, maxY: 0.27),
            LectureOCRLine(text: "13 MCQs", minX: 0.34, minY: 0.25, maxX: 0.40, maxY: 0.27),
            LectureOCRLine(text: "PRO", minX: 0.26, minY: 0.28, maxX: 0.28, maxY: 0.30),
            // Card 4
            LectureOCRLine(text: "4", minX: 0.18, minY: 0.37, maxX: 0.20, maxY: 0.39),
            LectureOCRLine(text: "Disorders of Anterior Pituitary", minX: 0.29, minY: 0.35, maxX: 0.52, maxY: 0.37),
            LectureOCRLine(text: "4.5 | 16 MCQs", minX: 0.31, minY: 0.38, maxX: 0.42, maxY: 0.40),
            // Card 7
            LectureOCRLine(text: "7", minX: 0.18, minY: 0.76, maxX: 0.20, maxY: 0.78),
            LectureOCRLine(text: "Syndrome of Inappropriate Anti-Diuretic Hormone Secretion (SIADH)", minX: 0.29, minY: 0.74, maxX: 0.72, maxY: 0.76),
            LectureOCRLine(text: "4.5 | 9 MCQs", minX: 0.31, minY: 0.77, maxX: 0.41, maxY: 0.79),
        ]

        let extracted = QBankIndexExtractor.extractEntries(from: lines, cropScrollingEdges: true)
        #expect(extracted.count == 3)
        #expect(extracted[0].number == 3)
        #expect(extracted[0].title == "General Principles of Endocrinology")
        #expect(extracted[0].questionCount == 13)
        #expect(extracted[0].systemName == "Endocrine System")

        #expect(extracted[1].number == 4)
        #expect(extracted[1].title == "Disorders of Anterior Pituitary")
        #expect(extracted[1].questionCount == 16)

        #expect(extracted[2].number == 7)
        #expect(extracted[2].questionCount == 9)
    }

    @Test func mergesAndSortsOverlappingRecordingFrames() {
        let frame1 = [
            ExtractedQBankEntry(number: 3, title: "General Principles", questionCount: 13, systemName: "Endocrine System"),
            ExtractedQBankEntry(number: 4, title: "Anterior Pituitary", questionCount: 16, systemName: "Endocrine System"),
        ]
        let frame2 = [
            ExtractedQBankEntry(number: 4, title: "Anterior Pituitary Disorders", questionCount: 16, systemName: "Endocrine System"),
            ExtractedQBankEntry(number: 5, title: "Pituitary Tumours", questionCount: 15, systemName: "Endocrine System"),
        ]
        let merged = QBankIndexExtractor.mergeFrames([frame1, frame2])
        #expect(merged.map(\.number) == [3, 4, 5])
        #expect(merged[2].questionCount == 15)
    }

    @Test func deduplicateChaptersFixesShiftedDuplicatesAndKeepsBothDurationAndTags() {
        let chDur1 = PlanChapter(id: "manual::08_breast1", name: "08 Breast 1", tag: nil)
        let chTag1 = PlanChapter(id: "Marrow_ED8::Surgery::Breast::09_Breast_1", name: "09 Breast 1", tag: "Marrow_ED8::Surgery::Breast::09_Breast_1")
        let chDur2 = PlanChapter(id: "manual::09_breast2", name: "09 Breast 2", tag: nil)
        let chTag2 = PlanChapter(id: "Marrow_ED8::Surgery::Breast::10_Breast_2", name: "10 Breast 2", tag: "Marrow_ED8::Surgery::Breast::10_Breast_2")

        let subject = PlanSubject(
            id: "tags::Surgery",
            name: "Surgery",
            source: .tags,
            systems: [PlanSystem(id: "sys-breast", name: "Breast", chapters: [chDur1, chTag1, chDur2, chTag2])]
        )
        #expect(SyllabusBuilder.duplicateGroupCount(in: subject) == 2)

        var progress = PlanProgress()
        progress[chTag1.id].set(.video, done: true, at: Date(timeIntervalSince1970: 1_000_000))
        var durations: [String: Int] = [chDur1.id: 55, chDur2.id: 58]

        let (cleaned, mergedCount) = SyllabusBuilder.deduplicateChapters(in: subject, progress: &progress, videoDurations: &durations)
        #expect(mergedCount == 2)
        #expect(cleaned.customEdited == true)
        #expect(cleaned.chapters.count == 2)
        #expect(cleaned.chapters[0].id == chDur1.id)
        #expect(cleaned.chapters[0].allTags == ["Marrow_ED8::Surgery::Breast::09_Breast_1"])
        #expect(durations[chDur1.id] == 55)
        #expect(progress[chDur1.id].video != nil)
    }

    @Test func mergeRespectsCustomEditedAndCombinesMultipleTags() {
        let ch = PlanChapter(
            id: "custom::1",
            name: "01 Bone Anatomy",
            linkedTags: ["Marrow_ED8::Ortho::01", "Marrow_ED8::Ortho::01b"]
        )
        #expect(ch.cardQuery == "(\"tag:Marrow_ED8::Ortho::01\" OR \"tag:Marrow_ED8::Ortho::01b\")")

        let pinned = PlanSubject(
            id: "tags::Ortho",
            name: "Ortho",
            source: .tags,
            systems: [PlanSystem(id: "sys", name: "Ortho", chapters: [ch])],
            qbankModules: [PlanQBankModule(id: "qb1", title: "General Trauma", questionCount: 38)],
            customEdited: true
        )
        let rebuilt = [
            PlanSubject(
                id: "tags::Ortho",
                name: "Ortho",
                source: .tags,
                systems: [PlanSystem(id: "sys", name: "Ortho", chapters: [PlanChapter(id: "broken", name: "99 Broken Tag", tag: "99")])]
            )
        ]
        let merged = SyllabusBuilder.merge(existing: PlanSyllabus(subjects: [pinned]), rebuiltFromTags: rebuilt)
        #expect(merged.subjects.first?.chapters.map(\.name) == ["01 Bone Anatomy"])
        #expect(merged.subjects.first?.qbankModules.count == 1)
    }

    @Test func paceMathUsesIndependentQBankQuestionCount() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let mod1 = PlanQBankModule(id: "m1", title: "Endocrine 1", questionCount: 40)
        let mod2 = PlanQBankModule(id: "m2", title: "Endocrine 2", questionCount: 20)
        let subject = PlanSubject(
            id: "med",
            name: "Medicine",
            source: .tags,
            systems: [PlanSystem(id: "endo", name: "Endocrine", chapters: [PlanChapter(id: "c1", name: "01 Pituitary")])],
            qbankModules: [mod1, mod2]
        )
        var progress = PlanProgress()
        progress[qbankModule: mod2.id] = QBankModuleProgress(completedAt: now, result: QBankResult(correct: 17, total: 20), updatedAt: now)

        let tally = PlanMath.qbankTally(for: subject, progress: progress)
        #expect(tally.usesIndependentModules == true)
        #expect(tally.modulesDone == 1)
        #expect(tally.modulesTotal == 2)
        #expect(tally.questionsDone == 20)
        #expect(tally.questionsTotal == 60)

        let workload = PlanMath.remainingQBankWorkload(
            in: PlanState(settings: PlanSettings(), syllabus: PlanSyllabus(subjects: [subject]), progress: progress),
            minutesPerChapter: 25
        )
        #expect(workload.units == 1)
        #expect(workload.minutes == 50) // 40 * 1.25 = 50 min
    }
}
