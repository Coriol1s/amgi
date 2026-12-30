//
//  LiveSync.swift
//  SyncFeature
//
//  Keeps the planner and the study timer the same on every device while
//  Vitals is open. A WebSocket says when something changed; changes
//  themselves go both ways through one request, so whatever was missed or
//  made offline is picked up by the next one. The merge rules are in
//  AppCore's `LiveMirror`. Cards, reviews and images stay with the Anki sync.
//

import AnkiKit
import AnkiSync
import AppCore
import AppShared
package import Foundation
import Observation
import OSLog
import UIKit

@Observable
@MainActor
package final class LiveSync {
    package static let shared = LiveSync()

    package enum Status: Sendable, Equatable {
        case off, connecting, connected, offline, wrongKey, keyNotSet
    }

    package private(set) var status: Status = .off
    package private(set) var lastSync: Date?

    /// Called after another device's changes were saved here.
    @ObservationIgnored package var didApply: (@MainActor () async -> Void)?

    @ObservationIgnored private var mirror: LiveMirror?
    @ObservationIgnored private var connection: Task<Void, Never>?
    @ObservationIgnored private var socket: URLSessionWebSocketTask?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var feedUpdate: Task<Void, Never>?
    @ObservationIgnored private var wanted = false
    @ObservationIgnored private var lastPong = Date()
    @ObservationIgnored private var running = false
    @ObservationIgnored private var again = false
    /// The relay has something this device hasn't read.
    @ObservationIgnored private var fetchNeeded = false
    /// Set while the open collection is being swapped.
    @ObservationIgnored private var suspended = false

    private init() {}

    package var isConnected: Bool { status == .connected }

    // MARK: - Turning on and off

    /// Checks the address and key with the relay before saving them.
    package func turnOn(address rawAddress: String, key rawKey: String) async throws {
        let address = try SyncEndpoint.normalized(rawAddress)
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let config = LiveSyncConfig(address: address, key: key)
        _ = try await LiveRelayClient.sync(config, since: 0, items: [])
        await turnOff()
        try KeychainHelper.saveLiveSync(address: address, key: key)
        start()
    }

    /// Forgets the relay. The plan on this device stays as it is.
    package func turnOff() async {
        await stop(force: true)
        KeychainHelper.deleteLiveSync()
        try? FileManager.default.removeItem(at: Self.mirrorURL())
        mirror = nil
        lastSync = nil
        status = .off
    }

    /// Connects and stays connected until `stop()`.
    package func start() {
        guard !suspended else { return }
        wanted = true
        guard connection == nil else { return }
        guard let config = LiveSyncConfig.load() else {
            status = .off
            return
        }
        status = .connecting
        fetchNeeded = true
        connection = Task { [weak self] in await self?.stayConnected(config) }
        // The widgets' copy of the plan is refreshed a few seconds after the
        // app opens; the display's follows it.
        updateFeed(after: .seconds(8))
    }

    /// Sends what's left, then disconnects, unless the app was opened again
    /// in the meantime.
    package func stop(force: Bool = false) async {
        wanted = false
        await syncNow()
        guard force || !wanted else { return }
        wanted = false
        disconnect()
        while running { try? await Task.sleep(for: .milliseconds(50)) }
    }

    /// Before another profile's collection opens: its plan must not mix with
    /// this one's.
    package func suspend() async {
        await stop(force: true)
        suspended = true
        mirror = nil
        lastSync = nil
    }

    package func resume() {
        suspended = false
        start()
    }

    private func disconnect() {
        pending?.cancel()
        pending = nil
        feedUpdate?.cancel()
        feedUpdate = nil
        connection?.cancel()
        connection = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        if status == .connected || status == .connecting { status = .offline }
    }

    // MARK: - Connection

    private func stayConnected(_ config: LiveSyncConfig) async {
        var wait = 1
        while !Task.isCancelled {
            if await listen(config) { wait = 1 }
            guard !Task.isCancelled, status != .wrongKey else { return }
            if status != .keyNotSet { status = .offline }
            // Some networks block WebSockets but not requests: look for
            // changes at every attempt too.
            fetchNeeded = true
            request(after: .zero)
            try? await Task.sleep(for: .seconds(wait))
            wait = min(wait * 2, 30)
        }
    }

    /// Listens until the connection drops. Returns whether it ever opened.
    private func listen(_ config: LiveSyncConfig) async -> Bool {
        guard let opening = try? config.request("live", webSocket: true) else { return false }
        let socket = URLSession.shared.webSocketTask(with: opening)
        self.socket = socket
        lastPong = Date()
        socket.resume()
        let heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(25))
                guard !Task.isCancelled, let self else { return }
                self.beat(socket)
            }
        }
        defer {
            heartbeat.cancel()
            socket.cancel(with: .goingAway, reason: nil)
        }
        var opened = false
        do {
            while !Task.isCancelled {
                guard case .string(let text) = try await socket.receive() else { continue }
                opened = true
                guard !Task.isCancelled else { break }
                lastPong = Date()
                status = .connected
                let seq = LiveCoding.decode([String: Int].self, text)?["seq"]
                if seq == nil || seq != mirror?.cursor { fetchNeeded = true }
                request(after: .zero)
            }
        } catch {
            guard !Task.isCancelled else { return opened }
            do { try LiveRelayClient.check(socket.response) } catch { note(error) }
        }
        return opened
    }

    /// A phone that changed networks can hold a dead connection open; two
    /// missed answers close it so a new one is made.
    private func beat(_ socket: URLSessionWebSocketTask) {
        if Date().timeIntervalSince(lastPong) > 60 {
            socket.cancel(with: .goingAway, reason: nil)
            return
        }
        socket.sendPing { [weak self] error in
            guard error == nil else { return }
            Task { @MainActor [weak self] in self?.lastPong = Date() }
        }
    }

    private func note(_ error: any Error) {
        switch error as? LiveRelayError {
        case .wrongKey: status = .wrongKey
        case .keyNotSet: status = .keyNotSet
        default: Log.sync.error("Live sync: \(error)")
        }
    }

    // MARK: - Syncing

    /// Syncs shortly, batching quick edits.
    package func request(after delay: Duration = .milliseconds(400)) {
        guard !suspended, LiveSyncConfig.load() != nil else { return }
        pending?.cancel()
        // The Live Activity's buttons change the timer while the app is
        // closed, so ask for time to finish.
        let time = LiveBackgroundTime.begin()
        pending = Task { [weak self] in
            defer { time.end() }
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            // From here on a newer request must not cut this one short.
            self.pending = nil
            await self.syncNow()
        }
    }

    /// Fetches even if the relay hasn't said there is anything new.
    package func refresh() async {
        fetchNeeded = true
        await syncNow()
    }

    package func syncNow() async {
        guard !suspended, let config = LiveSyncConfig.load() else { return }
        guard !running else {
            again = true
            return
        }
        running = true
        // Finish even if the app is closed right after a change.
        let time = LiveBackgroundTime.begin()
        defer {
            running = false
            time.end()
        }
        repeat {
            again = false
            do {
                try await pass(config)
            } catch {
                note(error)
                // Still connected: try again shortly. Otherwise reconnecting does.
                if isConnected { request(after: .seconds(10)) }
                return
            }
        } while again
    }

    private func pass(_ config: LiveSyncConfig) async throws {
        let profile = ProfileScope.current()
        let url = Self.mirrorURL()
        let deletions = LiveDeletions.load(profile: profile)
        let known = mirror
        let (merged, outdated) = try await Self.takeLocal(known, savedAt: url, deletions: deletions)
        var mirror = merged
        try await save(mirror, to: url)
        LiveDeletions.remove(deletions, profile: profile)
        if !outdated.isEmpty { try await LivePlanStore.apply(outdated) }

        var changedHere = !outdated.isEmpty
        let hadEdits = mirror.dirty.contains { $0 != LiveKind.feedID }
        var failure: (any Error)?
        do {
            while fetchNeeded || !mirror.dirty.isEmpty {
                let sent = mirror.outgoing()
                // Cleared first, so news arriving during the request counts.
                fetchNeeded = false
                let answer = try await LiveRelayClient.sync(config, since: mirror.cursor, items: sent)
                let (next, news) = await Self.takeRemote(mirror, answer: answer, sent: sent)
                mirror = next
                // The mirror is saved first: if the app stops before the plan
                // is saved, the next pass sees the difference and finishes.
                try await save(mirror, to: url)
                if news.contains(where: { $0.id != LiveKind.feedID }) {
                    changedHere = true
                    try await LivePlanStore.apply(news)
                }
                lastSync = Date()
            }
        } catch {
            fetchNeeded = true
            failure = error
        }
        if changedHere { await didApply?() }
        if let failure { throw failure }
        if hadEdits || feedIsStale { updateFeed(after: .seconds(2)) }
    }

    private func save(_ mirror: LiveMirror, to url: URL) async throws {
        guard mirror != self.mirror else { return }
        try await Self.write(mirror, to: url)
        self.mirror = mirror
    }

    // MARK: - Desk display

    /// The display's copy is from an earlier day.
    private var feedIsStale: Bool {
        guard let feed = mirror?.items[LiveKind.feedID] else { return true }
        return !Calendar.current.isDateInToday(Date(timeIntervalSince1970: TimeInterval(feed.u)))
    }

    /// Sends what the desk display shows, once the widgets' copy of the plan
    /// has caught up with the change.
    private func updateFeed(after delay: Duration) {
        guard connection != nil else { return }
        feedUpdate?.cancel()
        feedUpdate = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let tasks = try? await PlanTaskRepository.load() else { return }
            while let self, self.running, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
            guard !Task.isCancelled, let self, var mirror = self.mirror,
                  let plan = PlanWidgetSnapshotStore.read() else { return }
            let now = Date()
            let feed = LiveFeed(plan: plan, tasks: tasks, now: now)
            let last = mirror.items[LiveKind.feedID]
            if !self.feedIsStale, feed.matches(LiveCoding.decode(LiveFeed.self, last?.v)) { return }
            guard let json = LiveCoding.encode(feed) else { return }
            mirror.set(LiveItem(id: LiveKind.feedID, u: max(LiveCoding.seconds(now), (last?.u ?? 0) + 1), v: json))
            self.mirror = mirror
            await self.syncNow()
        }
    }

    // MARK: - Off the main actor

    nonisolated private static func mirrorURL() -> URL {
        URL.applicationSupportDirectory.appending(path: "live-sync-\(ProfileScope.current()).json")
    }

    @concurrent
    nonisolated private static func takeLocal(
        _ known: LiveMirror?,
        savedAt url: URL,
        deletions: [String: Int]
    ) async throws -> (LiveMirror, [LiveItem]) {
        var mirror = known
            ?? (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(LiveMirror.self, from: $0) }
            ?? LiveMirror()
        let outdated = mirror.takeLocal(try await LivePlanStore.load(), deletions: deletions)
        mirror.prune()
        return (mirror, outdated)
    }

    @concurrent
    nonisolated private static func takeRemote(
        _ mirror: LiveMirror,
        answer: LiveRelayClient.Answer,
        sent: [LiveItem]
    ) async -> (LiveMirror, [LiveItem]) {
        var mirror = mirror
        let news = mirror.takeRemote(answer.items, seq: answer.seq, sent: sent)
        return (mirror, news)
    }

    @concurrent
    nonisolated private static func write(_ mirror: LiveMirror, to url: URL) async throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(mirror).write(to: url, options: .atomic)
    }
}

/// A little time to finish after the app is closed.
@MainActor
private final class LiveBackgroundTime {
    private var id: UIBackgroundTaskIdentifier = .invalid

    static func begin() -> LiveBackgroundTime {
        let time = LiveBackgroundTime()
        time.id = UIApplication.shared.beginBackgroundTask(withName: "Vitals live sync") {
            MainActor.assumeIsolated { time.end() }
        }
        return time
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
