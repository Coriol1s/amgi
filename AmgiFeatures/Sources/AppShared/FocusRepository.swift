//
//  FocusRepository.swift
//  AppShared
//
//  The study timer in the collection config, so it syncs between devices:
//  the running timer under one key, and each day's logged sessions under a
//  key of its own. Sessions logged here are also journalled in the app
//  group and merged back in on every read, so if two devices both wrote the
//  same day before syncing, the one that lost the sync puts its sessions
//  back the next time it reads that day.
//

public import AppCore
import AnkiClients
import Dependencies
public import Foundation
import OSLog

public enum FocusRepository {
    private static var log: Logger { Log.plan }

    private static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    private static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }

    // MARK: Running timer

    /// The synced timer record, or nil when none was ever saved.
    public static func loadActive() async -> ActiveFocusRecord? {
        @Dependency(\.planDataClient) var client
        do {
            guard let data = try await client.load(PlanKeys.focusActive) else { return nil }
            return try decoder().decode(ActiveFocusRecord.self, from: data)
        } catch {
            log.error("Couldn't read the synced timer: \(error)")
            return nil
        }
    }

    public static func saveActive(_ record: ActiveFocusRecord) async throws {
        @Dependency(\.planDataClient) var client
        try await client.save(PlanKeys.focusActive, try encoder().encode(record))
    }

    // MARK: Sessions

    /// Sessions that started on `day`: the synced list plus this device's
    /// journal. Saves the union back when the journal had any the synced
    /// list lacked.
    public static func sessions(on day: Date) async -> [FocusSession] {
        @Dependency(\.planDataClient) var client
        let key = PlanKeys.focusSessions(day: day)
        var stored: [FocusSession] = []
        do {
            if let data = try await client.load(key) {
                stored = try decoder().decode([FocusSession].self, from: data)
            }
        } catch {
            log.error("Couldn't read sessions for \(key): \(error)")
        }
        let merged = FocusSession.union(stored, FocusLocalStore.journal(on: day))
        if merged.count != stored.count {
            do {
                try await client.save(key, try encoder().encode(merged))
            } catch {
                log.error("Couldn't save merged sessions for \(key): \(error)")
            }
        }
        return merged
    }

    /// Logs a finished session: journals it, then adds it to its day.
    @discardableResult
    public static func add(_ session: FocusSession) async -> [FocusSession] {
        FocusLocalStore.addToJournal(session)
        // `sessions(on:)` merges the journal in and saves the result.
        return await sessions(on: session.startedAt)
    }
}

// MARK: - Sync requests

/// Lets the Plan screens ask for a quick sync after a change, without
/// depending on the code that runs it. The app sets `handler`.
@MainActor
public enum PlanSyncHook {
    public static var handler: (@MainActor (Duration) -> Void)?

    public static func request(after delay: Duration = .seconds(2)) {
        handler?(delay)
    }
}
