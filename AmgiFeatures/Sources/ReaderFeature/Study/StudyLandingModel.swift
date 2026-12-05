//
//  StudyLandingModel.swift
//  ReaderFeature
//
//  Created by Vladimir Gusev on 15.05.2026.
//

import OSLog
import AppCore
import AppShared
import Reader
import UI
import AnkiClients
import AnkiKit
import Dependencies
import Foundation

/// Data loading for the study landing screen. Owns the deck + reader-book
/// clients, the progress coordinator, the mapped `StudyLandingContent.State`,
/// and the book-sheet selection so the Container carries no `@Dependency`;
/// the Container keeps only its navigation callback and load-task lifecycle.
@Observable
@MainActor
final class StudyLandingModel {
    var contentState: StudyLandingContent.State = .loading
    var selectedBook: ReaderBook?

    let progressCoordinator = ReaderProgressCoordinator()

    @ObservationIgnored @Dependency(\.readerBookClient) private var readerBookClient
    @ObservationIgnored @Dependency(\.collectionStore) private var store

    func load() async {
        do {
            // 1. Deck tree → flatten → filter due > 0 → sort desc
            let tree = try await store.tree()
            guard !tree.isEmpty else {
                contentState = .empty
                return
            }

            func due(_ counts: DeckCounts) -> Int {
                ReviewPreferences.dueCount(new: counts.newCount, learn: counts.learnCount, review: counts.reviewCount)
            }
            let allDecks: [DeckInfo] = tree.flattened()
            let dueDecks = allDecks
                .filter { due($0.counts) > 0 }
                .sorted { due($0.counts) > due($1.counts) }

            let deckRows = dueDecks.map { deck in
                StudyDeckRowData(
                    id: deck.id.rawValue,
                    name: deck.name,
                    totalDue: due(deck.counts),
                    newCount: deck.counts.newCount,
                    learnCount: deck.counts.learnCount,
                    reviewCount: deck.counts.reviewCount,
                    isFiltered: deck.isFiltered
                )
            }

            // 2. Total counts for the summary ring. A parent's counts already
            //    include its subdecks (capped by the parent's limits), so only
            //    top-level decks are summed — summing the flattened tree counted
            //    each card once per ancestor.
            let totalDue = tree.reduce(0) { $0 + due($1.counts) }
            let totalNew = tree.reduce(0) { $0 + $1.counts.newCount }
            let totalLearn = tree.reduce(0) { $0 + $1.counts.learnCount }
            let totalReview = tree.reduce(0) { $0 + $1.counts.reviewCount }
            // Decks with cards of their own to study: leaves, so a parent and
            // its children aren't each counted as a separate due deck.
            func dueLeaves(_ nodes: [DeckTreeNode]) -> Int {
                nodes.reduce(0) { sum, node in
                    sum + (node.children.isEmpty ? (due(node.counts) > 0 ? 1 : 0) : dueLeaves(node.children))
                }
            }
            let deckCount = dueLeaves(tree)

            // 3. Build subtitle label from current weekday + deck count
            let weekday = Date().formatted(.dateTime.weekday(.wide))
            let subtitleLabel: String
            if deckCount == 0 {
                subtitleLabel = weekday
            } else {
                subtitleLabel = "\(weekday) · \(deckCount) deck\(deckCount == 1 ? "" : "s") due"
            }

            let summary = StudySummaryData(
                totalDue: totalDue,
                newCount: totalNew,
                learnCount: totalLearn,
                reviewCount: totalReview,
                todayLabel: "Today",
                subtitleLabel: subtitleLabel,
                deckCount: deckCount
            )

            // 4. Books → sort by lastRead desc → take 8 → map to DTO
            let readingRecs = await loadReadingRecs()

            contentState = .loaded(summary: summary, decks: deckRows, readingRecs: readingRecs)
        } catch {
            Log.reader.error("Error loading: \(error)")
            contentState = .empty
        }
    }

    func selectBook(_ bookID: String) {
        guard let configuration = ReaderConfigurationLoader.loadConfiguration() else { return }
        Task {
            if let book = try? await readerBookClient.loadBook(bookID, configuration) {
                selectedBook = book
            }
        }
    }

    private func loadReadingRecs() async -> [StudyReadingRecData] {
        guard let configuration = ReaderConfigurationLoader.loadConfiguration(),
              let books = try? await readerBookClient.loadBooks(configuration) else {
            return []
        }

        var lastRead = [String: Date](minimumCapacity: books.count)
        for book in books {
            lastRead[book.id] = await progressCoordinator.resolved(bookID: book.id)?.updatedAt
        }

        return books
            .sorted { lhs, rhs in
                (lastRead[lhs.id] ?? .distantPast) > (lastRead[rhs.id] ?? .distantPast)
            }
            .prefix(8)
            .map { book in
                StudyReadingRecData(
                    id: book.id,
                    title: book.title,
                    coverImagePath: book.coverImagePath,
                    authorLabel: ""
                )
            }
    }
}
