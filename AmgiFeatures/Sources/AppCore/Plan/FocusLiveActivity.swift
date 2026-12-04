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

        public init(countStart: Date?, capDate: Date?, pausedElapsed: TimeInterval, plannedSeconds: TimeInterval, isPaused: Bool, askFinished: Bool = false) {
            self.countStart = countStart
            self.capDate = capDate
            self.pausedElapsed = pausedElapsed
            self.plannedSeconds = plannedSeconds
            self.isPaused = isPaused
            self.askFinished = askFinished
        }

        /// Elapsed against planned at `now`, 0…1.
        public func fraction(at now: Date = Date()) -> Double {
            guard plannedSeconds > 0 else { return 0 }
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
        let content = ActivityContent(state: active.activityState(at: now), staleDate: nil)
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
        let content = ActivityContent(state: active.activityState(), staleDate: nil)
        let alert = AlertConfiguration(
            title: "Closed Marrow?",
            body: "Did you finish \(active.title)?",
            sound: .default
        )
        await activity.update(content, alertConfiguration: alert)
        return true
    }
}

/// "Mark Watched" on the Live Activity: logs the session, marks the video
/// watched and stops the timer, without opening the app.
public struct FocusMarkWatchedIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Mark Watched"
    public static let isDiscoverable = false

    public init() {}

    public func perform() async throws -> some IntentResult {
        FocusLocalStore.finishLocally(markDone: true)
        await FocusLiveActivities.sync(nil)
        await FocusHooks.runLocalChange()
        return .result()
    }
}

/// "Not Now" on the Live Activity: back to the running timer.
public struct FocusNotNowIntent: LiveActivityIntent {
    public static let title: LocalizedStringResource = "Not Now"
    public static let isDiscoverable = false

    public init() {}

    public func perform() async throws -> some IntentResult {
        FocusLocalStore.pendingAsk = nil
        await FocusLiveActivities.sync(FocusLocalStore.loadRecord()?.active)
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
            await FocusLiveActivities.sync(nil)
            return .result()
        }
        let changed = active.isStopped(at: now) ? active.settled(at: now).resumed(at: now) : active.paused(at: now)
        FocusLocalStore.saveRecord(ActiveFocusRecord(active: changed, updatedAt: now))
        await FocusLiveActivities.sync(changed)
        await FocusHooks.runLocalChange()
        return .result()
    }
}
#endif
