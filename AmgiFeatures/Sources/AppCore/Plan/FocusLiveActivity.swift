//
//  FocusLiveActivity.swift
//  AppCore
//
//  The study timer's Live Activity: its attributes (shared by the app, which
//  starts it, and the widget extension, which draws it), the code that keeps
//  it in step with the timer, and the Pause/Resume button's intent.
//  iOS only: there is no ActivityKit on watchOS.
//

#if os(iOS)
public import ActivityKit
public import AppIntents
public import Foundation
import OSLog
import Synchronization
import UserNotifications

public struct FocusActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable, Sendable {
        /// Running: what the self-updating timer counts up from.
        public var countStart: Date?
        /// Running: when the timer stops at the cap.
        public var capDate: Date?
        /// Paused: the elapsed time to show.
        public var pausedElapsed: TimeInterval
        public var plannedSeconds: TimeInterval
        public var isPaused: Bool
        /// Showing "Closed Marrow? Did you finish?" in place of the timer.
        public var askFinished: Bool
        /// Finished: what to say in place of the timer, e.g. "Logged 42m". Optional, so an
        /// activity started by an older version still decodes.
        public var doneNote: String?

        public init(countStart: Date?, capDate: Date?, pausedElapsed: TimeInterval, plannedSeconds: TimeInterval, isPaused: Bool, askFinished: Bool = false, doneNote: String? = nil) {
            self.countStart = countStart
            self.capDate = capDate
            self.pausedElapsed = pausedElapsed
            self.plannedSeconds = plannedSeconds
            self.isPaused = isPaused
            self.askFinished = askFinished
            self.doneNote = doneNote
        }

        /// Maximum seconds counted before auto-pausing (2× planned).
        public var capSeconds: TimeInterval {
            plannedSeconds * ActiveFocus.capMultiplier
        }

        /// Paused by hand, settled at the cap, or past `staleDate` (`capDate`).
        public func isEffectivelyStopped(isStale: Bool) -> Bool {
            isPaused || isStale
        }

        /// Stopped because it reached twice the planned time.
        public func isCapped(isStale: Bool) -> Bool {
            isStale || (isPaused && capSeconds > 0 && pausedElapsed >= capSeconds)
        }

        /// Static elapsed seconds to render when stopped: `capSeconds` when
        /// `isStale` fired on a running timer, otherwise `pausedElapsed`.
        public func displayedElapsed(isStale: Bool) -> TimeInterval {
            if isPaused { return pausedElapsed }
            return isStale ? capSeconds : pausedElapsed
        }

        /// Elapsed against planned at `now`, 0…1.
        public func fraction(at now: Date = Date(), isStale: Bool = false) -> Double {
            guard plannedSeconds > 0 else { return 0 }
            if isStale && !isPaused { return 1 }
            if let countStart, !isPaused {
                return min(1, max(0, now.timeIntervalSince(countStart)) / plannedSeconds)
            }
            return min(1, pausedElapsed / plannedSeconds)
        }
    }

    public var sessionID: String
    public var title: String
    public var subjectName: String?
    public var kindTitle: String?
    public var colorHex: String?
    /// `PlanItemKind` raw value: decides Mark Watched or Log Score.
    public var kindRaw: String?

    public init(sessionID: String, title: String, subjectName: String?, kindTitle: String?, colorHex: String?, kindRaw: String? = nil) {
        self.sessionID = sessionID
        self.title = title
        self.subjectName = subjectName
        self.kindTitle = kindTitle
        self.colorHex = colorHex
        self.kindRaw = kindRaw
    }

    public var isQBank: Bool { kindRaw == PlanItemKind.qbank.rawValue }
}

public extension ActiveFocus {
    var activityAttributes: FocusActivityAttributes {
        FocusActivityAttributes(
            sessionID: id,
            title: title,
            subjectName: subjectName,
            kindTitle: kind?.title,
            colorHex: colorHex,
            kindRaw: kind?.rawValue
        )
    }

    func activityState(at now: Date = Date()) -> FocusActivityAttributes.ContentState {
        let s = settled(at: now)
        return FocusActivityAttributes.ContentState(
            countStart: s.countStart,
            capDate: s.capDate,
            pausedElapsed: s.elapsed(at: now),
            plannedSeconds: s.plannedSeconds,
            isPaused: s.isPaused,
            askFinished: FocusLocalStore.pendingAsk == id
        )
    }
}

/// Schedules and cancels the timer's local "Time's up" and "Timer paused (2×)"
/// notifications. Kept in `AppCore` so `LiveActivityIntent`s can update
/// notifications directly even on a cold launch or in the widget extension
/// when `FocusHooks.localChange` is nil.
public enum FocusTimerNotifications {
    public enum Category {
        public static let timesUp = "vitals.focus.timesUp"
        public static let capped = "vitals.focus.capped"
        public static let marrowVideo = "vitals.focus.marrow.video"
        public static let marrowQBank = "vitals.focus.marrow.qbank"
    }

