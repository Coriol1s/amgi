//
//  PlanDataClient.swift
//  AnkiClients
//

public import Dependencies
public import Foundation
import AnkiBackend
public import AnkiKit
import AnkiProtoBridge
import DependenciesMacros

/// Engine access for the Plan tab.
///
/// Plan data (syllabus, progress, settings) is stored as JSON under keys in
/// the Anki collection config, so it syncs with the collection to the user's
/// sync server. Card counts come from ordinary card searches.
@DependencyClient
public struct PlanDataClient: Sendable {
    /// Raw JSON stored under `key`, or nil when the key was never written.
    public var load: @Sendable (_ key: String) async throws -> Data?
    /// Writes raw JSON under `key`. Not part of the undo stack.
    public var save: @Sendable (_ key: String, _ json: Data) async throws -> Void
    /// Number of cards matching an Anki search.
    public var countCards: @Sendable (_ query: String) async throws -> Int
    /// Every tag in the collection.
    public var allTags: @Sendable () async throws -> [String]
    /// Tags of up to `limit` notes matching an Anki search.
    public var noteTags: @Sendable (_ query: String, _ limit: Int) async throws -> [String]
    /// Note IDs matching each Anki search query in a single backend offload pass.
    public var searchNoteIDsBatch: @Sendable (_ queries: [String]) async throws -> [[NoteID]]
    /// Adds a two-field note (front, back) using the stock "Basic" notetype
    /// in the deck named `deckName`, creating the deck when needed.
    public var addBasicNote: @Sendable (_ front: String, _ back: String, _ tags: [String], _ deckName: String) async throws -> Void
    /// Unsuspends every suspended card matching `query`; returns how many.
    public var unsuspend: @Sendable (_ query: String) async throws -> Int
    /// Creates or updates the filtered deck named `name` with `search`, and
    /// returns its id. Throws when nothing matches.
    public var buildFilteredDeck: @Sendable (_ name: String, _ search: String, _ limit: Int) async throws -> DeckID
}

extension PlanDataClient: TestDependencyKey {
    public static let testValue = PlanDataClient()
}

extension DependencyValues {
    public var planDataClient: PlanDataClient {
        get { self[PlanDataClient.self] }
        set { self[PlanDataClient.self] = newValue }
    }
}

extension PlanDataClient: DependencyKey {
    public static let liveValue: Self = {
        @Dependency(\.ankiBackend) var backend
        @Dependency(\.tagClient) var tagClient
        return Self(
            load: { key in
                try await backendOffload { try backend.getConfigRawJSON(for: key) }
            },
            save: { key, json in
                try await backendOffload { try backend.setConfigRawJSON(json, for: key) }
            },
            countCards: { query in
                try await backendOffload { try backend.invoke(.searchCardIds(query: query)).count }
            },
            allTags: {
                try await tagClient.getAllTags()
            },
            noteTags: { query, limit in
                try await backendOffload {
                    let ids = try backend.invoke(.searchNoteIds(query: query)).prefix(limit)
                    return try ids.map { try backend.invoke(.getNote(id: $0)).tags }
                }
            },
            searchNoteIDsBatch: { queries in
                try await backendOffload {
                    try queries.map { query in
                        try backend.invoke(.searchNoteIds(query: query))
                    }
                }
            },
            addBasicNote: { front, back, tags, deckName in
                try await backendOffload {
                    let notetypes = try backend.invoke(.notetypeNames)
                    guard let basic = notetypes.first(where: { $0.name == "Basic" })
                        ?? notetypes.first(where: { $0.name.hasPrefix("Basic") })
                    else { throw PlanDataError.noBasicNotetype }
                    let deckID: DeckID
                    if let existing = try backend.invoke(.deckNames).first(where: { $0.name == deckName }) {
                        deckID = existing.id
                    } else {
                        let template = try backend.invoke(.newDeck)
                        deckID = try backend.invoke(.addDeck(template: template, name: deckName)).id
                    }
                    var note = try backend.invoke(.newNote(notetypeId: basic.id))
                    guard note.fields.count >= 2 else { throw PlanDataError.noBasicNotetype }
                    note.fields[0] = front
                    note.fields[1] = back
                    note.tags = tags
                    try backend.invoke(.addNote(template: note, deckId: deckID))
                }
            },
            unsuspend: { query in
                try await backendOffload {
                    let ids = try backend.invoke(.searchCardIds(query: "(\(query)) is:suspended"))
                    guard !ids.isEmpty else { return 0 }
                    try backend.invoke(.restoreBuriedAndSuspended(cardIds: ids))
                    return ids.count
                }
            },
            buildFilteredDeck: { name, search, limit in
                try await backendOffload {
                    let existing = try backend.invoke(.deckTree(at: Date())).flattened()
                        .first(where: { $0.name == name && $0.isFiltered })
                    var settings = try backend.invoke(.filteredDeckForUpdate(deckId: existing?.id ?? DeckID(0)))
                    settings.name = name
                    settings.searches = [FilteredDeckSearch(search: search, limit: limit, order: .retrievabilityAscending)]
                    settings.reschedule = true
                    return try backend.invoke(.addOrUpdateFilteredDeck(settings)).id
                }
            }
        )
    }()
}

public enum PlanDataError: Error, LocalizedError {
    case noBasicNotetype

    public var errorDescription: String? {
        switch self {
        case .noBasicNotetype: "Your collection has no \"Basic\" note type to add questions with."
        }
    }
}
