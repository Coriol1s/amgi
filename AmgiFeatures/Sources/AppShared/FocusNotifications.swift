//
//  FocusNotifications.swift
//  AppShared
//
//  The study timer's notifications: "time's up" at the planned end, a note
//  when it pauses itself at twice the planned time, and the "Closed Marrow?"
//  prompt the close-Marrow automation posts. Each has buttons the app
//  handles in its notification delegate.
//

public import AppCore
public import Foundation
import UserNotifications

public enum FocusNotifications {
    public enum Category {
        public static let timesUp = "vitals.focus.timesUp"
        public static let capped = "vitals.focus.capped"
        public static let marrowVideo = "vitals.focus.marrow.video"
        public static let marrowQBank = "vitals.focus.marrow.qbank"
    }

    public enum Action {
        /// Finish and open the finish prompt.
        public static let finish = "vitals.focus.finish"
        /// Finish and mark the video watched, without opening the app.
        public static let markWatched = "vitals.focus.markWatched"
        /// Finish and log the QBank with the score typed into the
        /// notification, without opening the app.
        public static let logScore = "vitals.focus.logScore"
        /// Leave the timer running.
        public static let keepRunning = "vitals.focus.keepRunning"
    }

    private static let timesUpID = "vitals.focus.timesUp"
    private static let cappedID = "vitals.focus.capped"
    private static let marrowID = "vitals.focus.marrow"

    /// Whether a category belongs to the timer.
    public static func isFocus(_ category: String) -> Bool {
        category.hasPrefix("vitals.focus.")
    }

    /// Registers the timer's notification buttons. Call once at launch.
    public static func registerCategories() {
        let finish = UNNotificationAction(identifier: Action.finish, title: "Finish & Log", options: [.foreground])
        let keep = UNNotificationAction(identifier: Action.keepRunning, title: "Keep Running", options: [])
        let notNow = UNNotificationAction(identifier: Action.keepRunning, title: "Not Now", options: [])
        // Both answer from the notification. `.authenticationRequired` keeps
        // them working when the phone is locked: the collection can't be
        // read until it's unlocked.
        let markWatched = UNNotificationAction(
            identifier: Action.markWatched, title: "Mark Watched",
            options: [.authenticationRequired], icon: UNNotificationActionIcon(systemImageName: "checkmark.circle")
        )
        let logScore = UNTextInputNotificationAction(
            identifier: Action.logScore, title: "Log Score",
            options: [.authenticationRequired], icon: UNNotificationActionIcon(systemImageName: "list.bullet.clipboard"),
            textInputButtonTitle: "Log",
            textInputPlaceholder: "Correct/total, e.g. 42/60 (blank: no score)"
        )
        let breakOpen = UNNotificationAction(
            identifier: PlanNotifications.breakOpenAction, title: "Open Briefing",
            options: [.foreground], icon: UNNotificationActionIcon(systemImageName: "sparkles")
        )
        let breakSnooze = UNNotificationAction(
            identifier: PlanNotifications.breakSnoozeAction, title: "+5 min Snooze",
            options: [], icon: UNNotificationActionIcon(systemImageName: "bell.and.waves.left.and.right")
        )
        let center = UNUserNotificationCenter.current()
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Category.timesUp, actions: [finish, keep], intentIdentifiers: []),
            UNNotificationCategory(identifier: Category.capped, actions: [finish], intentIdentifiers: []),
            UNNotificationCategory(identifier: Category.marrowVideo, actions: [markWatched, notNow], intentIdentifiers: []),
            UNNotificationCategory(identifier: Category.marrowQBank, actions: [logScore, notNow], intentIdentifiers: []),
            UNNotificationCategory(identifier: PlanNotifications.breakEndCategory, actions: [breakOpen, breakSnooze], intentIdentifiers: []),
        ])
    }

    /// Replaces the timer's scheduled notifications with ones for `active`.
    /// Nothing is scheduled for a paused or finished timer.
    public static func schedule(for active: ActiveFocus?, now: Date = Date()) {
        #if os(iOS)
        FocusTimerNotifications.schedule(for: active, now: now)
        #else
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [timesUpID, cappedID])
        guard let active, !active.isStopped(at: now) else { return }
        let elapsed = active.elapsed(at: now)

        if active.plannedSeconds - elapsed > 1 {
            let content = UNMutableNotificationContent()
            content.title = "Time's up: \(active.title)"
            content.body = "You planned \(FocusFormat.duration(active.plannedSeconds)). Finish and log it, or keep going."
            content.sound = .default
            content.categoryIdentifier = Category.timesUp
            content.interruptionLevel = .timeSensitive
            add(id: timesUpID, content: content, after: active.plannedSeconds - elapsed)
        }
        if active.cap - elapsed > 1 {
            let content = UNMutableNotificationContent()
            content.title = "Timer paused: \(active.title)"
            content.body = "It ran to twice the planned time, so Vitals stopped it at \(FocusFormat.duration(active.cap)). Still studying? Open Vitals to resume or finish."
            content.sound = .default
            content.categoryIdentifier = Category.capped
            add(id: cappedID, content: content, after: active.cap - elapsed)
        }
        #endif
    }

    /// "Closed Marrow?" for a running video or QBank timer.
    public static func postMarrowClosed(_ active: ActiveFocus) {
        let content = UNMutableNotificationContent()
        content.title = "Closed Marrow?"
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        if active.kind == .qbank {
            content.body = "Did you finish \(active.title)? Hold to log your score."
            content.categoryIdentifier = Category.marrowQBank
        } else {
            content.body = "Did you finish \(active.title)? Hold to mark it watched."
            content.categoryIdentifier = Category.marrowVideo
        }
        let request = UNNotificationRequest(identifier: marrowID, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    /// Reads a typed score: "42/60", "42 of 60", "42 60". Nil when there's
    /// no valid pair of numbers, which logs the QBank without a score.
    public static func parseScore(_ text: String?) -> QBankResult? {
        guard let text else { return nil }
        let numbers = text.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard numbers.count >= 2, numbers[1] > 0, numbers[0] <= numbers[1] else { return nil }
        return QBankResult(correct: numbers[0], total: numbers[1])
    }

    /// Removes the "Closed Marrow?" prompt once it's been answered elsewhere.
    public static func clearDelivered() {
        #if os(iOS)
        FocusTimerNotifications.clearDelivered()
        #else
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [timesUpID, cappedID, marrowID])
        #endif
    }

    #if !os(iOS)
    private static func add(id: String, content: UNNotificationContent, after seconds: TimeInterval) {
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, seconds), repeats: false)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: trigger), withCompletionHandler: nil)
    }
    #endif
}

/// What the "Marrow Closed" Shortcuts action does: asks about the timer
/// running on this device, if it's a video or QBank one. The Live Activity
/// asks, with its buttons showing; only where there's none (an iPad, or
/// Live Activities off) does a notification ask instead.
public enum FocusMarrowCheck {
    /// Returns the timer it asked about, or nil when there was nothing to ask.
    @discardableResult
    public static func run() async -> ActiveFocus? {
        guard let active = FocusLocalStore.loadRecord()?.active,
              active.kind == .video || active.kind == .qbank
        else { return nil }
        if await FocusLiveActivities.ask(active) { return active }
        FocusNotifications.postMarrowClosed(active)
        return active
    }
}
