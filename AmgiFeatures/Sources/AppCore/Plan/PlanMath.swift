//
//  PlanMath.swift
//  AppCore
//
//  Pure calculations over a `PlanState`: completion totals, what comes
//  next, pace against the target date, today's counts and the streak.
//

public import Foundation

public struct PlanTally: Sendable, Equatable {
    public var chapters: Int
    public var videos: Int
    public var qbanks: Int
    public var complete: Int

    public init(chapters: Int = 0, videos: Int = 0, qbanks: Int = 0, complete: Int = 0) {
        self.chapters = chapters
        self.videos = videos
        self.qbanks = qbanks
        self.complete = complete
    }

    public var fraction: Double {
        guard chapters > 0 else { return 0 }
        // Video and QBank each count for half a chapter.
        return Double(videos + qbanks) / Double(chapters * 2)
    }
}

public enum PlanPaceStatus: Sendable, Equatable {
    case noTarget
    case done
    case onTrack
    case slightlyBehind
    case behind
}

public struct PlanPace: Sendable, Equatable {
    public var remainingChapters: Int
    public var daysToTarget: Int?
    /// Chapters per day needed to finish by the target date.
    public var neededPerDay: Double?
    /// Chapters completed per day over the last seven days.
    public var recentPerDay: Double
    public var status: PlanPaceStatus
}

/// The next thing to do, in syllabus order.
public struct PlanNextItem: Sendable, Equatable, Codable {
    public var chapterID: String
    public var chapterName: String
    public var systemName: String
    public var subjectName: String
    public var kind: PlanItemKind

    public init(chapterID: String, chapterName: String, systemName: String, subjectName: String, kind: PlanItemKind) {
        self.chapterID = chapterID
        self.chapterName = chapterName
        self.systemName = systemName
        self.subjectName = subjectName
        self.kind = kind
    }
}

public enum PlanMath {
    public static func tally(_ chapters: [PlanChapter], progress: PlanProgress) -> PlanTally {
        var t = PlanTally(chapters: chapters.count)
        for chapter in chapters {
            let p = progress[chapter.id]
            if p.video != nil { t.videos += 1 }
            if p.qbank != nil { t.qbanks += 1 }
            if p.isComplete { t.complete += 1 }
        }
        return t
    }

    /// The first chapter whose video is unwatched, or whose QBank is undone,
    /// whichever comes first in syllabus order. QBanks for chapters already
    /// watched come before the next new video.
    public static func next(in state: PlanState, preferring kind: PlanItemKind? = nil) -> PlanNextItem? {
        var firstVideo: PlanNextItem?
        var firstQBank: PlanNextItem?
        for subject in state.syllabus.subjects {
            for system in subject.systems {
                for chapter in system.chapters {
                    let p = state.progress[chapter.id]
                    if firstQBank == nil, p.video != nil, p.qbank == nil {
                        firstQBank = PlanNextItem(chapterID: chapter.id, chapterName: chapter.name, systemName: system.name, subjectName: subject.name, kind: .qbank)
                    }
                    if firstVideo == nil, p.video == nil {
                        firstVideo = PlanNextItem(chapterID: chapter.id, chapterName: chapter.name, systemName: system.name, subjectName: subject.name, kind: .video)
                    }
                    if firstVideo != nil, firstQBank != nil { break }
                }
            }
        }
        switch kind {
        case .video: return firstVideo
        case .qbank: return firstQBank
        default: return firstQBank ?? firstVideo
        }
    }

    public static func days(from start: Date, to end: Date, calendar: Calendar = .current) -> Int {
        let a = calendar.startOfDay(for: start)
        let b = calendar.startOfDay(for: end)
        return calendar.dateComponents([.day], from: a, to: b).day ?? 0
    }

    public static func daysUntilExam(_ settings: PlanSettings, now: Date = Date()) -> Int? {
        settings.examDate.map { max(0, days(from: now, to: $0)) }
    }

    public static func pace(_ state: PlanState, now: Date = Date(), calendar: Calendar = .current) -> PlanPace {
        let chapters = state.syllabus.allChapters
        let tally = tally(chapters, progress: state.progress)
        let remaining = tally.chapters - tally.complete

        let weekAgo = calendar.date(byAdding: .day, value: -7, to: calendar.startOfDay(for: now)) ?? now
        let recent = state.progress.chapters.values.filter { ($0.completedAt ?? .distantPast) >= weekAgo }.count
        let recentPerDay = Double(recent) / 7

        guard tally.chapters > 0 else {
            return PlanPace(remainingChapters: 0, daysToTarget: nil, neededPerDay: nil, recentPerDay: 0, status: .noTarget)
        }
        if remaining == 0 {
            return PlanPace(remainingChapters: 0, daysToTarget: nil, neededPerDay: 0, recentPerDay: recentPerDay, status: .done)
        }
        guard let target = state.settings.effectiveTargetDate else {
            return PlanPace(remainingChapters: remaining, daysToTarget: nil, neededPerDay: nil, recentPerDay: recentPerDay, status: .noTarget)
        }
        let daysLeft = max(1, days(from: now, to: target, calendar: calendar))
        let needed = Double(remaining) / Double(daysLeft)
        let status: PlanPaceStatus
        if recentPerDay >= needed { status = .onTrack }
        else if recentPerDay >= needed * 0.75 { status = .slightlyBehind }
        else { status = .behind }
        return PlanPace(remainingChapters: remaining, daysToTarget: daysLeft, neededPerDay: needed, recentPerDay: recentPerDay, status: status)
    }

    /// Videos and QBanks marked done today.
    public static func today(_ progress: PlanProgress, now: Date = Date(), calendar: Calendar = .current) -> (videos: Int, qbanks: Int) {
        var videos = 0, qbanks = 0
        for p in progress.chapters.values {
            if let v = p.video, calendar.isDate(v, inSameDayAs: now) { videos += 1 }
            if let q = p.qbank, calendar.isDate(q, inSameDayAs: now) { qbanks += 1 }
        }
        return (videos, qbanks)
    }

    /// Start-of-day dates on which any plan item was marked done.
    public static func activeDays(_ progress: PlanProgress, calendar: Calendar = .current) -> Set<Date> {
        var days = Set<Date>()
        for p in progress.chapters.values {
            for date in [p.video, p.qbank, p.notes, p.flashcards].compactMap({ $0 }) {
                days.insert(calendar.startOfDay(for: date))
            }
        }
        return days
    }

    /// Consecutive active days ending today, or yesterday if today has
    /// nothing yet, so the streak doesn't read 0 every morning.
    public static func streak(activeDays: Set<Date>, now: Date = Date(), calendar: Calendar = .current) -> Int {
        var day = calendar.startOfDay(for: now)
        if !activeDays.contains(day) {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: day),
                  activeDays.contains(yesterday) else { return 0 }
            day = yesterday
        }
        var count = 0
        while activeDays.contains(day) {
            count += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return count
    }
}
