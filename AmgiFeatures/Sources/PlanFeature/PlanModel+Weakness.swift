//
//  PlanModel+Weakness.swift
//  PlanFeature
//
//  Works out weak chapters from flashcard performance and QBank scores
//  (QBank alone for chapters without cards), and builds filtered
//  decks of a chapter's or system's weak cards.
//

import AnkiClients
import AnkiKit
import AppCore
import AppShared
import Dependencies
import Foundation
import OSLog

struct WeakItem: Identifiable {
    var id: String
    var chapter: PlanChapter
    var systemName: String
    var subjectName: String
    var weakness: ChapterWeakness
}

extension PlanModel {
    /// Chapters with enough data, weakest first.
    var weakChapters: [WeakItem] {
        var items: [WeakItem] = []
        for subject in state.syllabus.subjects {
            for system in subject.systems {
                for chapter in system.chapters {
                    // The QBank score is read live: it may be newer than the
                    // last flashcard count, and chapters without cards have
                    // only this.
                    let qbank = state.progress[chapter.id].qbankResult
                    var w = weakness[chapter.id]
                        ?? ChapterWeakness(seen: 0, reviewed30: 0, failed30: 0, forgotten: 0, trouble: 0, qbank: nil)
                    w.qbank = qbank
                    guard w.level != .notEnoughData else { continue }
                    items.append(WeakItem(id: chapter.id, chapter: chapter, systemName: system.name, subjectName: subject.name, weakness: w))
                }
            }
        }
        return items.sorted { $0.weakness.score > $1.weakness.score }
    }

    /// Recounts every tag-backed chapter. Takes a few seconds on a big deck.
    func computeWeakness() async {
        guard weaknessProgress == nil else { return }
        @Dependency(\.planDataClient) var client
        let chapters = state.syllabus.allChapters.filter { $0.tag != nil }
        guard !chapters.isEmpty else { return }
        weaknessProgress = 0
        var results: [String: ChapterWeakness] = [:]
        for (index, chapter) in chapters.enumerated() {
            guard let tag = chapter.tag else { continue }
            func count(_ query: String) async -> Int {
                (try? await client.countCards(query)) ?? 0
            }
            let seen = await count(WeaknessQueries.seen(tag))
            let qbank = state.progress[chapter.id].qbankResult
            if seen == 0 {
                results[chapter.id] = ChapterWeakness(seen: 0, reviewed30: 0, failed30: 0, forgotten: 0, trouble: 0, qbank: qbank)
            } else {
                let reviewed = await count(WeaknessQueries.reviewed30(tag))
                var failed = 0
                if reviewed > 0 { failed = await count(WeaknessQueries.failed30(tag)) }
                let forgotten = await count(WeaknessQueries.forgotten(tag))
                let trouble = await count(WeaknessQueries.trouble(tag))
                results[chapter.id] = ChapterWeakness(seen: seen, reviewed30: reviewed, failed30: failed, forgotten: forgotten, trouble: trouble, qbank: qbank)
            }
            weaknessProgress = Double(index + 1) / Double(chapters.count)
        }
        weakness = results
        WeaknessCache.save(results)
        weaknessProgress = nil
    }

    /// Builds (or refreshes) a filtered deck of weak cards for `tag` and
    /// returns its id, or nil with `errorMessage` set when nothing matched.
    func buildWeakDeck(tag: String, title: String) async -> DeckID? {
        @Dependency(\.planDataClient) var client
        let name = "Weak cards::\(title.replacingOccurrences(of: "::", with: " "))"
        do {
            let id = try await client.buildFilteredDeck(name, WeaknessQueries.weakCards(tag), 200)
            return id
        } catch {
            Log.plan.error("Weak deck failed: \(error)")
            errorMessage = "No weak cards to study there right now."
            return nil
        }
    }
}