    public struct ScheduledSpec: Equatable, Sendable {
        public var id: String
        public var title: String
        public var body: String
        public var categoryIdentifier: String
        public var delay: TimeInterval
        public var isTimeSensitive: Bool

        public init(id: String, title: String, body: String, categoryIdentifier: String, delay: TimeInterval, isTimeSensitive: Bool) {
            self.id = id
            self.title = title
            self.body = body
            self.categoryIdentifier = categoryIdentifier
            self.delay = delay
            self.isTimeSensitive = isTimeSensitive
        }
    }

    public enum Event: Equatable, Sendable {
        case scheduled([ScheduledSpec])
        case clearedDelivered
    }

    public static let timesUpID = "vitals.focus.timesUp"
    public static let cappedID = "vitals.focus.capped"
    public static let marrowID = "vitals.focus.marrow"

    private static let observerStorage = Mutex<(@Sendable (Event) -> Void)?>(nil)

    package static func setTestObserver(_ observer: (@Sendable (Event) -> Void)?) {
        observerStorage.withLock { $0 = observer }
    }

    public static func specs(for active: ActiveFocus?, now: Date = Date()) -> [ScheduledSpec] {
        guard let active, !active.isStopped(at: now) else { return [] }
        let elapsed = active.elapsed(at: now)
        var result: [ScheduledSpec] = []
        if active.plannedSeconds - elapsed > 1 {
            result.append(ScheduledSpec(
                id: timesUpID,
                title: "Time's up: \(active.title)",
                body: "You planned \(FocusFormat.duration(active.plannedSeconds)). Finish and log it, or keep going.",
                categoryIdentifier: Category.timesUp,
                delay: active.plannedSeconds - elapsed,
                isTimeSensitive: true
            ))
        }
        if active.cap - elapsed > 1 {
            result.append(ScheduledSpec(
                id: cappedID,
                title: "Timer paused: \(active.title)",
                body: "It ran to twice the planned time, so Vitals stopped it at \(FocusFormat.duration(active.cap)). Still studying? Open Vitals to resume or finish.",
                categoryIdentifier: Category.capped,
                delay: active.cap - elapsed,
                isTimeSensitive: false
            ))
        }
        return result
    }

    public static func schedule(for active: ActiveFocus?, now: Date = Date()) {
        let planned = specs(for: active, now: now)
        let observer = observerStorage.withLock { $0 }
        observer?(.scheduled(planned))
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [timesUpID, cappedID])
        for spec in planned {
            let content = UNMutableNotificationContent()
            content.title = spec.title
            content.body = spec.body
            content.sound = .default
            content.categoryIdentifier = spec.categoryIdentifier
            if spec.isTimeSensitive { content.interruptionLevel = .timeSensitive }
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, spec.delay), repeats: false)
            center.add(UNNotificationRequest(identifier: spec.id, content: content, trigger: trigger), withCompletionHandler: nil)
        }
    }

    public static func clearDelivered() {
        let observer = observerStorage.withLock { $0 }
        observer?(.clearedDelivered)
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [timesUpID, cappedID, marrowID])
    }
}

