//
//  CollectionStoreTests.swift
//  AppSharedTests
//
//  Created by Vladimir Gusev on 11.07.2026.
//

import Testing
import Foundation
import Dependencies
import AnkiKit
import AnkiClients
import AppCore
@testable import AppShared

/// Thread-safe fetch counter for asserting coalescing.
private final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _count = 0
    var count: Int { lock.withLock { _count } }
    func bump() { lock.withLock { _count += 1 } }
}

private let sampleTree = [
    DeckTreeNode(
        id: DeckID(1), name: "Korean", fullName: "Korean",
        counts: DeckCounts(newCount: 1, learnCount: 2, reviewCount: 3),
        isFiltered: false, children: []
    )
]

@Suite("CollectionStore")
struct CollectionStoreTests {

    @Test @MainActor
    func concurrentReadersShareOneFetch() async throws {
        let counter = CallCounter()
        try await withDependencies {
            $0.deckClient.fetchTree = {
                counter.bump()
                try await Task.sleep(for: .milliseconds(50))
                return sampleTree
            }
        } operation: {
            let store = CollectionStore()
            async let a = store.tree()
            async let b = store.tree()
            let (treeA, treeB) = try await (a, b)
            #expect(treeA.count == 1)
            #expect(treeB.count == 1)
            #expect(counter.count == 1)
        }
    }

    @Test @MainActor
    func cachedTreeIsReusedUntilInvalidated() async throws {
        let counter = CallCounter()
        try await withDependencies {
            $0.deckClient.fetchTree = {
                counter.bump()
                return sampleTree
            }
        } operation: {
            let store = CollectionStore()
            _ = try await store.tree()
            _ = try await store.tree()
            #expect(counter.count == 1)

            store.apply(CollectionChanges(deck: true))
            _ = try await store.tree()
            #expect(counter.count == 2)
        }
    }

    @Test @MainActor
    func irrelevantChangesDoNotInvalidate() async throws {
        try await withDependencies {
            $0.deckClient.fetchTree = { sampleTree }
        } operation: {
            let store = CollectionStore()
            _ = try await store.tree()
            let before = store.generation
            store.apply(CollectionChanges(tag: true, notetype: true))
            #expect(store.generation == before)
        }
    }

    @Test @MainActor
    func invalidateAllBumpsGeneration() async throws {
        await withDependencies {
            $0.deckClient.fetchTree = { sampleTree }
        } operation: {
            let store = CollectionStore()
            let before = store.generation
            store.invalidateAll()
            #expect(store.generation == before + 1)
        }
    }
}

@Suite("PlanRepositorySchemaMatching")
struct PlanRepositorySchemaMatchingTests {
    @Test func acidBaseLinksAllThreeAcidBaseLecturesAndBlocksRespiratoryOutlier() async {
        let ab1 = PlanChapter(id: "ab1", name: "01 Metabolic Acidosis & Alkalosis", tag: "Marrow_ED8::Medicine::Acid_Base_Regulation::01_Metabolic")
        let ab2 = PlanChapter(id: "ab2", name: "02 Respiratory Acidosis & Alkalosis", tag: "Marrow_ED8::Medicine::Acid_Base_Regulation::02_Respiratory")
        let ab3 = PlanChapter(id: "ab3", name: "03 Anion Gap & ABG Analysis", tag: "Marrow_ED8::Medicine::Acid_Base_Regulation::03_ABG")
        let resp = PlanChapter(id: "resp1", name: "01 Bronchial Asthma", tag: "Marrow_ED8::Medicine::Respiratory_Medicine::01_Asthma")
        let renal = PlanChapter(id: "renal1", name: "03 Nephrotic Syndrome", tag: "Marrow_ED8::Medicine::Nephrology::03_Nephrotic")

        let subject = PlanSubject(
            id: "med",
            name: "Medicine",
            source: .tags,
            systems: [
                PlanSystem(id: "sys-acid", name: "Acid Base Regulation", chapters: [ab1, ab2, ab3]),
                PlanSystem(id: "sys-resp", name: "Respiratory Medicine", chapters: [resp]),
                PlanSystem(id: "sys-renal", name: "Nephrology", chapters: [renal]),
            ]
        )

        let acidModule = PlanQBankModule(
            id: "mod-acid",
            number: 2,
            title: "Acid-Base Disorders",
            systemName: "General",
            questionCount: 25,
            schemaTopics: [
                "Acidosis: Metabolic & Respiratory",
                "Alkalosis: Metabolic & Respiratory",
                "Anion Gap",
                "Arterial Blood Gas / ABG Analysis",
                "Asthma - Pathophysiology & Clinical Features",
                "Nephrotic Syndrome",
                "Physiological Buffers",
                "Renal Tubular Acidosis / RTA",
            ]
        )

        let ab1Notes = (101...110).map { NoteID(Int64($0)) }
        let ab2Notes = (201...210).map { NoteID(Int64($0)) }
        let ab3Notes = (301...310).map { NoteID(Int64($0)) }
        let respNotes = (401...460).map { NoteID(Int64($0)) }
        let renalNotes = (501...530).map { NoteID(Int64($0)) }

        let matches = await withDependencies {
            $0.planDataClient.searchNoteIDsBatch = { queries in
                queries.map { q in
                    if q.contains("01_Metabolic") { return ab1Notes }
                    if q.contains("02_Respiratory") { return ab2Notes }
                    if q.contains("03_ABG") { return ab3Notes }
                    if q.contains("01_Asthma") { return respNotes }
                    if q.contains("03_Nephrotic") { return renalNotes }
                    if q.contains("Metabolic Acidosis") || q.contains("Metabolic Alkalosis") { return Array(ab1Notes.prefix(6)) }
                    if q.contains("Respiratory Acidosis") || q.contains("Respiratory Alkalosis") { return Array(ab2Notes.prefix(6)) }
                    if q.contains("Anion Gap") || q.contains("\"ABG\"") { return Array(ab3Notes.prefix(6)) }
                    if q.contains("Buffers") { return Array(ab1Notes.prefix(2) + ab2Notes.prefix(2) + ab3Notes.prefix(2)) }
                    if q.contains("Acid-Base") { return Array(ab1Notes.prefix(3) + ab2Notes.prefix(3) + ab3Notes.prefix(3)) }
                    if q.contains("Asthma") { return respNotes }
                    if q.contains("Nephrotic Syndrome") { return renalNotes }
                    return []
                }
            }
        } operation: {
            await PlanRepository.matchQBankSchemasToChapters(modules: [acidModule], in: subject)
        }

        let linked = Set(matches[acidModule.id] ?? [])
        #expect(linked == Set([ab1.id, ab2.id, ab3.id]))
        #expect(!linked.contains(resp.id))
        #expect(!linked.contains(renal.id))
    }

