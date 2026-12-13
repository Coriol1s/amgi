//
//  BreakAlarmScheduler.swift
//  AppShared
//
//  Schedules native iOS 26+ AlarmKit break-end alarms with deterministic per-task
//  UUIDs, falling back quietly when AlarmKit is unavailable or unauthorized.
//

import AppCore
public import Foundation
import OSLog
public import SwiftUI
import Theme
#if os(iOS) && canImport(AlarmKit)
import AlarmKit
#endif

#if os(iOS) && canImport(AlarmKit)
@available(iOS 26.0, *)
nonisolated private struct VitalsBreakAlarmMetadata: AlarmMetadata, Hashable, Sendable {
    var taskID: String
    var title: String
    var nextUpTitle: String?

    init(taskID: String, title: String, nextUpTitle: String? = nil) {
        self.taskID = taskID
        self.title = title
        self.nextUpTitle = nextUpTitle
    }
}
#endif

@MainActor
public enum BreakAlarmScheduler {
    public struct ScheduledBreakItem: Sendable, Equatable {
        public var taskID: String
        public var title: String
        public var endDate: Date
        public var nextUpTitle: String?

        public init(taskID: String, title: String, endDate: Date, nextUpTitle: String? = nil) {
            self.taskID = taskID
            self.title = title
            self.endDate = endDate
            self.nextUpTitle = nextUpTitle
        }
    }