/// Starts, updates and ends the timer's Live Activity.
public enum FocusLiveActivities {
    /// Makes the Live Activity show `active`: updates the one for this
    /// session, starts one when there's none (only possible while the app is
    /// in front), and ends any left over from other sessions.
    public static func sync(_ active: ActiveFocus?) async {
        let now = Date()
        var current: Activity<FocusActivityAttributes>?
        for activity in Activity<FocusActivityAttributes>.activities {
            if let active, activity.attributes.sessionID == active.id, current == nil {
                current = activity
            } else {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
        guard let active else { return }
        let s = active.settled(at: now)
        let content = ActivityContent(state: s.activityState(at: now), staleDate: s.capDate)
        if let current {
            await current.update(content)
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        do {
            _ = try Activity.request(attributes: active.activityAttributes, content: content, pushType: nil)
        } catch {
            Log.plan.error("Live Activity not started: \(error)")
        }
    }
}

public extension FocusLiveActivities {
    /// "Closed Marrow?": turns this session's Live Activity into the
    /// question, with an alert that wakes the screen and opens the Dynamic
    /// Island. Returns false when there's no Live Activity to show it in
    /// (an iPad, or Live Activities switched off).
    static func ask(_ active: ActiveFocus) async -> Bool {
        FocusLocalStore.pendingAsk = active.id
        guard let activity = Activity<FocusActivityAttributes>.activities.first(where: { $0.attributes.sessionID == active.id }) else {
            return false
        }
        let now = Date()
        let s = active.settled(at: now)
        let content = ActivityContent(state: s.activityState(at: now), staleDate: s.capDate)
        let alert = AlertConfiguration(
            title: "Closed Marrow?",
            body: "Did you finish \(active.title)?",
            sound: .default
        )
        await activity.update(content, alertConfiguration: alert)
        return true
    }
}

public extension FocusLiveActivities {
    /// Turns a finished timer's Live Activity into "Logged 42m" with a full ring. Returns false
    /// when there's none to change.
    static func showDone(_ finished: ActiveFocus, seconds: TimeInterval) async -> Bool {
        guard let activity = Activity<FocusActivityAttributes>.activities.first(where: { $0.attributes.sessionID == finished.id }) else {
            return false
        }
        await activity.update(ActivityContent(state: doneState(finished, seconds: seconds), staleDate: nil))
        return true
    }

    /// Ends it, leaving the finished view on the Lock Screen for a few more seconds.
    static func endDone(_ finished: ActiveFocus, seconds: TimeInterval) async {
        for activity in Activity<FocusActivityAttributes>.activities where activity.attributes.sessionID == finished.id {
            await activity.end(
                ActivityContent(state: doneState(finished, seconds: seconds), staleDate: nil),
                dismissalPolicy: .after(Date().addingTimeInterval(5))
            )
        }
    }

    private static func doneState(_ finished: ActiveFocus, seconds: TimeInterval) -> FocusActivityAttributes.ContentState {
        FocusActivityAttributes.ContentState(
            countStart: nil,
            capDate: nil,
            pausedElapsed: seconds,
            plannedSeconds: finished.plannedSeconds,
            isPaused: true,
            doneNote: "Logged \(FocusFormat.duration(seconds))"
        )
    }
}

/// "Mark Watched" on the Live Activity: logs the session, marks the video
/// watched and stops the timer, without opening the app.
public struct FocusMarkWatchedIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Mark Watched"
    public static let isDiscoverable = false

    public init() {}

    public func perform() async throws -> some IntentResult {
        let now = Date()
        let finished = FocusLocalStore.finishLocally(markDone: true, now: now)
        FocusTimerNotifications.schedule(for: nil, now: now)
        FocusTimerNotifications.clearDelivered()
        if let finished, var snapshot = PlanWidgetSnapshotStore.read() {
            if let chapterID = finished.chapterID, let kind = finished.kind {
                snapshot.applyMark(chapterID: chapterID, kind: kind, now: now)
            } else {
                snapshot.applyTaskTick(taskID: finished.taskID, now: now)
            }
            try? PlanWidgetSnapshotStore.write(snapshot)
        }
        guard let finished, RewardSettings.load().isOn else {
            await FocusLiveActivities.sync(nil)
            await FocusHooks.runLocalChange()
            return .result()
        }
        let seconds = finished.session(endingAt: now).activeSeconds
        // The full card waits until Vitals is next opened.
        PendingRewards.append(PendingReward(focus: finished, seconds: seconds, date: now))
        let isShowing = await FocusLiveActivities.showDone(finished, seconds: seconds)
        await FocusHooks.runLocalChange()
        if isShowing {
            try? await Task.sleep(for: .seconds(2))
            await FocusLiveActivities.endDone(finished, seconds: seconds)
        } else {
            await FocusLiveActivities.sync(nil)
        }
        return .result()
    }
}

/// "Not Now" on the Live Activity: back to the running timer.
public struct FocusNotNowIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Not Now"
    public static let isDiscoverable = false

    public init() {}

    public func perform() async throws -> some IntentResult {
        let now = Date()
        FocusLocalStore.pendingAsk = nil
        let active = FocusLocalStore.loadRecord()?.active
        FocusTimerNotifications.schedule(for: active, now: now)
        FocusTimerNotifications.clearDelivered()
        await FocusLiveActivities.sync(active)
        await FocusHooks.runLocalChange()
        return .result()
    }
}

/// Pauses or resumes this device's timer from the Live Activity. A
/// `LiveActivityIntent` runs in the app's process, so after changing the
/// local copy it asks the app to save and sync the change.
public struct FocusPauseResumeIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Pause or Resume Study Timer"
    public static let isDiscoverable = false

    public init() {}

    public func perform() async throws -> some IntentResult {
        let now = Date()
        guard let record = FocusLocalStore.loadRecord(), let active = record.active else {
            FocusTimerNotifications.schedule(for: nil, now: now)
            FocusTimerNotifications.clearDelivered()
            await FocusLiveActivities.sync(nil)
            return .result()
        }
        let changed = active.isStopped(at: now) ? active.settled(at: now).resumed(at: now) : active.paused(at: now)
        FocusLocalStore.saveRecord(ActiveFocusRecord(active: changed, updatedAt: now))
        FocusTimerNotifications.schedule(for: changed, now: now)
        await FocusLiveActivities.sync(changed)
        await FocusHooks.runLocalChange()
        return .result()
    }
}
#endif