    @Test func upToFourSameSystemLecturesLinkAndCrossSystemIsBlocked() async {
        let c1 = PlanChapter(id: "c1", name: "01 Aortic Stenosis", tag: "Marrow_ED8::Medicine::Cardiology::01_AS")
        let c2 = PlanChapter(id: "c2", name: "02 Aortic Regurgitation", tag: "Marrow_ED8::Medicine::Cardiology::02_AR")
        let c3 = PlanChapter(id: "c3", name: "03 Mitral Stenosis", tag: "Marrow_ED8::Medicine::Cardiology::03_MS")
        let c4 = PlanChapter(id: "c4", name: "04 Mitral Regurgitation", tag: "Marrow_ED8::Medicine::Cardiology::04_MR")
        let r1 = PlanChapter(id: "r1", name: "01 Rheumatic Fever", tag: "Marrow_ED8::Medicine::Rheumatology::01_RF")

        let subject = PlanSubject(
            id: "med",
            name: "Medicine",
            source: .tags,
            systems: [
                PlanSystem(id: "sys-cvs", name: "Cardiology", chapters: [c1, c2, c3, c4]),
                PlanSystem(id: "sys-rheum", name: "Rheumatology", chapters: [r1]),
            ]
        )

        let vhdModule = PlanQBankModule(
            id: "mod-vhd",
            number: 50,
            title: "Valvular Heart Diseases",
            systemName: "Cardiovascular System",
            questionCount: 23,
            schemaTopics: [
                "Aortic Stenosis / AS",
                "Aortic Regurgitation / AR",
                "Mitral Stenosis / MS",
                "Mitral Regurgitation / MR",
                "Rheumatic Fever",
            ]
        )

        let matches = await withDependencies {
            $0.planDataClient.searchNoteIDsBatch = { queries in
                queries.map { q in
                    if q.contains("01_AS") || q.contains("Aortic Stenosis") { return [NoteID(1), NoteID(2), NoteID(3), NoteID(4)] }
                    if q.contains("02_AR") || q.contains("Aortic Regurgitation") { return [NoteID(11), NoteID(12), NoteID(13), NoteID(14)] }
                    if q.contains("03_MS") || q.contains("Mitral Stenosis") { return [NoteID(21), NoteID(22), NoteID(23), NoteID(24)] }
                    if q.contains("04_MR") || q.contains("Mitral Regurgitation") { return [NoteID(31), NoteID(32), NoteID(33), NoteID(34)] }
                    if q.contains("01_RF") || q.contains("Rheumatic Fever") { return (41...70).map { NoteID(Int64($0)) } }
                    return []
                }
            }
        } operation: {
            await PlanRepository.matchQBankSchemasToChapters(modules: [vhdModule], in: subject)
        }

        let linked = Set(matches[vhdModule.id] ?? [])
        #expect(linked == Set([c1.id, c2.id, c3.id, c4.id]))
        #expect(!linked.contains(r1.id))
    }
}
