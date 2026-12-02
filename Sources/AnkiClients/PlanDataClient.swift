//
//  PlanDataClient.swift
//  AnkiClients
//

public import Dependencies
public import Foundation
import AnkiBackend
import AnkiKit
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
            }
        )
    }()
}
