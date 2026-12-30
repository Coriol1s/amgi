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
import SyncFeature
import UserNotifications

@MainActor
enum FocusSetup {
    static func install() {
        FocusNotifications.registerCategories()
        UNUserNotificationCenter.current().delegate = FocusNotificationDelegate.shared
        PlanSyncHook.handler = { delay in
            LiveSync.shared.request()
            // Without the relay, the Anki sync carries the change instead.
            if !LiveSync.shared.isConnected { AutoSync.requestQuick(after: delay) }
        }
        LiveSync.shared.didApply = {
            await FocusModel.shared.load()
            await FocusModel.shared.reloadPlanAfterSync()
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
        let category = notification.request.content.categoryIdentifier
        if category == PlanNotifications.breakEndCategory {
            let taskID = notification.request.content.userInfo[PlanNotifications.breakTaskIDKey] as? String
            await MainActor.run {
                if let taskID {
                    BreakAlarmCoordinator.shared.triggerAlarm(forTaskID: taskID)
                }
            }
            return []
        }
        if FocusNotifications.isFocus(category) || category == PlanNotifications.planPromptCategory {
            return [.banner, .list, .sound]
        }
        return []
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let category = response.notification.request.content.categoryIdentifier
        if category == PlanNotifications.breakEndCategory {
            let taskID = response.notification.request.content.userInfo[PlanNotifications.breakTaskIDKey] as? String
            if let taskID {
                if response.actionIdentifier == PlanNotifications.breakSnoozeAction {
                    await PlanModel.shared.snoozeBreak(taskID: taskID, minutes: 5)
                } else {
                    await MainActor.run {
                        BreakAlarmCoordinator.shared.triggerAlarm(forTaskID: taskID)
                    }
                }
            }
            return
        }
        if category == PlanNotifications.planPromptCategory {
            let targetRaw = response.notification.request.content.userInfo[PlanNotifications.planPromptTargetKey] as? String
            let target = PlanReminderTargetDay(rawValue: targetRaw ?? "") ?? .tomorrow
            await MainActor.run {
                PlanModel.shared.pendingPlanDayTarget = target
                NotificationCenter.default.post(name: PlanNotifications.didOpenPlanPrompt, object: nil)
            }
            return
        }
        guard FocusNotifications.isFocus(category) else { return }
        let action = response.actionIdentifier
        let text = (response as? UNTextInputNotificationResponse)?.userText
        await FocusModel.shared.handleNotification(action: action, category: category, text: text)
    }
}
