//
//  LegacyCleanup.swift
//  RootFeature
//
//  Clears what removed features left behind on devices that ran them.
//

import AppCore
import Foundation
import UserNotifications

enum LegacyCleanup {
    private static let wordSpotlightDoneKey = "vitals.cleanup.wordSpotlight"

    /// Word Spotlight was removed. Cancels its scheduled reminders and
    /// deletes its schedule file and preferences, once.
    @MainActor
    static func removeWordSpotlight() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: wordSpotlightDoneKey) else { return }

        let ids = (0..<14).map { "word-spotlight.\($0)" }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)

        if let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppGroup.identifier) {
            try? FileManager.default.removeItem(at: container.appendingPathComponent("word-spotlight.json"))
        }
        for store in [defaults, AppGroup.defaults] {
            for key in store.dictionaryRepresentation().keys where key.hasPrefix("wordSpotlight") {
                store.removeObject(forKey: key)
            }
        }
        defaults.set(true, forKey: wordSpotlightDoneKey)
    }
}