    private static let uuidMapKey = "vitals.plan.breakAlarmUUIDs"
    private static let signatureMapKey = "vitals.plan.breakAlarmSignatures"
    private static var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    public static func requestAuthorizationIfNeeded() async {
        guard !isRunningTests else { return }
        #if os(iOS) && canImport(AlarmKit)
        if #available(iOS 26.0, *) {
            let manager = AlarmManager.shared
            guard manager.authorizationState == .notDetermined else { return }
            do {
                _ = try await manager.requestAuthorization()
            } catch {
                Log.plan.info("AlarmKit authorization unavailable: \(error.localizedDescription)")
            }
        }
        #endif
    }

    /// Why the last sync couldn't set an alarm, in words for the person. Nil when it went well.
    public private(set) static var lastProblem: String?
    private static var syncChain: Task<Void, Never>?

    /// Sets the alarms for the breaks that are running. Calls queue up one after another, so a
    /// slower, older call can't cancel an alarm a newer one has just set.
    public static func sync(
        breaks: [ScheduledBreakItem],
        now: Date = Date(),
        tintColor: Color? = nil
    ) async {
        let previous = syncChain
        let task = Task { @MainActor in
            await previous?.value
            await performSync(breaks: breaks, now: now, tintColor: tintColor)
        }
        syncChain = task
        await task.value
    }

    private static func performSync(
        breaks: [ScheduledBreakItem],
        now: Date,
        tintColor: Color?
    ) async {
        guard !isRunningTests else { return }
        lastProblem = nil
        #if os(iOS) && canImport(AlarmKit)
        guard #available(iOS 26.0, *) else { return }
        let manager = AlarmManager.shared
        let upcoming = breaks
            .filter { $0.endDate > now }
            .sorted { $0.endDate < $1.endDate }
            .prefix(8)

        var uuidMap = loadMap(forKey: uuidMapKey)
        var signatureMap = loadMap(forKey: signatureMapKey)
        let activeIDs = Set(upcoming.map(\.taskID))

        for (taskID, uuidString) in uuidMap where !activeIDs.contains(taskID) {
            if let uuid = UUID(uuidString: uuidString) {
                try? manager.cancel(id: uuid)
            }
            uuidMap.removeValue(forKey: taskID)
            signatureMap.removeValue(forKey: taskID)
        }

        guard !upcoming.isEmpty else {
            saveMap(uuidMap, forKey: uuidMapKey)
            saveMap(signatureMap, forKey: signatureMapKey)
            return
        }

        if manager.authorizationState == .notDetermined {
            do {
                _ = try await manager.requestAuthorization()
            } catch {
                Log.plan.info("AlarmKit authorization unavailable: \(error.localizedDescription)")
                lastProblem = "The break alarm couldn't ask for permission."
                saveMap(uuidMap, forKey: uuidMapKey)
                saveMap(signatureMap, forKey: signatureMapKey)
                return
            }
        }

        guard manager.authorizationState == .authorized else {
            lastProblem = "Alarms are off for Vitals. Turn them on in Settings to hear the break end."
            saveMap(uuidMap, forKey: uuidMapKey)
            saveMap(signatureMap, forKey: signatureMapKey)
            return
        }

        let liveIDs = Set(((try? manager.alarms) ?? []).map(\.id))
        let resolvedTint = tintColor ?? ThemeManager.shared.palette(for: .light).accent
        let buttonTextColor = Color(red: 1, green: 1, blue: 1)

        for item in upcoming {
            let uuid: UUID
            if let existing = uuidMap[item.taskID], let parsed = UUID(uuidString: existing) {
                uuid = parsed
            } else {
                uuid = UUID()
                uuidMap[item.taskID] = uuid.uuidString
            }

            let label = item.nextUpTitle.map { "Break Over · Next: \($0)" } ?? "Break Over — Time to Study"
            let signature = "\(Int(item.endDate.timeIntervalSince1970))|\(label)"
            if signatureMap[item.taskID] == signature && liveIDs.contains(uuid) {
                continue
            }

            try? manager.cancel(id: uuid)
            let alertTitle = LocalizedStringResource(stringLiteral: label)
            let alert: AlarmPresentation.Alert
            if #available(iOS 26.1, *) {
                alert = AlarmPresentation.Alert(title: alertTitle)
            } else {
                let stopButton = AlarmButton(
                    text: LocalizedStringResource(stringLiteral: "Open Vitals"),
                    textColor: buttonTextColor,
                    systemImageName: "sparkles"
                )
                alert = AlarmPresentation.Alert(title: alertTitle, stopButton: stopButton)
            }

            let attributes = AlarmAttributes<VitalsBreakAlarmMetadata>(
                presentation: AlarmPresentation(alert: alert),
                metadata: VitalsBreakAlarmMetadata(
                    taskID: item.taskID,
                    title: item.title,
                    nextUpTitle: item.nextUpTitle
                ),
                tintColor: resolvedTint
            )
            let configuration = AlarmManager.AlarmConfiguration<VitalsBreakAlarmMetadata>.alarm(
                schedule: .fixed(item.endDate),
                attributes: attributes
            )

            do {
                _ = try await manager.schedule(id: uuid, configuration: configuration)
                signatureMap[item.taskID] = signature
            } catch {
                Log.plan.info("Couldn't schedule AlarmKit break alarm: \(error.localizedDescription)")
                lastProblem = "iOS wouldn't set the break alarm (\(error.localizedDescription))."
            }
        }

        saveMap(uuidMap, forKey: uuidMapKey)
        saveMap(signatureMap, forKey: signatureMapKey)
        #else
        _ = (breaks, now, tintColor)
        #endif
    }

    public static func cancel(taskID: String) {
        guard !isRunningTests else { return }
        #if os(iOS) && canImport(AlarmKit)
        guard #available(iOS 26.0, *) else { return }
        var uuidMap = loadMap(forKey: uuidMapKey)
        var signatureMap = loadMap(forKey: signatureMapKey)
        if let raw = uuidMap.removeValue(forKey: taskID), let uuid = UUID(uuidString: raw) {
            try? AlarmManager.shared.cancel(id: uuid)
        }
        signatureMap.removeValue(forKey: taskID)
        saveMap(uuidMap, forKey: uuidMapKey)
        saveMap(signatureMap, forKey: signatureMapKey)
        #else
        _ = taskID
        #endif
    }

    private static func loadMap(forKey key: String) -> [String: String] {
        (AppGroup.defaults.dictionary(forKey: key) as? [String: String]) ?? [:]
    }

    private static func saveMap(_ map: [String: String], forKey key: String) {
        AppGroup.defaults.set(map, forKey: key)
    }
}
