//
//  LivePlanStore.swift
//  AppShared
//
//  Reads the live-synced parts of the plan from the collection config, and
//  saves what other devices changed.
//

public import AppCore
import AnkiKit
public import Foundation

/// Lets one change to the saved plan finish before the next one reads it, so
/// a change arriving from another device and one made here can't overwrite
/// each other. Not reentrant: `work` must not call `run` again.
actor PlanWriteGate {
    private static let shared = PlanWriteGate()
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    private func enter() async {
        guard busy else { busy = true; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func leave() {
        if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }
    }

    nonisolated static func run<T: Sendable>(_ work: () async throws -> T) async throws -> T {
        await shared.enter()
        do {
            let result = try await work()
            await shared.leave()
            return result
        } catch {
            await shared.leave()
            throw error
        }
    }
}

public enum LivePlanStore {
    /// Logged sessions are read this many days back; older ones rarely change.
    private static let sessionDays = 7

    /// The plan as saved on this device now.
    public static func load(now: Date = Date()) async throws -> LivePlan {
        let calendar = Calendar.current
        let days = (0..<sessionDays).compactMap { calendar.date(byAdding: .day, value: -$0, to: now) }
        let round = try await PlanRepository.currentRound()
        return LivePlan(
            tasks: try await PlanTaskRepository.load().tasks,
            round: round,
            progress: try await PlanRepository.progress(round: round),
            timer: await FocusRepository.loadActive(),
            sessions: await FocusRepository.allStored(on: days),
            sessionDays: Set(days.map { FocusDay.key($0) })
        )
    }

    /// Saves items from another device. Anything edited here since they were
    /// chosen is newer and stays.
    public static func apply(_ items: [LiveItem]) async throws {
        var tasks: [String: LiveItem] = [:]
        var progress: [Int: [LiveItem]] = [:]
        var sessions: [FocusSession] = []
        for item in items {
            switch LiveKind(id: item.id) {
            case .task(let id):
                tasks[id] = item
            case .chapter(let round, _), .qbank(let round, _):
                progress[round, default: []].append(item)
            case .session:
                if let session = LiveCoding.decode(FocusSession.self, item.v) { sessions.append(session) }
            case .timer:
                if let record = LiveCoding.decode(ActiveFocusRecord.self, item.v) {
                    try await FocusRepository.applyLive(record)
                }
            case .feed, nil:
                break
            }
        }
        if !tasks.isEmpty { try await PlanTaskRepository.applyLive(tasks) }
        for (round, items) in progress { try await PlanRepository.applyLive(items, round: round) }
        if !sessions.isEmpty { try await FocusRepository.applyLive(sessions) }
    }

    /// Notes the ids a change removed or added back, for live sync to pass on.
    static func recordChange(from before: Set<String>, to after: Set<String>) {
        LiveDeletions.record(
            removed: before.subtracting(after),
            added: after.subtracting(before),
            profile: ProfileScope.current()
        )
    }
}
