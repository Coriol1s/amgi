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

    @Test func medicalTitleCaseFormatsTopicsInDiseasesOfRenalSystemStyle() {
        #expect(SyllabusBuilder.medicalTitleCase("diseases of renal system") == "Diseases of Renal System")
        #expect(SyllabusBuilder.medicalTitleCase("01 cardiac cycle and ECG") == "01 Cardiac Cycle and ECG")
        #expect(SyllabusBuilder.medicalTitleCase("acute MI in SLE") == "Acute MI in SLE")
        #expect(SyllabusBuilder.medicalTitleCase("type II diabetes mellitus") == "Type II Diabetes Mellitus")
        #expect(SyllabusBuilder.medicalTitleCase("syndromes of pituitary") == "Syndromes of Pituitary")
    }

    @Test func extractEntriesIgnoresThumbnailTextAndRepairsConsensusAndNumberOutlier() {
        let frame1: [LectureOCRLine] = [
            LectureOCRLine(text: "ENDOCRINE SYSTEM", minX: 0.28, minY: 0.14, maxX: 0.56, maxY: 0.16),
            // Left gutter number + thumbnail-strip noise that must be dropped
            LectureOCRLine(text: "52", minX: 0.05, minY: 0.24, maxX: 0.08, maxY: 0.26),
            LectureOCRLine(text: "00", minX: 0.14, minY: 0.22, maxX: 0.21, maxY: 0.24),
            LectureOCRLine(text: "STOOL", minX: 0.13, minY: 0.25, maxX: 0.23, maxY: 0.27),
            LectureOCRLine(text: "Evaluation or Pituitary Function", minX: 0.29, minY: 0.22, maxX: 0.78, maxY: 0.24),
            LectureOCRLine(text: "4.5 | 18 MCQs", minX: 0.29, minY: 0.25, maxX: 0.45, maxY: 0.27),
        ]
        // Scrolled frame (no system header visible) with consensus spelling & outlier number 05 between 52 and 54
        let frame2: [LectureOCRLine] = [
            LectureOCRLine(text: "52", minX: 0.05, minY: 0.20, maxX: 0.08, maxY: 0.22),
            LectureOCRLine(text: "A Pro", minX: 0.13, minY: 0.21, maxX: 0.22, maxY: 0.23),
            LectureOCRLine(text: "Evaluation of Pituitary Function", minX: 0.29, minY: 0.18, maxX: 0.78, maxY: 0.20),
            LectureOCRLine(text: "4.5 | 18 MCQs", minX: 0.29, minY: 0.21, maxX: 0.45, maxY: 0.23),

            LectureOCRLine(text: "05", minX: 0.05, minY: 0.42, maxX: 0.08, maxY: 0.44),
            LectureOCRLine(text: "Oxytocin & Diabetes Insipidus", minX: 0.29, minY: 0.40, maxX: 0.75, maxY: 0.42),
            LectureOCRLine(text: "4.6 | 14 MCQs", minX: 0.29, minY: 0.43, maxX: 0.45, maxY: 0.45),

            LectureOCRLine(text: "54", minX: 0.05, minY: 0.64, maxX: 0.08, maxY: 0.66),
            LectureOCRLine(text: "Adrenal Cortex Disorders", minX: 0.29, minY: 0.62, maxX: 0.70, maxY: 0.64),
            LectureOCRLine(text: "4.4 | 22 MCQs", minX: 0.29, minY: 0.65, maxX: 0.45, maxY: 0.67),
        ]
        let frame3: [LectureOCRLine] = [
            LectureOCRLine(text: "52", minX: 0.05, minY: 0.18, maxX: 0.08, maxY: 0.20),
            LectureOCRLine(text: "Evaluation of Pituitary Function", minX: 0.29, minY: 0.16, maxX: 0.78, maxY: 0.18),
            LectureOCRLine(text: "4.5 | 18 MCQs", minX: 0.29, minY: 0.19, maxX: 0.45, maxY: 0.21),
        ]

        let e1 = QBankIndexExtractor.extractEntries(from: frame1, cropScrollingEdges: true)
        let e2 = QBankIndexExtractor.extractEntries(from: frame2, cropScrollingEdges: true)
        let e3 = QBankIndexExtractor.extractEntries(from: frame3, cropScrollingEdges: true)
        let merged = QBankIndexExtractor.mergeFrames([e1, e2, e3])

        #expect(merged.map(\.title) == [
            "Evaluation of Pituitary Function",
            "Oxytocin & Diabetes Insipidus",
            "Adrenal Cortex Disorders",
        ])
        #expect(merged.map(\.number) == [52, 53, 54])
        #expect(merged.allSatisfy { $0.systemName == "Endocrine System" })
    }

    @Test func extractSchemaAndSearchTermsParseMarrowSchemaScreen() throws {
        let lines: [LectureOCRLine] = [
            LectureOCRLine(text: "Medicine", minX: 0.15, minY: 0.12, maxX: 0.30, maxY: 0.14),
            LectureOCRLine(text: "Diseases of renal system", minX: 0.15, minY: 0.16, maxX: 0.68, maxY: 0.19),
            LectureOCRLine(text: "13/13 MCQs", minX: 0.15, minY: 0.22, maxX: 0.36, maxY: 0.24),
            LectureOCRLine(text: "You completed this module", minX: 0.15, minY: 0.26, maxX: 0.55, maxY: 0.28),
            LectureOCRLine(text: "SCHEMA NEW", minX: 0.15, minY: 0.34, maxX: 0.42, maxY: 0.36),
            LectureOCRLine(text: "1. Nephrotic syndrome", minX: 0.15, minY: 0.42, maxX: 0.65, maxY: 0.44),
            LectureOCRLine(text: "Minimal change disease / MCD 3/5 >", minX: 0.15, minY: 0.48, maxX: 0.72, maxY: 0.50),
            LectureOCRLine(text: "You solved 13 questions", minX: 0.15, minY: 0.88, maxX: 0.55, maxY: 0.90),
        ]

        let schema = try #require(QBankIndexExtractor.extractSchema(from: lines))
        #expect(schema.moduleTitle == "Diseases of Renal System")
        #expect(schema.subjectName == "Medicine")
        #expect(schema.questionCount == 13)
        #expect(schema.isCompleted == true)
        #expect(schema.schemaTopics == ["1. Nephrotic Syndrome", "Minimal Change Disease / MCD"])

        let merged = QBankIndexExtractor.mergeSchemas([schema, schema])
        #expect(merged.count == 1)

        let terms = QBankIndexExtractor.schemaSearchTerms(from: "Minimal Change Disease / MCD")
        #expect(terms.contains("Minimal Change Disease"))
        #expect(terms.contains("MCD"))
        #expect(QBankIndexExtractor.schemaSearchTerms(from: "Disorders").isEmpty)
    }

    @Test func matchSystemIDMapsQBankAliasesToSyllabusSystems() {
        let subject = PlanSubject(
            id: "med",
            name: "Medicine",
            source: .tags,
            systems: [
                PlanSystem(id: "sys-endo", name: "Endocrine System", chapters: []),
                PlanSystem(id: "sys-gi", name: "Gastroenterology", chapters: []),
                PlanSystem(id: "sys-renal", name: "Nephrology", chapters: []),
            ]
        )

        #expect(SyllabusBuilder.matchSystemID(forQBankSystemName: "Endocrinology", in: subject) == "sys-endo")
        #expect(SyllabusBuilder.matchSystemID(forQBankSystemName: "GIT", in: subject) == "sys-gi")
        #expect(SyllabusBuilder.matchSystemID(forQBankSystemName: "Renal System", in: subject) == "sys-renal")
    }

    @Test func planDayAndProgressSupportIndependentUnlinkedQBanks() throws {
        let cal = Calendar.current
        let now = cal.startOfDay(for: Date()).addingTimeInterval(10 * 3600)

        let ch1 = PlanChapter(id: "c1", name: "01 Pituitary Hormones")
        let ch2 = PlanChapter(id: "c2", name: "02 Thyroid Disorders")
        let sys = PlanSystem(id: "sys-endo", name: "Endocrine System", chapters: [ch1, ch2])

        let mod1 = PlanQBankModule(id: "m1", title: "Evaluation of Pituitary", systemName: "Endocrine System", systemID: "sys-endo", questionCount: 30)
        let mod2 = PlanQBankModule(id: "m2", title: "Posterior Pituitary", systemName: "Endocrine System", systemID: "sys-endo", questionCount: 20)
        let subject = PlanSubject(id: "med", name: "Medicine", source: .tags, systems: [sys], qbankModules: [mod1, mod2])

        var progress = PlanProgress()
        progress[ch1.id].set(.video, done: true, at: now)

        let state = PlanState(settings: PlanSettings(dailyQBankGoal: 1), syllabus: PlanSyllabus(subjects: [subject]), progress: progress)

        // With independent QBank modules present, per-chapter `.qbank` checkmarks are skipped.
        #expect(PlanMath.next(in: state)?.chapterID == ch2.id)
        #expect(PlanMath.next(in: state)?.kind == .video)

        let perSys = PlanMath.nextPerSystem(in: state) { _ in false }
        #expect(perSys.first?.usesIndependentQBank == true)
        #expect(perSys.first?.chapterID == ch2.id)

        // Plan Day suggests unlinked system QBank module(s) sized by questionCount * 1.25.
        let draft = PlanMath.planDayDraft(
            targetDay: now,
            state: state,
            tasks: PlanTaskList(),
            tags: SubjectTagList(),
            cardsDue: 0,
            now: now,
            calendar: cal
        )
        let qbankDraft = try #require(draft.first(where: { $0.qbankModuleID == "m1" }))
        #expect(qbankDraft.durationMinutes == 38) // round(30 * 1.25) = 38
        #expect(qbankDraft.systemID == "sys-endo")

        // Completing an independent QBank module updates today count, active days, and subject fraction.
        let initialFrac = PlanMath.subjectFraction(subject, progress: progress)
        progress[qbankModule: "m1"] = QBankModuleProgress(completedAt: now, result: QBankResult(correct: 25, total: 30), updatedAt: now)
        let updatedFrac = PlanMath.subjectFraction(subject, progress: progress)

        #expect(PlanMath.today(progress, now: now, calendar: cal).qbanks == 1)
        #expect(PlanMath.activeDays(progress, calendar: cal).contains(cal.startOfDay(for: now)))
        #expect(updatedFrac > initialFrac)
        #expect(PlanMath.overallFraction(in: PlanState(settings: PlanSettings(), syllabus: PlanSyllabus(subjects: [subject]), progress: progress)) == updatedFrac)
    }

    @Test func classifyScreenSeparatesListSchemaAndTransitions() {
        let listFrame: [LectureOCRLine] = [
            LectureOCRLine(text: "Medicine", minX: 0.45, minY: 0.05, maxX: 0.55, maxY: 0.08),
            LectureOCRLine(text: "All  Paused  Completed  Unattempted", minX: 0.20, minY: 0.12, maxX: 0.72, maxY: 0.15),
            LectureOCRLine(text: "1", minX: 0.18, minY: 0.25, maxX: 0.20, maxY: 0.27),
            LectureOCRLine(text: "Hypertension", minX: 0.30, minY: 0.23, maxX: 0.56, maxY: 0.25),
            LectureOCRLine(text: "4.6 | 15 MCQs", minX: 0.30, minY: 0.26, maxX: 0.45, maxY: 0.28),
        ]
        #expect(QBankIndexExtractor.classifyScreen(from: listFrame) == .moduleList)

        let schemaFrame: [LectureOCRLine] = [
            LectureOCRLine(text: "Evaluation of Diarrhea", minX: 0.35, minY: 0.06, maxX: 0.65, maxY: 0.08),
            LectureOCRLine(text: "SCHEMA NEW", minX: 0.14, minY: 0.32, maxX: 0.32, maxY: 0.35),
            LectureOCRLine(text: "Osmotic vs secretory diarrhea 3/5 >", minX: 0.14, minY: 0.42, maxX: 0.85, maxY: 0.44),
        ]
        #expect(QBankIndexExtractor.classifyScreen(from: schemaFrame) == .schemaDetail)

        let splitTransition = listFrame + schemaFrame
        #expect(QBankIndexExtractor.classifyScreen(from: splitTransition) == .transitionOrIgnored)

        let slidSchema: [LectureOCRLine] = [
            LectureOCRLine(text: "SCHEMA NEW", minX: 0.48, minY: 0.32, maxX: 0.66, maxY: 0.35),
            LectureOCRLine(text: "Osmotic diarrhea 2/5 >", minX: 0.48, minY: 0.42, maxX: 0.90, maxY: 0.44),
        ]
        #expect(QBankIndexExtractor.classifyScreen(from: slidSchema) == .transitionOrIgnored)

        let slidList: [LectureOCRLine] = [
            LectureOCRLine(text: "All", minX: 0.02, minY: 0.12, maxX: 0.06, maxY: 0.15),
            LectureOCRLine(text: "Completed", minX: 0.08, minY: 0.12, maxX: 0.13, maxY: 0.15),
            LectureOCRLine(text: "Hypertension", minX: 0.03, minY: 0.23, maxX: 0.12, maxY: 0.25),
            LectureOCRLine(text: "4.6 | 15 MCQs", minX: 0.03, minY: 0.26, maxX: 0.12, maxY: 0.28),
        ]
        #expect(QBankIndexExtractor.classifyScreen(from: slidList) == .transitionOrIgnored)
    }

    @Test func extractEntriesHandlesGeneralFilterCroppingThumbnailsAndCompletionDate() {
        let lines: [LectureOCRLine] = [
            LectureOCRLine(text: "Medicine", minX: 0.44, minY: 0.05, maxX: 0.56, maxY: 0.08),
            LectureOCRLine(text: "All  Paused  Completed  Unattempted  Free", minX: 0.18, minY: 0.12, maxX: 0.78, maxY: 0.15),
            // Translucent sliver scrolled behind filter bar (must be cropped)
            LectureOCRLine(text: "Partially Hidden Title", minX: 0.30, minY: 0.145, maxX: 0.58, maxY: 0.16),
            // GENERAL section header
            LectureOCRLine(text: "GENERAL", minX: 0.18, minY: 0.18, maxX: 0.30, maxY: 0.20),
            // Card 1: paused/thumbnail badge inside left icon strip + 67% score + Completed on line
            LectureOCRLine(text: "1", minX: 0.18, minY: 0.24, maxX: 0.20, maxY: 0.26),
            LectureOCRLine(text: "PAUS", minX: 0.23, minY: 0.25, maxX: 0.27, maxY: 0.27),
            LectureOCRLine(text: "Febrile Neutropenia", minX: 0.30, minY: 0.23, maxX: 0.56, maxY: 0.25),
            LectureOCRLine(text: "4.5 | 15 MCQs · 67%", minX: 0.30, minY: 0.26, maxX: 0.52, maxY: 0.28),
            LectureOCRLine(text: "Completed on 05 Dec 2026", minX: 0.30, minY: 0.288, maxX: 0.56, maxY: 0.305),
            // Card 2 right below Card 1 (must NOT pull Card 1's date into its title)
            LectureOCRLine(text: "2", minX: 0.18, minY: 0.35, maxX: 0.20, maxY: 0.37),
            LectureOCRLine(text: "Fluid and Electrolyte", minX: 0.30, minY: 0.33, maxX: 0.55, maxY: 0.348),
            LectureOCRLine(text: "Imbalance", minX: 0.30, minY: 0.352, maxX: 0.44, maxY: 0.37),
            LectureOCRLine(text: "4.6 | 18 MCQs", minX: 0.30, minY: 0.38, maxX: 0.45, maxY: 0.40),
        ]

        let extracted = QBankIndexExtractor.extractEntries(from: lines, cropScrollingEdges: true)
        #expect(extracted.count == 2)
        #expect(extracted[0].number == 1)
        #expect(extracted[0].title == "Febrile Neutropenia")
        #expect(extracted[0].systemName == "General")
        #expect(extracted[0].questionCount == 15)
        #expect(extracted[0].solvedCount == 10)
        #expect(extracted[0].isCompleted == true)
        #expect(extracted[0].completedDateText == "Completed on 05 Dec 2026")

        #expect(extracted[1].number == 2)
        #expect(extracted[1].title == "Fluid and Electrolyte Imbalance")
        #expect(extracted[1].questionCount == 18)

        let schemaOnlyFrame: [LectureOCRLine] = [
            LectureOCRLine(text: "SCHEMA NEW", minX: 0.14, minY: 0.30, maxX: 0.34, maxY: 0.33),
            LectureOCRLine(text: "18 MCQs", minX: 0.14, minY: 0.20, maxX: 0.30, maxY: 0.22),
            LectureOCRLine(text: "Osmotic Diarrhea 4/5 >", minX: 0.14, minY: 0.42, maxX: 0.85, maxY: 0.44),
        ]
        #expect(QBankIndexExtractor.extractEntries(from: schemaOnlyFrame, cropScrollingEdges: true).isEmpty)
    }

    @Test func extractSchemaSupportsAssistiveTouchContinuationsMultiWordSubjectsAndReview() throws {
        // Scrolled continuation frame where AssistiveTouch completely occludes the top navTitle.
        let continuationLines: [LectureOCRLine] = [
            LectureOCRLine(text: "Clostridioides difficile colitis 3/4 >", minX: 0.14, minY: 0.20, maxX: 0.85, maxY: 0.22),
            LectureOCRLine(text: "Malabsorption workup 2/3 >", minX: 0.14, minY: 0.30, maxX: 0.85, maxY: 0.32),
            LectureOCRLine(text: "REVIEW", minX: 0.42, minY: 0.88, maxX: 0.58, maxY: 0.91),
        ]
        let contSchema = try #require(
            QBankIndexExtractor.extractSchema(
                from: continuationLines,
                activeModuleTitle: "Evaluation of Diarrhea",
                knownSubjectName: "Medicine"
            )
        )
        #expect(contSchema.moduleTitle == "Evaluation of Diarrhea")
        #expect(contSchema.isCompleted == true)
        #expect(contSchema.schemaTopics == ["Clostridioides Difficile Colitis", "Malabsorption Workup"])

        // Multi-word subject label + single-word module title + medical acronyms.
        let surgerySchemaLines: [LectureOCRLine] = [
            LectureOCRLine(text: "General Surgery", minX: 0.14, minY: 0.12, maxX: 0.38, maxY: 0.14),
            LectureOCRLine(text: "Lymphomas", minX: 0.14, minY: 0.16, maxX: 0.34, maxY: 0.19),
            LectureOCRLine(text: "14 MCQs", minX: 0.14, minY: 0.22, maxX: 0.30, maxY: 0.24),
            LectureOCRLine(text: "SCHEMA NEW", minX: 0.14, minY: 0.30, maxX: 0.34, maxY: 0.33),
            LectureOCRLine(text: "MALT lymphoma 2/3 >", minX: 0.14, minY: 0.42, maxX: 0.80, maxY: 0.44),
            LectureOCRLine(text: "ALL subtypes 1/2 >", minX: 0.14, minY: 0.50, maxX: 0.80, maxY: 0.52),
        ]
        let surgerySchema = try #require(
            QBankIndexExtractor.extractSchema(
                from: surgerySchemaLines,
                knownSubjectName: "Surgery"
            )
        )
        #expect(surgerySchema.subjectName == "General Surgery")
        #expect(surgerySchema.moduleTitle == "Lymphomas")
        #expect(surgerySchema.schemaTopics == ["MALT Lymphoma", "ALL Subtypes"])
    }

    @Test func medicalTitleCaseAcronymsAndCovidSystemMapping() {
        #expect(SyllabusBuilder.medicalTitleCase("covid 19 and wpw with avrt or avnrt") == "COVID 19 and WPW with AVRT or AVNRT")
        #expect(SyllabusBuilder.medicalTitleCase("malt lymphoma and hcm vs pad") == "MALT Lymphoma and HCM vs PAD")
        #expect(SyllabusBuilder.medicalTitleCase("pfts in osas and sah with gcs") == "PFTs in OSAS and SAH with GCS")
        #expect(SyllabusBuilder.medicalTitleCase("acute ALL in children") == "Acute ALL in Children")
        #expect(SyllabusBuilder.medicalTitleCase("allergic diseases of all organs") == "Allergic Diseases of All Organs")

        let subject = PlanSubject(
            id: "med",
            name: "Medicine",
            source: .tags,
            systems: [
                PlanSystem(id: "sys-id", name: "Infectious Diseases", chapters: []),
                PlanSystem(id: "sys-resp", name: "Respiratory System", chapters: []),
            ]
        )
        #expect(SyllabusBuilder.matchSystemID(forQBankSystemName: "COVID 19", in: subject) == "sys-id")
    }

    @Test func schemaSearchTermsAndLexicalScoringRankBestLectures() {
        let terms = QBankIndexExtractor.schemaSearchTerms(from: "WPW Syndrome (AVRT)")
        #expect(terms.contains("WPW Syndrome"))
        #expect(terms.contains("AVRT"))

        let subject = PlanSubject(
            id: "med",
            name: "Medicine",
            source: .tags,
            systems: [
                PlanSystem(
                    id: "sys-renal",
                    name: "Nephrology",
                    chapters: [
                        PlanChapter(id: "c-glom", name: "03 Glomerular Diseases & Nephrotic Syndrome"),
                        PlanChapter(id: "c-uti", name: "07 Urinary Tract Infection"),
                    ]
                ),
                PlanSystem(
                    id: "sys-cvs",
                    name: "Cardiology",
                    chapters: [
                        PlanChapter(id: "c-hf", name: "01 Heart Failure"),
                    ]
                ),
            ]
        )

        let scores = QBankIndexExtractor.scoreSchemaAgainstChapterTitles(
            moduleTitle: "Diseases of Renal System",
            schemaTopics: ["Minimal Change Disease", "Glomerular Basement Membrane", "Nephrotic Syndrome"],
            in: subject,
            preferredSystemID: "sys-renal"
        )
        #expect((scores["c-glom"] ?? 0) > (scores["c-uti"] ?? 0))
        #expect(scores["c-hf"] == nil || (scores["c-glom"] ?? 0) > (scores["c-hf"] ?? 0))
    }

    // MARK: - Regression: iPad screenshots IMG_0692–0696

    @Test func badgeLikeVilProIsNotASectionHeaderAndIsStrippedFromSavedModules() {
        #expect(QBankIndexExtractor.isNoiseSystemName("Vil Pro"))
        #expect(QBankIndexExtractor.isNoiseSystemName("Pause"))
        #expect(!QBankIndexExtractor.isNoiseSystemName("Rheumatology"))
        let mods = [
            PlanQBankModule(id: "a", number: 38, title: "Vasculitis Overview", systemName: "Rheumatology", questionCount: 10),
            PlanQBankModule(id: "b", number: 39, title: "Seronegative Spondylarthritides", systemName: "Vil Pro", questionCount: 12),
        ]
        let subject = PlanSubject(id: "med", name: "Medicine", source: .tags, qbankModules: mods)
        #expect(QBankIndexExtractor.suspiciousModuleCount(in: subject) == 1)
        var progress = PlanProgress()
        let result = QBankIndexExtractor.deduplicateModules(in: subject, progress: &progress)
        #expect(result.subject.qbankModules.allSatisfy { $0.systemName == "Rheumatology" })
    }

    @Test func schemaIgnoresPausedPillAndClippedLowercaseTitles() throws {
        let lines: [LectureOCRLine] = [
            LectureOCRLine(text: "Paused", minX: 0.15, minY: 0.11, maxX: 0.25, maxY: 0.13),
            LectureOCRLine(text: "Rheumatoid Arthritis", minX: 0.15, minY: 0.15, maxX: 0.60, maxY: 0.18),
            LectureOCRLine(text: "10/12 MCQs", minX: 0.15, minY: 0.22, maxX: 0.36, maxY: 0.24),
            LectureOCRLine(text: "SCHEMA NEW", minX: 0.15, minY: 0.34, maxX: 0.42, maxY: 0.36),
            LectureOCRLine(text: "Rheumatoid factor 2/3 >", minX: 0.15, minY: 0.42, maxX: 0.65, maxY: 0.44),
        ]
        let schema = try #require(QBankIndexExtractor.extractSchema(from: lines))
        #expect(schema.moduleTitle == "Rheumatoid Arthritis")

        let clipped: [LectureOCRLine] = [
            LectureOCRLine(text: "yperte", minX: 0.15, minY: 0.15, maxX: 0.40, maxY: 0.18),
            LectureOCRLine(text: "SCHEMA NEW", minX: 0.15, minY: 0.34, maxX: 0.42, maxY: 0.36),
            LectureOCRLine(text: "Essential hypertension 2/3 >", minX: 0.15, minY: 0.42, maxX: 0.65, maxY: 0.44),
        ]
        #expect(QBankIndexExtractor.extractSchema(from: clipped) == nil)
        #expect(QBankIndexExtractor.isClippedTitleFragment("Uillain-"))
        #expect(QBankIndexExtractor.isClippedTitleFragment("Pause"))
    }

    @Test func clippedSchemaFragmentsMatchFullModulesInsteadOfCreatingPhantoms() throws {
        let modules = [
            PlanQBankModule(id: "h", number: 110, title: "Hypertension", questionCount: 23),
            PlanQBankModule(id: "g", number: 112, title: "Guillain-Barre Syndrome", questionCount: 16),
        ]
        let s1 = ExtractedQBankSchema(moduleTitle: "Yperte", subjectName: nil, questionCount: 23, isCompleted: false, schemaTopics: ["A"])
        let s2 = ExtractedQBankSchema(moduleTitle: "Uillain-", subjectName: nil, questionCount: 16, isCompleted: false, schemaTopics: ["B"])
        #expect(QBankIndexExtractor.matchSchemaTargetIndex(for: s1, in: modules) == 0)
        #expect(QBankIndexExtractor.matchSchemaTargetIndex(for: s2, in: modules) == 1)

        let phantoms = [
            PlanQBankModule(id: "p1", title: "Yperte", questionCount: 23, schemaTopics: ["Essential Hypertension"]),
            PlanQBankModule(id: "p2", title: "Pause", questionCount: 29, schemaTopics: ["Junk"]),
        ]
        let subject = PlanSubject(id: "med", name: "Medicine", source: .tags, qbankModules: [modules[0]] + phantoms)
        var progress = PlanProgress()
        let out = QBankIndexExtractor.deduplicateModules(in: subject, progress: &progress).subject
        #expect(out.qbankModules.count == 1)
        #expect(out.qbankModules[0].schemaTopics.contains("Essential Hypertension"))
    }

    @Test func cyrillicOCRGarbageIsRejectedButLatinDiacriticsSurvive() {
        #expect(!QBankIndexExtractor.isPredominantlyLatin("Петоуис Апенна"))
        #expect(!QBankIndexExtractor.isPlausibleModuleTitle("Петоуис Апенна"))
        #expect(QBankIndexExtractor.isPredominantlyLatin("Sjögren's Syndrome"))
        #expect(QBankIndexExtractor.isPlausibleModuleTitle("Guillain-Barré Syndrome"))
        let subject = PlanSubject(
            id: "med", name: "Medicine", source: .tags,
            qbankModules: [PlanQBankModule(id: "x", number: 95, title: "Петоуис Апенна", questionCount: 23)]
        )
        #expect(QBankIndexExtractor.suspiciousModuleCount(in: subject) == 1)
    }

    @Test func boundaryFrameDoesNotStealPreviousSystemModule() {
        let f1 = [
            ExtractedQBankEntry(number: 98, title: "Haemoglobinopathies", questionCount: 20, systemName: "Hematology"),
            ExtractedQBankEntry(number: 99, title: "Blood Bank & Transfusion Medicine", questionCount: 14, systemName: "Hematology"),
            ExtractedQBankEntry(number: 100, title: "HIV / AIDS", questionCount: 13, systemName: "Infectious Diseases"),
        ]
        let f2 = [
            ExtractedQBankEntry(number: 99, title: "Blood Bank & Transfusion Medicine", questionCount: 14, systemName: nil),
            ExtractedQBankEntry(number: 100, title: "HIV / AIDS", questionCount: 13, systemName: "Infectious Diseases"),
        ]
        let merged = QBankIndexExtractor.mergeFrames([f1, f2, f2, f2])
        #expect(merged.first { $0.number == 99 }?.systemName == "Hematology")
        #expect(merged.first { $0.number == 100 }?.systemName == "Infectious Diseases")
    }

    @Test func midSlideSchemaHeadingIsTransition() {
        let lines: [LectureOCRLine] = [
            LectureOCRLine(text: "SCHEMA NEW", minX: 0.30, minY: 0.32, maxX: 0.50, maxY: 0.35),
            LectureOCRLine(text: "Topic one 2/3 >", minX: 0.30, minY: 0.40, maxX: 0.80, maxY: 0.42),
            LectureOCRLine(text: "Topic two 1/3 >", minX: 0.30, minY: 0.46, maxX: 0.80, maxY: 0.48),
        ]
        #expect(QBankIndexExtractor.classifyScreen(from: lines) == .transitionOrIgnored)
    }

    @Test func duplicateNumbersAndOrphanSystemsAreReconciled() {
        func e(_ n: Int?, _ title: String, _ sys: String) -> ExtractedQBankEntry {
            ExtractedQBankEntry(number: n, title: title, questionCount: 10, systemName: sys)
        }
        let frame = [
            e(38, "Vasculitis Overview", "Rheumatology"),
            e(39, "Seronegative Spondylarthritides", "Nephrology"),
            e(40, "Gout And Crystal Arthropathies", "Rheumatology"),
        ]
        let merged = QBankIndexExtractor.mergeFrames([frame, frame])
        #expect(merged.count == 3)
        #expect(merged.allSatisfy { $0.systemName == "Rheumatology" })

        var systems: [String?] = ["A", "A", "B", "A", "C", "C", "C", "C"]
        QBankIndexExtractor.smoothSystemRuns(&systems)
        #expect(systems == ["A", "A", "A", "A", "C", "C", "C", "C"])

        let subject = PlanSubject(
            id: "m", name: "M", source: .tags,
            qbankModules: [
                PlanQBankModule(id: "x", number: 12, title: "Heart Failure", questionCount: 20, schemaTopics: ["a"]),
                PlanQBankModule(id: "y", number: 12, title: "Totally Different Words", questionCount: 20),
            ]
        )
        var progress = PlanProgress()
        #expect(QBankIndexExtractor.deduplicateModules(in: subject, progress: &progress).subject.qbankModules.count == 1)
    }

    // MARK: - Option 1: Structured Markdown/JSON + General System Preservation + Acid-Base Matching

    @Test func markdownAndJSONImportPreserveGeneralSystemAndAttachSchemaTopics() {
        let markdown = """
        # General

        Clinical examination - 20 MCQs
        - Cardiac Murmurs
        - Cirrhosis
        - Pulse

        Acid-Base Disorders - 25 MCQs
        - Acidosis: Metabolic & Respiratory
        - Alkalosis: Metabolic & Respiratory
        - Anion Gap

        # Endocrine System

        General Principles of Endocrinology - 13 MCQs
        - Adrenaline / Epinephrine
        - Prolactin
        """

        let parsed = QBankIndexExtractor.parseTextList(markdown)
        #expect(parsed.count == 3)
        #expect(parsed[0].number == 1)
        #expect(parsed[0].title == "Clinical Examination")
        #expect(parsed[0].systemName == "General")
        #expect(parsed[0].questionCount == 20)
        #expect(parsed[0].schemaTopics == ["Cardiac Murmurs", "Cirrhosis", "Pulse"])

        #expect(parsed[1].number == 2)
        #expect(parsed[1].title == "Acid-Base Disorders")
        #expect(parsed[1].systemName == "General")
        #expect(parsed[1].questionCount == 25)
        #expect(parsed[1].schemaTopics.count == 3)

        #expect(parsed[2].number == 3)
        #expect(parsed[2].title == "General Principles of Endocrinology")
        #expect(parsed[2].systemName == "Endocrine System")
        #expect(parsed[2].questionCount == 13)
        #expect(parsed[2].schemaTopics == ["Adrenaline / Epinephrine", "Prolactin"])

        // Export to Markdown and JSON and re-parse losslessly.
        let asModels = parsed.map { entry in
            PlanQBankModule(
                number: entry.number,
                title: entry.title,
                systemName: entry.systemName,
                questionCount: entry.questionCount,
                schemaTopics: entry.schemaTopics
            )
        }
        let exportedMD = QBankIndexExtractor.exportMarkdown(for: asModels)
        let roundTripMD = QBankIndexExtractor.parseTextList(exportedMD)
        #expect(roundTripMD.count == 3)
        #expect(roundTripMD.map(\.title) == parsed.map(\.title))
        #expect(roundTripMD.map(\.systemName) == parsed.map(\.systemName))
        #expect(roundTripMD.map(\.schemaTopics) == parsed.map(\.schemaTopics))

        let exportedJSON = QBankIndexExtractor.exportJSON(for: asModels)
        let roundTripJSON = QBankIndexExtractor.parseTextList(exportedJSON)
        #expect(roundTripJSON.count == 3)
        #expect(roundTripJSON.map(\.title) == parsed.map(\.title))
        #expect(roundTripJSON.map(\.systemName) == parsed.map(\.systemName))
        #expect(roundTripJSON.map(\.schemaTopics) == parsed.map(\.schemaTopics))
    }

    @Test func mergeFramesAndSuspiciousCheckPreserveGeneralSystem() {
        let f1 = [
            ExtractedQBankEntry(number: 1, title: "Clinical Examination", questionCount: 20, systemName: "General"),
            ExtractedQBankEntry(number: 2, title: "Acid-Base Disorders", questionCount: 25, systemName: "General"),
        ]
        let f2 = [
            ExtractedQBankEntry(number: 3, title: "General Principles of Endocrinology", questionCount: 13, systemName: "Endocrine System"),
        ]
        let merged = QBankIndexExtractor.mergeFrames([f1, f1, f2, f2])
        #expect(merged.count == 3)
        #expect(merged[0].systemName == "General")
        #expect(merged[1].systemName == "General")
        #expect(merged[2].systemName == "Endocrine System")

        let subject = PlanSubject(
            id: "med",
            name: "Medicine",
            source: .tags,
            qbankModules: [
                PlanQBankModule(number: 1, title: "Clinical Examination", systemName: "General", questionCount: 20),
                PlanQBankModule(number: 2, title: "Acid-Base Disorders", systemName: "General", questionCount: 25),
            ]
        )
        #expect(QBankIndexExtractor.suspiciousModuleCount(in: subject) == 0)
    }

    @Test func schemaTermsExpandColonModifiersAndTitleResolutionMapsAcidBase() {
        let acidosisTerms = QBankIndexExtractor.schemaSearchTerms(from: "Acidosis: Metabolic & Respiratory")
        #expect(acidosisTerms.contains("Acidosis"))
        #expect(acidosisTerms.contains("Metabolic Acidosis"))
        #expect(acidosisTerms.contains("Respiratory Acidosis"))
        #expect(!acidosisTerms.contains("Respiratory"))
        #expect(!acidosisTerms.contains("Acidosis Metabolic"))

        let abgTerms = QBankIndexExtractor.schemaSearchTerms(from: "Arterial Blood Gas / ABG Analysis")
        #expect(abgTerms.contains("Arterial Blood Gas"))
        #expect(abgTerms.contains("ABG"))

        let subject = PlanSubject(
            id: "med",
            name: "Medicine",
            source: .tags,
            systems: [
                PlanSystem(
                    id: "sys-acid",
                    name: "Acid Base Regulation",
                    chapters: [
                        PlanChapter(id: "c-ab1", name: "01 Metabolic Acidosis & Alkalosis"),
                        PlanChapter(id: "c-ab2", name: "02 Respiratory Acidosis & Alkalosis"),
                        PlanChapter(id: "c-ab3", name: "03 Anion Gap & ABG Interpretation"),
                    ]
                ),
                PlanSystem(
                    id: "sys-resp",
                    name: "Respiratory Medicine",
                    chapters: [
                        PlanChapter(id: "c-asthma", name: "01 Bronchial Asthma"),
                    ]
                ),
                PlanSystem(
                    id: "sys-renal",
                    name: "Nephrology",
                    chapters: [
                        PlanChapter(id: "c-ns", name: "03 Nephrotic Syndrome"),
                    ]
                ),
                PlanSystem(
                    id: "sys-cvs",
                    name: "Cardiology",
                    chapters: [
                        PlanChapter(id: "c-htn", name: "01 Hypertension"),
                    ]
                ),
            ]
        )

        #expect(
            SyllabusBuilder.matchSystemID(forModuleTitle: "Acid-Base Disorders", qbankSystemName: "General", in: subject) == "sys-acid"
        )
        #expect(
            SyllabusBuilder.matchSystemID(forModuleTitle: "Clinical Examination", qbankSystemName: "General", in: subject) != "sys-acid"
        )
        #expect(
            SyllabusBuilder.matchSystemID(forModuleTitle: "Pulmonary Hypertension", qbankSystemName: "Cardiovascular System", in: subject) == "sys-cvs"
        )

        let scores = QBankIndexExtractor.scoreSchemaAgainstChapterTitles(
            moduleTitle: "Acid-Base Disorders",
            schemaTopics: [
                "Acidosis: Metabolic & Respiratory",
                "Alkalosis: Metabolic & Respiratory",
                "Anion Gap",
                "Arterial Blood Gas / ABG Analysis",
                "Asthma - Pathophysiology & Clinical Features",
                "Nephrotic Syndrome",
                "Physiological Buffers",
                "Renal Tubular Acidosis / RTA",
            ],
            in: subject,
            preferredSystemID: "sys-acid"
        )
        #expect((scores["c-ab1"] ?? 0) > (scores["c-asthma"] ?? 0))
        #expect((scores["c-ab2"] ?? 0) > (scores["c-asthma"] ?? 0))
        #expect((scores["c-ab3"] ?? 0) > (scores["c-ns"] ?? 0))
    }
}
