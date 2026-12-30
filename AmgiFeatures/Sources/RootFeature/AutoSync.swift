//
//  AutoSync.swift
//  RootFeature
//
//  Syncs the collection quietly once a day, on the first open of the day,
//  so the phone and the server stay in step without tapping Sync. The Sync
//  button still syncs whenever it's tapped.
//

import AnkiClients
import AnkiKit
import AnkiSync
import AppCore
import AppShared
import Dependencies
import Foundation
import OSLog
import PlanFeature
import SyncFeature
import UIKit

@MainActor
enum AutoSync {
    private static var running = false

    static var isEnabled: Bool {
        PlanReminderSettings.load().autoSync && KeychainHelper.loadHostKey() != nil
            && !UserDefaults.standard.bool(forKey: SyncPreferences.Keys.needsFullSyncForCurrentUser())
    }

    private static var lastSync: Date {
        let unix = UserDefaults.standard.double(forKey: SyncPreferences.Keys.lastCollectionSyncedAtForCurrentUser())
        return Date(timeIntervalSince1970: unix)
    }

    /// Returns true when a sync ran and changed something worth reloading.
    @discardableResult
    static func run(force: Bool = false) async -> Bool {
        guard isEnabled, !running else { return false }
        guard force || !Calendar.current.isDateInToday(lastSync) else { return false }
        running = true
        defer { running = false }
        @Dependency(\.syncClient) var syncClient
        do {
            let summary = try await syncClient.sync()
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: SyncPreferences.Keys.lastCollectionSyncedAtForCurrentUser())
            // It may have swapped the plan for the server's older copy.
            LiveSync.shared.request(after: .zero)
            let pulled = summary.cardsPulled + summary.notesPulled
            Log.sync.info("Auto-sync done: \(pulled) changes pulled")
            // Nothing came down: the screens and widgets are already right.
            guard pulled > 0 else { return false }
            await writeWidgetSnapshot()
            return true
        } catch let error as SyncError where error == .fullSyncRequired || error == .fullUploadRequired {
            // Leave the choice to the user in the Sync screen.
            UserDefaults.standard.set(true, forKey: SyncPreferences.Keys.needsFullSyncForCurrentUser())
            return false
        } catch {
            Log.sync.error("Auto-sync failed: \(error)")
            return false
        }
    }

    /// Posted after a sync that pulled cards or notes, so the screens reload.
    static let didPullChanges = Notification.Name("vitals.autoSync.didPullChanges")

    private static var quickTask: Task<Void, Never>?
    private static var lastQuick: Date = .distantPast

    /// A sync soon, for changes the other device should see: the study
    /// timer, tasks and progress. Requests inside `delay` of each other
    /// collapse into one; `minimumInterval` skips it when the last quick sync
    /// was that recent. Afterwards the timer and plan are re-read, since
    /// what sync brings down for them is config, which the pull counts miss.
    static func requestQuick(after delay: Duration = .seconds(2), minimumInterval: Duration = .zero) {
        guard isEnabled else { return }
        let seconds = Double(minimumInterval.components.seconds)
        if seconds > 0, Date().timeIntervalSince(lastQuick) < seconds { return }
        quickTask?.cancel()
        quickTask = Task { @MainActor in
            try? await Task.sleep(for: delay)
            // Wait out a sync already running rather than dropping this one.
            var waited = 0
            while running, waited < 60, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                waited += 1
            }
            guard !Task.isCancelled else { return }
            lastQuick = Date()
            let pulled = await run(force: true)
            await FocusModel.shared.load()
            await FocusModel.shared.reloadPlanAfterSync()
            if pulled { NotificationCenter.default.post(name: didPullChanges, object: nil) }
        }
    }

    /// Runs a sync with a little background time when the app is closed.
    static func runInBackground() {
        guard isEnabled, !running else { return }
        let box = BackgroundTaskBox()
        box.id = UIApplication.shared.beginBackgroundTask(withName: "Vitals auto-sync") {
            MainActor.assumeIsolated { box.end() }
        }
        Task { @MainActor in
            await run(force: true)
            box.end()
        }
    }
}

@MainActor
private final class BackgroundTaskBox {
    var id: UIBackgroundTaskIdentifier = .invalid

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
