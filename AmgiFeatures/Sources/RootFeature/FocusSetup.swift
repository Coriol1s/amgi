//
//  FocusSetup.swift
//  RootFeature
//
//  Connects the study timer to the rest of the app at launch: its
//  notification buttons, the quick sync it asks for after each change, and
//  the hook the Live Activity's Pause button calls.
//

import AnkiKit
import AppCore
import AppShared
import Foundation
import PlanFeature
import UserNotifications

@MainActor
enum FocusSetup {
    static func install() {
        FocusNotifications.registerCategories()
        UNUserNotificationCenter.current().delegate = FocusNotificationDelegate.shared
        PlanSyncHook.handler = { delay in
            AutoSync.requestQuick(after: delay)
        }
        FocusHooks.localChange = {
            await FocusModel.shared.localCopyChanged()
        }
        ReviewCompletionHook.onDismiss = { deckId, deckName, didFinish, reviewedCount in
            Task {
                await FocusModel.shared.handleFlashcardsDismissed(
                    deckID: DeckID(deckId),
                    deckName: deckName,
                    didFinish: didFinish,
                    reviewedCount: reviewedCount
                )
            }
        }
    }
}

/// Handles the timer's notification buttons, and shows its notifications
/// while Vitals is open. Other notifications keep their old behaviour of
/// not showing while the app is in front.
final class FocusNotificationDelegate: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = FocusNotificationDelegate()

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        FocusNotifications.isFocus(notification.request.content.categoryIdentifier) ? [.banner, .list, .sound] : []
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let category = response.notification.request.content.categoryIdentifier
        guard FocusNotifications.isFocus(category) else { return }
        let action = response.actionIdentifier
        let text = (response as? UNTextInputNotificationResponse)?.userText
        await FocusModel.shared.handleNotification(action: action, category: category, text: text)
    }
}
