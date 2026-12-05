//
//  PlanLaunchCache.swift
//  PlanFeature
//
//  A copy of what the Plan and Calendar tabs last showed, kept on the phone
//  so a cold launch draws them straight away instead of waiting for the
//  engine. The real load replaces it a moment later.
//

import AppCore
import Foundation
import OSLog

struct PlanLaunchCache: Codable {
    /// Bump when the shape changes; an old file is then ignored.
    static let version = 2

    var version = Self.version
    var settings: PlanSettings
    var syllabus: PlanSyllabus
    var progress: PlanProgress
    var videoDurations: [String: Int] = [:]
    var tasks: PlanTaskList
    var subjectTags: SubjectTagList
    var cards: PlanCardsSummary
    var savedAt = Date()

    /// One file per profile, since each profile has its own collection.
    private static func url(profile: String) -> URL {
        let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppGroup.identifier)
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let safe = profile.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return base.appendingPathComponent("plan-launch-cache-\(safe.isEmpty ? "default" : safe).json")
    }

    static func read(profile: String) -> PlanLaunchCache? {
        guard let data = try? Data(contentsOf: url(profile: profile)),
              let cache = try? JSONDecoder().decode(PlanLaunchCache.self, from: data),
              cache.version == version else { return nil }
        return cache
    }

    func write(profile: String) {
        let url = Self.url(profile: profile)
        let copy = self
        // Off the main thread: the file can be a few hundred KB.
        Task.detached(priority: .utility) {
            do {
                try JSONEncoder().encode(copy).write(to: url, options: .atomic)
            } catch {
                Logger(subsystem: "com.amgiapp", category: "plan").error("Plan cache not written: \(error)")
            }
        }
    }
}
