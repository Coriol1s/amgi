//
//  PlanModel.swift
//  PlanFeature
//

import AppCore
import AppShared
import AnkiKit
import Dependencies
import Foundation
import Observation
import OSLog
import SwiftUI

/// One due deck row on the Plan tab.
struct PlanDueDeck: Identifiable, Equatable {
    var id: DeckID
    var name: String
    var due: Int
}

/// Cards due across the collection, as the old Study tab showed them.
struct PlanCardsSummary: Equatable {
    var total: Int = 0
    var newCount: Int = 0
    var learnCount: Int = 0
    var reviewCount: Int = 0
    var reviewedToday: Int = 0
    /// The top-level deck with the most due cards: what Begin Session opens.
    var sessionDeck: DeckID?
    var dueDecks: [PlanDueDeck] = []
}

@Observable
@MainActor
final class PlanModel {
    var state = PlanState()
    var loaded = false
    var errorMessage: String?
    var cards = PlanCardsSummary()
    /// Card counts per chapter id, filled lazily as subjects are opened.
    var chapterCards: [String: PlanRepository.CardCounts] = [:]
    /// Card counts per subject id.
    var subjectCards: [String: PlanRepository.CardCounts] = [:]

    @ObservationIgnored @Dependency(\.collectionStore) private var store

    // MARK: Derived

    var tally: PlanTally { PlanMath.tally(state.syllabus.allChapters, progress: state.progress) }
    var pace: PlanPace { PlanMath.pace(state) }
    var next: PlanNextItem? { PlanMath.next(in: state) }
    var nextVideo: PlanNextItem? { PlanMath.next(in: state, preferring: .video) }
    var today: (videos: Int, qbanks: Int) { PlanMath.today(state.progress) }
    var daysLeft: Int? { PlanMath.daysUntilExam(state.settings) }
    var streak: Int {
        PlanMath.streak(activeDays: PlanMath.activeDays(state.progress).union(PlanRepository.reviewActiveDays()))
    }
    var needsSetup: Bool { loaded && state.settings.examDate == nil }

    func progress(_ chapterID: String) -> ChapterProgress { state.progress[chapterID] }

    // MARK: Loading

    func load() async {
        do {
            var loadedState = try await PlanRepository.load()
            loadedState.syllabus = try await PlanRepository.refreshSyllabusFromTags(loadedState.syllabus)
            state = loadedState
            loaded = true
            errorMessage = nil
        } catch {
            Log.plan.error("Plan load failed: \(error)")
            errorMessage = "Couldn't load your plan. Pull down to try again."
            loaded = true
        }
        await loadCards()
        PlanRepository.writeWidgetSnapshot(state, cardsDue: cards.total)
    }

    private func loadCards() async {
        guard let tree = try? await store.tree() else { return }
        var summary = PlanCardsSummary()
        summary.total = tree.reduce(0) { $0 + $1.counts.total }
        summary.newCount = tree.reduce(0) { $0 + $1.counts.newCount }
        summary.learnCount = tree.reduce(0) { $0 + $1.counts.learnCount }
        summary.reviewCount = tree.reduce(0) { $0 + $1.counts.reviewCount }
        summary.sessionDeck = tree.filter { $0.counts.total > 0 }.max { $0.counts.total < $1.counts.total }?.id
        summary.reviewedToday = WidgetSnapshotStore.read(deckId: 0)?.reviewedToday ?? 0

        // Leaf decks with cards due, most first.
        func leaves(_ nodes: [DeckTreeNode]) -> [DeckTreeNode] {
            nodes.flatMap { $0.children.isEmpty ? [$0] : leaves($0.children) }
        }
        summary.dueDecks = leaves(tree)
            .filter { $0.counts.total > 0 }
            .sorted { $0.counts.total > $1.counts.total }
            .prefix(5)
            .map { PlanDueDeck(id: $0.id, name: $0.name, due: $0.counts.total) }
        cards = summary
    }

    func loadCardCounts(for subject: PlanSubject) async {
        if let query = subject.cardQuery, subjectCards[subject.id] == nil {
            subjectCards[subject.id] = await PlanRepository.cardCounts(forTagQuery: query)
        }
        for chapter in subject.chapters where chapterCards[chapter.id] == nil {
            guard let query = PlanRepository.tagQuery(for: chapter) else { continue }
            if let counts = await PlanRepository.cardCounts(forTagQuery: query) {
                chapterCards[chapter.id] = counts
            }
        }
    }

    // MARK: Editing

    func toggle(_ kind: PlanItemKind, chapterID: String) async {
        let done = !state.progress[chapterID].isDone(kind)
        await set(kind, chapterID: chapterID, done: done, result: nil)
    }

    func set(_ kind: PlanItemKind, chapterID: String, done: Bool, result: QBankResult?) async {
        // Update the screen first, then persist.
        var p = state.progress[chapterID]
        p.set(kind, done: done)
        if kind == .qbank, done { p.qbankResult = result }
        state.progress[chapterID] = p
        do {
            state.progress = try await PlanRepository.setDone(kind, chapterID: chapterID, done: done, result: result)
        } catch {
            Log.plan.error("Saving progress failed: \(error)")
            errorMessage = "Couldn't save that change."
        }
        PlanRepository.writeWidgetSnapshot(state, cardsDue: cards.total)
    }

    func saveSettings(_ settings: PlanSettings) async {
        state.settings = settings
        do {
            try await PlanRepository.saveSettings(settings)
        } catch {
            errorMessage = "Couldn't save settings."
        }
        PlanRepository.writeWidgetSnapshot(state, cardsDue: cards.total)
    }

    func addSubject(_ subject: PlanSubject) async {
        state.syllabus.subjects.append(subject)
        await saveSyllabus()
    }

    func removeSubject(id: String) async {
        state.syllabus.subjects.removeAll { $0.id == id }
        await saveSyllabus()
    }

    func moveSubjects(from source: IndexSet, to destination: Int) async {
        state.syllabus.subjects.move(fromOffsets: source, toOffset: destination)
        await saveSyllabus()
    }

    private func saveSyllabus() async {
        do {
            try await PlanRepository.saveSyllabus(state.syllabus)
        } catch {
            errorMessage = "Couldn't save the syllabus."
        }
        PlanRepository.writeWidgetSnapshot(state, cardsDue: cards.total)
    }
}
