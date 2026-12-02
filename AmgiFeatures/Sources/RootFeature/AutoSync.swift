//
//  AutoSync.swift
//  RootFeature
//
//  Syncs the collection quietly when Vitals opens (if the last sync was a
//  while ago) and when it goes to the background, so the phone and other
//  devices stay in step without tapping Sync.
//

import AnkiClients
import AnkiKit
import AnkiSync
import AppCore
import AppShared
import Dependencies
import Foundation
import OSLog
import UIKit

@MainActor
enum AutoSync {
    private static var running = false
    /// Don't sync on every app switch.
    private static let minimumGap: TimeInterval = 10 * 60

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
        guard force || Date().timeIntervalSince(lastSync) > minimumGap else { return false }
        running = true
        defer { running = false }
        @Dependency(\.syncClient) var syncClient
        do {
            let summary = try await syncClient.sync()
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: SyncPreferences.Keys.lastCollectionSyncedAtForCurrentUser())
            await writeWidgetSnapshot()
            let pulled = summary.cardsPulled + summary.notesPulled
            Log.sync.info("Auto-sync done: \(pulled) changes pulled")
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
