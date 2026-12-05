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

    /// The next step (Video, QBank, or Flashcards) for either a single system
    /// or a whole tracked subject (`isSubjectLevel == true`).
    public struct SystemNextItem: Sendable, Equatable, Identifiable {
        public var systemID: String
        public var subjectID: String
        public var subjectName: String
        public var systemName: String
        public var chapterID: String
        public var chapterName: String
        public var nextKind: PlanItemKind
        public var videoDone: Bool
        public var qbankDone: Bool
        public var flashcardsDone: Bool
        public var hasCards: Bool
        public var lastActivity: Date?
        public var isSubjectLevel: Bool

        public var id: String { isSubjectLevel ? "subject::\(subjectID)" : systemID }

        public init(
            systemID: String,
            subjectID: String,
            subjectName: String,
            systemName: String,
            chapterID: String,
            chapterName: String,
            nextKind: PlanItemKind,
            videoDone: Bool,
            qbankDone: Bool,
            flashcardsDone: Bool,
            hasCards: Bool,
            lastActivity: Date?,
            isSubjectLevel: Bool = false
        ) {
            self.systemID = systemID
            self.subjectID = subjectID
            self.subjectName = subjectName
            self.systemName = systemName
            self.chapterID = chapterID
            self.chapterName = chapterName
            self.nextKind = nextKind
            self.videoDone = videoDone
            self.qbankDone = qbankDone
            self.flashcardsDone = flashcardsDone
            self.hasCards = hasCards
            self.lastActivity = lastActivity
            self.isSubjectLevel = isSubjectLevel
        }
    }

    /// What comes next immediately after working on `chapterID` (either its
    /// remaining steps like QBank / Flashcards, or the next chapter's Video
    /// once the whole chapter is done).
    public struct ChapterNextStep: Sendable, Equatable {
        public var completedChapterID: String
        public var completedChapterName: String
        public var subjectName: String
        public var systemName: String
        public var remainingKinds: [PlanItemKind]
        public var nextChapterID: String?
        public var nextChapterName: String?

        public init(
            completedChapterID: String,
            completedChapterName: String,
            subjectName: String,
            systemName: String,
            remainingKinds: [PlanItemKind],
            nextChapterID: String?,
            nextChapterName: String?
        ) {
            self.completedChapterID = completedChapterID
            self.completedChapterName = completedChapterName
            self.subjectName = subjectName
            self.systemName = systemName
            self.remainingKinds = remainingKinds
            self.nextChapterID = nextChapterID
            self.nextChapterName = nextChapterName
        }
    }

    private static func requiredSteps(for chapter: PlanChapter, chapterHasCards: (PlanChapter) -> Bool) -> [PlanItemKind] {
        var steps: [PlanItemKind] = [.video, .qbank]
        if chapterHasCards(chapter) {
            steps.append(.flashcards)
        }
        return steps
    }

    /// One upcoming task (Video, QBank, or Flashcards) per active/pinned system
    /// plus a dedicated row per whole-tracked subject in `trackedSubjectIDs`.
    public static func nextPerSystem(
        in state: PlanState,
        chapterHasCards: (PlanChapter) -> Bool = { $0.tag != nil }
    ) -> [SystemNextItem] {
        let trackedSubjectOrder = Dictionary(
            state.settings.trackedSubjectIDs.enumerated().map { ($1, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let trackedOrder = Dictionary(
            state.settings.trackedSystemIDs.enumerated().map { ($1, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let hidden = Set(state.settings.hiddenSystemIDs)

        struct Candidate {
            var item: SystemNextItem
            var trackedIndex: Int?
            var syllabusOrder: Int
        }

        var candidates: [Candidate] = []
        var syllabusOrder = 0

        for subject in state.syllabus.subjects {
            if let subjectTrackedIdx = trackedSubjectOrder[subject.id] {
                let subjectOrder = syllabusOrder
                var subjectLastActivity: Date?
                var bestInProgress: (system: PlanSystem, chapter: PlanChapter, progress: ChapterProgress, nextKind: PlanItemKind, hasCards: Bool, date: Date?)?
                var firstUndone: (system: PlanSystem, chapter: PlanChapter, progress: ChapterProgress, nextKind: PlanItemKind, hasCards: Bool)?

                for system in subject.systems {
                    for chapter in system.chapters {
                        let p = state.progress[chapter.id]
                        let dates = [p.video, p.qbank, p.flashcards].compactMap { $0 }
                        if let latest = dates.max(), subjectLastActivity.map({ latest > $0 }) ?? true {
                            subjectLastActivity = latest
                        }
                        let hasCards = chapterHasCards(chapter)
                        let steps = requiredSteps(for: chapter) { _ in hasCards }
                        guard let nextKind = steps.first(where: { !p.isDone($0) }) else { continue }
                        let anyDone = steps.contains { p.isDone($0) }

                        if anyDone {
                            let latest = dates.max()
                            if let existing = bestInProgress {
                                if let l = latest, existing.date.map({ l > $0 }) ?? true {
                                    bestInProgress = (system, chapter, p, nextKind, hasCards, latest)
                                }
                            } else {
                                bestInProgress = (system, chapter, p, nextKind, hasCards, latest)
                            }
                        } else if firstUndone == nil {
                            firstUndone = (system, chapter, p, nextKind, hasCards)
                        }
                    }
                }

                if let chosen = bestInProgress.map({ ($0.system, $0.chapter, $0.progress, $0.nextKind, $0.hasCards) }) ?? firstUndone {
                    candidates.append(
                        Candidate(
                            item: SystemNextItem(
                                systemID: chosen.0.id,
                                subjectID: subject.id,
                                subjectName: subject.name,
                                systemName: chosen.0.name,
                                chapterID: chosen.1.id,
                                chapterName: chosen.1.name,
                                nextKind: chosen.3,
                                videoDone: chosen.2.isDone(.video),
                                qbankDone: chosen.2.isDone(.qbank),
                                flashcardsDone: chosen.2.isDone(.flashcards),
                                hasCards: chosen.4,
                                lastActivity: subjectLastActivity,
                                isSubjectLevel: true
                            ),
                            trackedIndex: subjectTrackedIdx,
                            syllabusOrder: subjectOrder
                        )
                    )
                }
            }

            for system in subject.systems {
                defer { syllabusOrder += 1 }
                guard !hidden.contains(system.id) else { continue }

                var hasActivity = false
                var systemLastActivity: Date?

                // Search for an in-progress chapter first (most recently active),
                // then fall back to the first undone chapter in system order.
                var bestInProgress: (chapter: PlanChapter, progress: ChapterProgress, nextKind: PlanItemKind, hasCards: Bool, date: Date?)?
                var firstUndone: (chapter: PlanChapter, progress: ChapterProgress, nextKind: PlanItemKind, hasCards: Bool)?

                for chapter in system.chapters {
                    let p = state.progress[chapter.id]
                    let dates = [p.video, p.qbank, p.flashcards].compactMap { $0 }
                    if let latest = dates.max() {
                        hasActivity = true
                        if systemLastActivity.map({ latest > $0 }) ?? true {
                            systemLastActivity = latest
                        }
                    }

                    let hasCards = chapterHasCards(chapter)
                    let steps = requiredSteps(for: chapter) { _ in hasCards }
                    guard let nextKind = steps.first(where: { !p.isDone($0) }) else { continue }
                    let anyDone = steps.contains { p.isDone($0) }

                    if anyDone {
                        let latest = dates.max()
                        if let existing = bestInProgress {
                            if let l = latest, existing.date.map({ l > $0 }) ?? true {
                                bestInProgress = (chapter, p, nextKind, hasCards, latest)
                            }
                        } else {
                            bestInProgress = (chapter, p, nextKind, hasCards, latest)
                        }
                    } else if firstUndone == nil {
                        firstUndone = (chapter, p, nextKind, hasCards)
                    }
                }

                let isTracked = trackedOrder[system.id] != nil
                guard hasActivity || isTracked else { continue }

                let chosen: (chapter: PlanChapter, progress: ChapterProgress, nextKind: PlanItemKind, hasCards: Bool)
                if let inProgress = bestInProgress {
                    chosen = (inProgress.chapter, inProgress.progress, inProgress.nextKind, inProgress.hasCards)
                } else if let undone = firstUndone {
                    chosen = undone
                } else {
                    continue
                }

                candidates.append(
                    Candidate(
                        item: SystemNextItem(
                            systemID: system.id,
                            subjectID: subject.id,
                            subjectName: subject.name,
                            systemName: system.name,
                            chapterID: chosen.chapter.id,
                            chapterName: chosen.chapter.name,
                            nextKind: chosen.nextKind,
                            videoDone: chosen.progress.isDone(.video),
                            qbankDone: chosen.progress.isDone(.qbank),
                            flashcardsDone: chosen.progress.isDone(.flashcards),
                            hasCards: chosen.hasCards,
                            lastActivity: systemLastActivity,
                            isSubjectLevel: false
                        ),
                        trackedIndex: trackedOrder[system.id],
                        syllabusOrder: syllabusOrder
                    )
                )
            }
        }

        return candidates.sorted { a, b in
            switch (a.item.lastActivity, b.item.lastActivity) {
            case (let da?, let db?) where da != db:
                return da > db
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            default:
                break
            }
            switch (a.trackedIndex, b.trackedIndex) {
            case (let ia?, let ib?) where ia != ib:
                return ia < ib
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            default:
                return a.syllabusOrder < b.syllabusOrder
            }
        }
        .map(\.item)
    }

    /// Computes what comes next after finishing or updating `chapterID`.
    public static func nextStepAfterFinishing(
        chapterID: String,
        in state: PlanState,
        chapterHasCards: (PlanChapter) -> Bool = { $0.tag != nil }
    ) -> ChapterNextStep? {
        guard let loc = state.syllabus.location(of: chapterID) else { return nil }
        let p = state.progress[chapterID]
        let steps = requiredSteps(for: loc.chapter, chapterHasCards: chapterHasCards)
        let remaining = steps.filter { !p.isDone($0) }

        var nextChapterID: String?
        var nextChapterName: String?
        if remaining.isEmpty {
            let chapters = loc.system.chapters
            if let idx = chapters.firstIndex(where: { $0.id == chapterID }) {
                let tail = chapters[(idx + 1)...]
                let head = chapters[..<idx]
                let ordered = Array(tail) + Array(head)
                if let next = ordered.first(where: { ch in
                    let cp = state.progress[ch.id]
                    return requiredSteps(for: ch, chapterHasCards: chapterHasCards).contains { !cp.isDone($0) }
                }) {
                    nextChapterID = next.id
                    nextChapterName = next.name
                }
            }
            if nextChapterID == nil {
                // Fall back to next unfinished chapter in the same subject.
                if let sysIdx = loc.subject.systems.firstIndex(where: { $0.id == loc.system.id }) {
                    let laterSystems = loc.subject.systems[(sysIdx + 1)...]
                    outer: for system in laterSystems {
                        for ch in system.chapters {
                            let cp = state.progress[ch.id]
                            if requiredSteps(for: ch, chapterHasCards: chapterHasCards).contains(where: { !cp.isDone($0) }) {
                                nextChapterID = ch.id
                                nextChapterName = ch.name
                                break outer
                            }
                        }
                    }
                }
            }
        }

        return ChapterNextStep(
            completedChapterID: chapterID,
            completedChapterName: loc.chapter.name,
            subjectName: loc.subject.name,
            systemName: loc.system.name,
            remainingKinds: remaining,
            nextChapterID: nextChapterID,
            nextChapterName: nextChapterName
        )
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
