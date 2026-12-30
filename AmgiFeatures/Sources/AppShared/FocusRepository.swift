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

    /// Saves another device's timer, unless it changed here since.
    static func applyLive(_ record: ActiveFocusRecord) async throws {
        if let mine = await loadActive(), mine.updatedAt > record.updatedAt { return }
        try await saveActive(record)
    }

    // MARK: Sessions

    /// Sessions of `days`, deleted ones included.
    static func allStored(on days: [Date]) async -> [FocusSession] {
        var all: [FocusSession] = []
        for day in days { all += await storedSessions(on: day) }
        return all
    }

    /// Adds another device's sessions, edits and deletions to their days.
    static func applyLive(_ sessions: [FocusSession]) async throws {
        let calendar = Calendar.current
        for (day, incoming) in Dictionary(grouping: sessions, by: { calendar.startOfDay(for: $0.startedAt) }) {
            _ = await storedSessions(on: day, adding: incoming)
        }
    }

    /// Sessions that started on `day`: the synced list plus this device's
    /// journal. Saves the union back when the journal had any the synced
    /// list lacked.
    public static func sessions(on day: Date) async -> [FocusSession] {
        FocusSession.live(await storedSessions(on: day))
    }

    /// Edits a logged session in place, or moves it to the day it now
    /// starts on. Returns the sessions of the day it ends up on.
    @discardableResult
    public static func update(_ session: FocusSession, previousStart: Date?) async -> [FocusSession] {
        let now = Date()
        var edited = session
        edited.updatedAt = now
        edited.isDeleted = nil
        if let previousStart,
           !Calendar.current.isDate(previousStart, inSameDayAs: edited.startedAt) {
            // A session lives on the day it started: delete the old entry
            // and add a new one on the new day.
            var old = session
            old.startedAt = previousStart
            FocusLocalStore.addToJournal(old.tombstone(now: now))
            _ = await storedSessions(on: previousStart)
            edited.id = UUID().uuidString
        }
        FocusLocalStore.addToJournal(edited)
        return FocusSession.live(await storedSessions(on: edited.startedAt))
    }

    /// Deletes a logged session; the deletion syncs.
    @discardableResult
    public static func delete(_ session: FocusSession) async -> [FocusSession] {
        FocusLocalStore.addToJournal(session.tombstone())
        return FocusSession.live(await storedSessions(on: session.startedAt))
    }

    /// What matters when deciding whether the synced list needs saving.
    /// Dates compare to the second, because the saved copy loses fractions
    /// and would otherwise look different on every read.
    private static func signature(_ sessions: [FocusSession]) -> [String] {
        sessions.map { s in
            let edited = Int((s.updatedAt ?? .distantPast).timeIntervalSince1970.rounded(.down))
            let started = Int(s.startedAt.timeIntervalSince1970.rounded(.down))
            return "\(s.id)|\(edited)|\(started)|\(Int(s.activeSeconds))|\(s.isDeleted == true)"
        }
    }

    private static func storedSessions(on day: Date, adding incoming: [FocusSession] = []) async -> [FocusSession] {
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
        let merged = FocusSession.union(FocusSession.union(stored, FocusLocalStore.journal(on: day)), incoming)
        if Self.signature(merged) != Self.signature(FocusSession.union([], stored)) {
            do {
                try await client.save(key, try encoder().encode(merged))
            } catch {
                log.error("Couldn't save merged sessions for \(key): \(error)")
            }
        }
        if !merged.isEmpty {
            await recordDayKey(FocusDay.key(day))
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

    /// Loads all logged sessions across every recorded day (plus any extra
    /// candidate days such as task dates from before day indexing existed).
    public static func allSessions(includingDays extraDays: [Date] = []) async -> [FocusSession] {
        @Dependency(\.planDataClient) var client
        var dayKeys = await loadDayKeys()
        for day in extraDays {
            dayKeys.insert(FocusDay.key(day))
        }
        let localJournal = FocusLocalStore.journal()
        for session in localJournal {
            dayKeys.insert(FocusDay.key(session.startedAt))
        }

        var collected: [FocusSession] = localJournal
        var discoveredKeys: Set<String> = []
        for dayKey in dayKeys {
            let key = PlanKeys.focusSessions(dayKey: dayKey)
            if let data = try? await client.load(key),
               let decoded = try? decoder().decode([FocusSession].self, from: data),
               !decoded.isEmpty {
                collected.append(contentsOf: decoded)
                discoveredKeys.insert(dayKey)
            }
        }
        if !discoveredKeys.isSubset(of: await loadDayKeys()) {
            await recordDayKeys(discoveredKeys)
        }
        return FocusSession.live(FocusSession.union([], collected))
    }

    private static func loadDayKeys() async -> Set<String> {
        @Dependency(\.planDataClient) var client
        guard let data = try? await client.load(PlanKeys.focusDays),
              let keys = try? decoder().decode([String].self, from: data)
        else { return [] }
        return Set(keys)
    }

    private static func recordDayKey(_ dayKey: String) async {
        await recordDayKeys([dayKey])
    }

    private static func recordDayKeys(_ newKeys: Set<String>) async {
        guard !newKeys.isEmpty else { return }
        @Dependency(\.planDataClient) var client
        var existing = await loadDayKeys()
        let before = existing.count
        existing.formUnion(newKeys)
        guard existing.count != before else { return }
        if let data = try? encoder().encode(existing.sorted()) {
            try? await client.save(PlanKeys.focusDays, data)
        }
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
