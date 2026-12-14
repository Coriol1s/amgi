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
            let independentQB = subject.usesIndependentQBank
            for system in subject.systems {
                for chapter in system.chapters {
                    let p = state.progress[chapter.id]
                    if !independentQB, firstQBank == nil, p.video != nil, p.qbank == nil {
                        firstQBank = PlanNextItem(chapterID: chapter.id, chapterName: chapter.name, systemName: system.name, subjectName: subject.name, kind: .qbank)
                    }
                    if firstVideo == nil, p.video == nil {
                        firstVideo = PlanNextItem(chapterID: chapter.id, chapterName: chapter.name, systemName: system.name, subjectName: subject.name, kind: .video)
                    }
                    if firstVideo != nil, (independentQB || firstQBank != nil) { break }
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
        public var usesIndependentQBank: Bool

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
            isSubjectLevel: Bool = false,
            usesIndependentQBank: Bool = false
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
            self.usesIndependentQBank = usesIndependentQBank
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

    private static func requiredSteps(
        for chapter: PlanChapter,
        usesIndependentQBank: Bool = false,
        chapterHasCards: (PlanChapter) -> Bool
    ) -> [PlanItemKind] {
        var steps: [PlanItemKind] = usesIndependentQBank ? [.video] : [.video, .qbank]
        if chapterHasCards(chapter) {
            steps.append(.flashcards)
        }
        return steps
    }

    /// One upcoming task (Video, QBank, or Flashcards) per active/pinned system
    /// plus a dedicated row per whole-tracked subject in `trackedSubjectIDs`.
    public static func nextPerSystem(
        in state: PlanState,
        chapterHasCards: (PlanChapter) -> Bool = { !$0.allTags.isEmpty }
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
            let independentQB = subject.usesIndependentQBank

            if let subjectTrackedIdx = trackedSubjectOrder[subject.id] {
                let subjectOrder = syllabusOrder
                var subjectLastActivity: Date?
                var bestInProgress: (system: PlanSystem, chapter: PlanChapter, progress: ChapterProgress, nextKind: PlanItemKind, hasCards: Bool, date: Date?)?
                var firstUndone: (system: PlanSystem, chapter: PlanChapter, progress: ChapterProgress, nextKind: PlanItemKind, hasCards: Bool)?

                for system in subject.systems {
                    for chapter in system.chapters {
                        let p = state.progress[chapter.id]
                        let dates = [p.video, independentQB ? nil : p.qbank, p.flashcards].compactMap { $0 }
                        if let latest = dates.max(), subjectLastActivity.map({ latest > $0 }) ?? true {
                            subjectLastActivity = latest
                        }
                        let hasCards = chapterHasCards(chapter)
                        let steps = requiredSteps(for: chapter, usesIndependentQBank: independentQB) { _ in hasCards }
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
                                isSubjectLevel: true,
                                usesIndependentQBank: independentQB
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
                    let dates = [p.video, independentQB ? nil : p.qbank, p.flashcards].compactMap { $0 }
                    if let latest = dates.max() {
                        hasActivity = true
                        if systemLastActivity.map({ latest > $0 }) ?? true {
                            systemLastActivity = latest
                        }
                    }

                    let hasCards = chapterHasCards(chapter)
                    let steps = requiredSteps(for: chapter, usesIndependentQBank: independentQB) { _ in hasCards }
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
                            isSubjectLevel: false,
                            usesIndependentQBank: independentQB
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
        chapterHasCards: (PlanChapter) -> Bool = { !$0.allTags.isEmpty },
        alwaysFindNextChapter: Bool = false
    ) -> ChapterNextStep? {
        guard let loc = state.syllabus.location(of: chapterID) else { return nil }
        let independentQB = loc.subject.usesIndependentQBank
        let p = state.progress[chapterID]
        let steps = requiredSteps(for: loc.chapter, usesIndependentQBank: independentQB, chapterHasCards: chapterHasCards)
        let remaining = steps.filter { !p.isDone($0) }

        var nextChapterID: String?
        var nextChapterName: String?
        if remaining.isEmpty || alwaysFindNextChapter {
            let chapters = loc.system.chapters
            if let idx = chapters.firstIndex(where: { $0.id == chapterID }) {
                let tail = chapters[(idx + 1)...]
                let head = chapters[..<idx]
                let ordered = Array(tail) + Array(head)
                if let next = ordered.first(where: { ch in
                    let cp = state.progress[ch.id]
                    return requiredSteps(for: ch, usesIndependentQBank: independentQB, chapterHasCards: chapterHasCards).contains { !cp.isDone($0) }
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
                            if requiredSteps(for: ch, usesIndependentQBank: independentQB, chapterHasCards: chapterHasCards).contains(where: { !cp.isDone($0) }) {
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

    /// Videos and QBanks marked done today (chapter-level and independent QBank modules).
    /// The span a "study day" covers for recaps: from `day`'s study start to the next day's study
    /// start, so work done after midnight but before the study start still belongs to `day`.
    public static func studyDayWindow(
        of day: Date,
        studyStartMinutes: Int,
        calendar: Calendar = .current
    ) -> Range<Date> {
        let start = calendar.startOfDay(for: day)
        let cut = max(0, min(23 * 60 + 55, studyStartMinutes))
        let from = calendar.date(byAdding: .minute, value: cut, to: start) ?? start
        let next = calendar.date(byAdding: .day, value: 1, to: from) ?? from.addingTimeInterval(86_400)
        return from..<next
    }

    public static func today(
        _ progress: PlanProgress,
        now: Date = Date(),
        window: Range<Date>? = nil,
        calendar: Calendar = .current
    ) -> (videos: Int, qbanks: Int) {
        func inDay(_ d: Date) -> Bool { window?.contains(d) ?? calendar.isDate(d, inSameDayAs: now) }
        var videos = 0, qbanks = 0
        for p in progress.chapters.values {
            if let v = p.video, inDay(v) { videos += 1 }
            if let q = p.qbank, inDay(q) { qbanks += 1 }
        }
        for qp in progress.qbankModules.values {
            if let c = qp.completedAt, inDay(c) { qbanks += 1 }
        }
        return (videos, qbanks)
    }

    /// Start-of-day dates on which any plan item or QBank module was marked done.
    public static func activeDays(_ progress: PlanProgress, calendar: Calendar = .current) -> Set<Date> {
        var days = Set<Date>()
        for p in progress.chapters.values {
            for date in [p.video, p.qbank, p.notes, p.flashcards].compactMap({ $0 }) {
                days.insert(calendar.startOfDay(for: date))
            }
        }
        for qp in progress.qbankModules.values {
            if let c = qp.completedAt {
                days.insert(calendar.startOfDay(for: c))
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

    // MARK: - Video Workload & Pace Calculator

    public static func remainingVideoWorkload(
        in state: PlanState,
        chapters: [PlanChapter]? = nil
    ) -> VideoWorkload {
        let imported = state.videoDurations.values.filter { $0 > 0 }
        let averageRaw = imported.isEmpty ? 45 : max(10, imported.reduce(0, +) / imported.count)
        let list = chapters ?? state.syllabus.allChapters

        var knownCount = 0
        var estimatedCount = 0
        var rawKnown = 0
        var rawEstimated = 0
        var adjKnown = 0
        var adjEstimated = 0

        for chapter in list {
            guard state.progress[chapter.id].video == nil else { continue }
            if let raw = state.videoDurations[chapter.id], raw > 0 {
                knownCount += 1
                rawKnown += raw
                adjKnown += state.settings.suggestedVideoMinutes(forRawMinutes: raw)
            } else {
                estimatedCount += 1
                rawEstimated += averageRaw
                adjEstimated += state.settings.suggestedVideoMinutes(forRawMinutes: averageRaw)
            }
        }

        return VideoWorkload(
            knownCount: knownCount,
            estimatedCount: estimatedCount,
            rawKnownMinutes: rawKnown,
            rawEstimatedMinutes: rawEstimated,
            knownAdjustedMinutes: adjKnown,
            estimatedAdjustedMinutes: adjEstimated
        )
    }

    public static func studyDaysCount(
        from start: Date,
        to end: Date,
        studyDaysPerWeek: Int,
        calendar: Calendar = .current
    ) -> Int {
        let calDays = max(1, days(from: start, to: end, calendar: calendar))
        let clamped = max(1, min(7, studyDaysPerWeek))
        return max(1, Int((Double(calDays) * Double(clamped) / 7.0).rounded(.up)))
    }

    public struct QBankSubjectTally: Sendable, Equatable {
        public var modulesDone: Int
        public var modulesTotal: Int
        public var questionsDone: Int
        public var questionsTotal: Int
        public var usesIndependentModules: Bool

        public var fraction: Double {
            modulesTotal > 0 ? Double(modulesDone) / Double(modulesTotal) : 0
        }
    }

    public static func qbankTally(for subject: PlanSubject, progress: PlanProgress) -> QBankSubjectTally {
        if !subject.qbankModules.isEmpty {
            var done = 0
            var qDone = 0
            var qTotal = 0
            for mod in subject.qbankModules {
                qTotal += max(0, mod.questionCount)
                let mp = progress[qbankModule: mod.id]
                let linkedDone = !mod.linkedChapterIDs.isEmpty
                    && mod.linkedChapterIDs.allSatisfy { progress[$0].qbank != nil }
                if mp.isDone || linkedDone {
                    done += 1
                    qDone += max(0, mp.result?.total ?? mod.questionCount)
                }
            }
            return QBankSubjectTally(
                modulesDone: done,
                modulesTotal: subject.qbankModules.count,
                questionsDone: min(qTotal, qDone),
                questionsTotal: qTotal,
                usesIndependentModules: true
            )
        }
        let chapters = subject.chapters
        let done = chapters.filter { progress[$0.id].qbank != nil }.count
        return QBankSubjectTally(
            modulesDone: done,
            modulesTotal: chapters.count,
            questionsDone: 0,
            questionsTotal: 0,
            usesIndependentModules: false
        )
    }

    /// Unified 0...1 completion fraction for a subject combining videos + independent (or chapter) QBanks.
    public static func subjectFraction(_ subject: PlanSubject, progress: PlanProgress) -> Double {
        let vidTally = tally(subject.chapters, progress: progress)
        if subject.usesIndependentQBank {
            let qbTally = qbankTally(for: subject, progress: progress)
            if vidTally.chapters > 0 && qbTally.modulesTotal > 0 {
                let vidFrac = Double(vidTally.videos) / Double(vidTally.chapters)
                return (vidFrac + qbTally.fraction) / 2.0
            }
            return vidTally.chapters > 0
                ? Double(vidTally.videos) / Double(vidTally.chapters)
                : qbTally.fraction
        }
        return vidTally.fraction
    }

    /// Weighted 0...1 overall completion across all subjects in `state`.
    public static func overallFraction(in state: PlanState) -> Double {
        var totalWeight = 0.0
        var weightedSum = 0.0
        for subject in state.syllabus.subjects {
            let weight = Double(subject.chapters.count > 0 ? subject.chapters.count : subject.qbankModules.count)
            guard weight > 0 else { continue }
            totalWeight += weight
            weightedSum += subjectFraction(subject, progress: state.progress) * weight
        }
        return totalWeight > 0 ? weightedSum / totalWeight : 0
    }

    public static func remainingQBankWorkload(
        in state: PlanState,
        minutesPerChapter: Int
    ) -> (units: Int, minutes: Int) {
        let perCh = max(5, minutesPerChapter)
        var units = 0
        var minutes = 0
        for subject in state.syllabus.subjects {
            if !subject.qbankModules.isEmpty {
                for mod in subject.qbankModules {
                    let mp = state.progress[qbankModule: mod.id]
                    let linkedDone = !mod.linkedChapterIDs.isEmpty
                        && mod.linkedChapterIDs.allSatisfy { state.progress[$0].qbank != nil }
                    guard !(mp.isDone || linkedDone) else { continue }
                    units += 1
                    if mod.questionCount > 0 {
                        minutes += max(5, Int((Double(mod.questionCount) * 1.25).rounded()))
                    } else {
                        minutes += perCh
                    }
                }
            } else {
                let undone = subject.chapters.filter { state.progress[$0.id].qbank == nil }.count
                units += undone
                minutes += undone * perCh
            }
        }
        return (units, minutes)
    }

    public static func timeframeProjection(
        state: PlanState,
        targetDate: Date,
        studyDaysPerWeek: Int,
        includeQBank: Bool,
        includeFlashcards: Bool,
        qbankMinutesPerChapter: Int,
        flashcardsMinutesPerDay: Int,
        studiedTodaySeconds: TimeInterval = 0,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> TimeframeProjection {
        let todayStart = calendar.startOfDay(for: now)
        let targetStart = max(todayStart, calendar.startOfDay(for: targetDate))
        let calDaysLeft = max(1, days(from: todayStart, to: targetStart, calendar: calendar))
        let studyDaysLeft = studyDaysCount(from: todayStart, to: targetStart, studyDaysPerWeek: studyDaysPerWeek, calendar: calendar)

        let videoMinutes = remainingVideoWorkload(in: state).totalAdjustedMinutes
        let qbankWorkload = remainingQBankWorkload(in: state, minutesPerChapter: qbankMinutesPerChapter)
        let qbankMinutes = includeQBank ? qbankWorkload.minutes : 0
        let totalSyllabusMinutes = videoMinutes + qbankMinutes

        let syllabusPerDay = totalSyllabusMinutes == 0
            ? 0
            : Int((Double(totalSyllabusMinutes) / Double(studyDaysLeft)).rounded(.up))
        let flashcardsDaily = includeFlashcards ? max(0, flashcardsMinutesPerDay) : 0
        let requiredDaily = syllabusPerDay + flashcardsDaily
        let doneToday = Int(max(0, studiedTodaySeconds) / 60)
        let leftToday = max(0, requiredDaily - doneToday)

        return TimeframeProjection(
            targetDate: targetStart,
            calendarDaysLeft: calDaysLeft,
            studyDaysLeft: studyDaysLeft,
            remainingVideoMinutes: videoMinutes,
            remainingQBankChapters: qbankWorkload.units,
            remainingQBankMinutes: qbankMinutes,
            flashcardsDailyMinutes: flashcardsDaily,
            syllabusPerStudyDayMinutes: syllabusPerDay,
            requiredDailyMinutes: requiredDaily,
            doneTodayMinutes: doneToday,
            leftTodayMinutes: leftToday
        )
    }

    public static func projectedFinishDate(
        state: PlanState,
        dailyMinutes: Int,
        studyDaysPerWeek: Int,
        includeQBank: Bool,
        includeFlashcards: Bool,
        qbankMinutesPerChapter: Int,
        flashcardsMinutesPerDay: Int,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Date {
        let todayStart = calendar.startOfDay(for: now)
        let videoMinutes = remainingVideoWorkload(in: state).totalAdjustedMinutes
        let qbankWorkload = remainingQBankWorkload(in: state, minutesPerChapter: qbankMinutesPerChapter)
        let qbankMinutes = includeQBank ? qbankWorkload.minutes : 0
        let totalSyllabus = videoMinutes + qbankMinutes
        guard totalSyllabus > 0 else { return todayStart }

        let flashcardsDaily = includeFlashcards ? max(0, flashcardsMinutesPerDay) : 0
        let netDaily = max(15, dailyMinutes - flashcardsDaily)
        let neededStudyDays = Int((Double(totalSyllabus) / Double(netDaily)).rounded(.up))
        let clampedDaysPerWeek = max(1, min(7, studyDaysPerWeek))
        let calDays = Int((Double(neededStudyDays) * 7.0 / Double(clampedDaysPerWeek)).rounded(.up))
        return calendar.date(byAdding: .day, value: max(1, calDays), to: todayStart) ?? todayStart
    }

    // MARK: - Spaced Chapter Revisions

    public static func dueSpacedRevisions(
        in state: PlanState,
        on date: Date = Date(),
        calendar: Calendar = .current
    ) -> [SpacedRevisionItem] {
        let intervals = state.settings.spacedRevisionIntervals.filter { $0 > 0 }
        guard !intervals.isEmpty else { return [] }
        let today = calendar.startOfDay(for: date)
        var due: [SpacedRevisionItem] = []

        for subject in state.syllabus.subjects {
            let independentQB = subject.usesIndependentQBank
            for system in subject.systems {
                for chapter in system.chapters {
                    let p = state.progress[chapter.id]
                    guard let completedAt = independentQB ? (p.completedAt ?? p.video) : p.completedAt else { continue }
                    let stage = p.revisionCount
                    guard stage < intervals.count else { continue }
                    let anchor = stage == 0 ? completedAt : (p.lastRevisedAt ?? completedAt)
                    let interval = intervals[stage]
                    let anchorDay = calendar.startOfDay(for: anchor)
                    guard let dueDate = calendar.date(byAdding: .day, value: interval, to: anchorDay) else { continue }
                    let overdue = days(from: dueDate, to: today, calendar: calendar)
                    guard overdue >= 0 else { continue }
                    due.append(
                        SpacedRevisionItem(
                            chapterID: chapter.id,
                            chapterName: chapter.name,
                            systemName: system.name,
                            subjectName: subject.name,
                            stageIndex: stage,
                            intervalDays: interval,
                            dueDate: dueDate,
                            daysOverdue: overdue
                        )
                    )
                }
            }
        }

        return due.sorted {
            if $0.daysOverdue != $1.daysOverdue { return $0.daysOverdue > $1.daysOverdue }
            if $0.dueDate != $1.dueDate { return $0.dueDate < $1.dueDate }
            return $0.chapterName < $1.chapterName
        }
    }

    // MARK: - Daily Wrap-Up & Planning Draft

    public static func chaptersWorkedOn(
        day: Date,
        in state: PlanState,
        chapterHasCards: (PlanChapter) -> Bool = { !$0.allTags.isEmpty },
        window: Range<Date>? = nil,
        calendar: Calendar = .current
    ) -> [DailyChapterSummary] {
        var result: [DailyChapterSummary] = []

        for subject in state.syllabus.subjects {
            let independentQB = subject.usesIndependentQBank
            for system in subject.systems {
                for chapter in system.chapters {
                    let p = state.progress[chapter.id]
                    let touchedDates = [p.video, p.qbank, p.flashcards, p.notes, p.lastRevisedAt].compactMap { $0 }
                    let dayTouches = touchedDates.filter { window?.contains($0) ?? calendar.isDate($0, inSameDayAs: day) }
                    guard let latest = dayTouches.max() else { continue }

                    result.append(
                        DailyChapterSummary(
                            chapterID: chapter.id,
                            chapterName: chapter.name,
                            systemName: system.name,
                            subjectName: subject.name,
                            videoDone: p.isDone(.video),
                            qbankDone: p.isDone(.qbank),
                            flashcardsDone: p.isDone(.flashcards),
                            hasCards: chapterHasCards(chapter),
                            qbankResult: p.qbankResult,
                            isChapterComplete: independentQB ? (p.video != nil) : p.isComplete,
                            usesIndependentQBank: independentQB,
                            lastTouched: latest
                        )
                    )
                }
            }
        }

        return result.sorted { a, b in
            if a.isChapterComplete != b.isChapterComplete { return a.isChapterComplete }
            if a.lastTouched != b.lastTouched { return a.lastTouched > b.lastTouched }
            return a.chapterName < b.chapterName
        }
    }

    public static func qbankModulesWorkedOn(
        day: Date,
        in state: PlanState,
        window: Range<Date>? = nil,
        calendar: Calendar = .current
    ) -> [DailyQBankSummary] {
        var result: [DailyQBankSummary] = []
        for subject in state.syllabus.subjects {
            for mod in subject.qbankModules {
                let mp = state.progress[qbankModule: mod.id]
                guard let completedAt = mp.completedAt,
                      window?.contains(completedAt) ?? calendar.isDate(completedAt, inSameDayAs: day) else { continue }
                let resolvedSysName: String = if let sid = subject.resolvedSystemID(for: mod),
                                                 let sys = subject.systems.first(where: { $0.id == sid }) {
                    sys.name
                } else {
                    mod.systemName ?? "QBank"
                }
                result.append(
                    DailyQBankSummary(
                        moduleID: mod.id,
                        title: mod.title,
                        subjectName: subject.name,
                        systemName: resolvedSysName,
                        questionCount: mod.questionCount,
                        result: mp.result,
                        completedAt: completedAt
                    )
                )
            }
        }
        return result.sorted { $0.completedAt > $1.completedAt }
    }

    public static func eveningPacePayoff(
        state: PlanState,
        studiedTodaySeconds: TimeInterval = 0,
        now: Date = Date(),
        window: Range<Date>? = nil,
        calendar: Calendar = .current
    ) -> EveningPayoff {
        func inDay(_ d: Date) -> Bool { window?.contains(d) ?? calendar.isDate(d, inSameDayAs: now) }
        let todayStart = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? now
        let targetDate = state.settings.effectiveTargetDate ?? calendar.date(byAdding: .month, value: 3, to: tomorrow) ?? tomorrow

        var beforeProgress = state.progress
        var todayCompleted = 0
        for (id, var p) in state.progress.chapters {
            var changed = false
            if let v = p.video, inDay(v) {
                p.video = nil
                changed = true
            }
            if let q = p.qbank, inDay(q) {
                p.qbank = nil
                changed = true
            }
            if state.progress[id].isComplete,
               let c = state.progress[id].completedAt,
               inDay(c) {
                todayCompleted += 1
            }
            if changed {
                beforeProgress.chapters[id] = p.isEmpty ? nil : p
            }
        }
        for (id, var qp) in state.progress.qbankModules {
            if let c = qp.completedAt, inDay(c) {
                qp.completedAt = nil
                qp.result = nil
                beforeProgress.qbankModules[id] = qp.isEmpty ? nil : qp
                todayCompleted += 1
            }
        }

        let beforeState = PlanState(
            settings: state.settings,
            syllabus: state.syllabus,
            progress: beforeProgress,
            videoDurations: state.videoDurations
        )

        let before = timeframeProjection(
            state: beforeState,
            targetDate: targetDate,
            studyDaysPerWeek: state.settings.studyDaysPerWeek,
            includeQBank: state.settings.calculatorIncludeQBank,
            includeFlashcards: state.settings.calculatorIncludeFlashcards,
            qbankMinutesPerChapter: state.settings.calculatorQBankMinutesPerChapter,
            flashcardsMinutesPerDay: state.settings.calculatorFlashcardsMinutesPerDay,
            studiedTodaySeconds: 0,
            now: tomorrow,
            calendar: calendar
        )
        let after = timeframeProjection(
            state: state,
            targetDate: targetDate,
            studyDaysPerWeek: state.settings.studyDaysPerWeek,
            includeQBank: state.settings.calculatorIncludeQBank,
            includeFlashcards: state.settings.calculatorIncludeFlashcards,
            qbankMinutesPerChapter: state.settings.calculatorQBankMinutesPerChapter,
            flashcardsMinutesPerDay: state.settings.calculatorFlashcardsMinutesPerDay,
            studiedTodaySeconds: 0,
            now: tomorrow,
            calendar: calendar
        )

        return EveningPayoff(
            beforeDailyMinutes: before.requiredDailyMinutes,
            afterDailyMinutes: after.requiredDailyMinutes,
            minutesSaved: max(0, before.requiredDailyMinutes - after.requiredDailyMinutes),
            completedTodayCount: todayCompleted
        )
    }

    /// Undone QBank modules for `systemID` (falling back to unmapped/subject undone modules
    /// only when the subject has no modules mapped to `systemID`). Prioritizes modules whose
    /// optionally linked lecture videos are already watched, then preserves module order.
    public static func candidateQBankModules(
        for subject: PlanSubject,
        systemID: String?,
        progress: PlanProgress
    ) -> [PlanQBankModule] {
        func isUndone(_ mod: PlanQBankModule) -> Bool {
            let mp = progress[qbankModule: mod.id]
            let linkedDone = !mod.linkedChapterIDs.isEmpty
                && mod.linkedChapterIDs.allSatisfy { progress[$0].qbank != nil }
            return !(mp.isDone || linkedDone)
        }

        let pool: [PlanQBankModule]
        if let systemID {
            let anyMappedToSystem = subject.qbankModules.contains { subject.resolvedSystemID(for: $0) == systemID }
            if anyMappedToSystem {
                pool = subject.qbankModules.filter { subject.resolvedSystemID(for: $0) == systemID && isUndone($0) }
            } else {
                let unmapped = subject.qbankModules.filter { subject.resolvedSystemID(for: $0) == nil && isUndone($0) }
                pool = unmapped.isEmpty ? subject.qbankModules.filter(isUndone) : unmapped
            }
        } else {
            pool = subject.qbankModules.filter(isUndone)
        }

        let watchedFirst = pool.filter { mod in
            !mod.linkedChapterIDs.isEmpty && mod.linkedChapterIDs.allSatisfy { progress[$0].video != nil }
        }
        let watchedIDs = Set(watchedFirst.map(\.id))
        return watchedFirst + pool.filter { !watchedIDs.contains($0.id) }
    }

    public static func estimatedQBankMinutes(for module: PlanQBankModule, fallbackMinutesPerChapter: Int) -> Int {
        if module.questionCount > 0 {
            return max(10, Int((Double(module.questionCount) * 1.25).rounded()))
        }
        return max(5, fallbackMinutesPerChapter)
    }

    private static let qbankLexicalStopWords: Set<String> = [
        "of", "and", "the", "in", "to", "for", "with", "on", "a", "an",
        "part", "video", "qbank", "module", "disorders", "disorder", "diseases",
        "disease", "principles", "general", "clinical", "features", "management",
        "overview", "introduction", "system", "medicine", "syndrome", "syndromes",
    ]

    private static func qbankLexicalTokens(_ raw: String) -> Set<String> {
        let stripped = SyllabusBuilder.stripLeadingNumber(raw).lowercased()
        let parts = stripped.components(separatedBy: CharacterSet.alphanumerics.inverted)
        return Set(parts.filter { $0.count >= 4 && !qbankLexicalStopWords.contains($0) })
    }

    /// Ranks undone independent QBank modules by strict relevance to lectures already watched,
    /// scheduled on the target day, or present as Plan Day options. Irrelevant linked modules
    /// are excluded unless `includeUnrelated` is `true` (e.g. Swap / manual QBank picker).
    public static func relevantQBankCandidates(
        in state: PlanState,
        scheduledChapterIDs: Set<String>,
        selectedDraftChapterIDs: Set<String>,
        optionDraftChapterIDs: Set<String>,
        activeSystemKeys: Set<String>,
        excludeModuleIDs: Set<String> = [],
        includeUnrelated: Bool = false
    ) -> [RankedQBankCandidate] {
        var watchedDates: [String: Date] = [:]
        var watchedOrPlannedBySystem: [String: Set<String>] = [:]
        let plannedOrSelected = scheduledChapterIDs.union(selectedDraftChapterIDs)

        for subject in state.syllabus.subjects {
            for system in subject.systems {
                for chapter in system.chapters {
                    if let videoDate = state.progress[chapter.id].video {
                        watchedDates[chapter.id] = videoDate
                    }
                    if state.progress[chapter.id].video != nil
                        || plannedOrSelected.contains(chapter.id)
                        || optionDraftChapterIDs.contains(chapter.id) {
                        watchedOrPlannedBySystem["\(subject.id)|\(system.id)", default: []]
                            .formUnion(qbankLexicalTokens(chapter.name))
                    }
                }
            }
        }

        let watchedIDs = Set(watchedDates.keys)

        func isUndone(_ mod: PlanQBankModule, in progress: PlanProgress) -> Bool {
            let mp = progress[qbankModule: mod.id]
            let linkedDone = !mod.linkedChapterIDs.isEmpty
                && mod.linkedChapterIDs.allSatisfy { progress[$0].qbank != nil }
            return !(mp.isDone || linkedDone)
        }

        struct ScoredEntry {
            var candidate: RankedQBankCandidate
            var coverageRatio: Double
            var isActiveScope: Bool
            var latestWatchedDate: Date
            var orderIndex: Int
        }

        var scored: [ScoredEntry] = []
        var globalOrder = 0

        for subject in state.syllabus.subjects where subject.usesIndependentQBank {
            var systemHasAnyLinked: [String: Bool] = [:]
            for mod in subject.qbankModules where !mod.linkedChapterIDs.isEmpty {
                let sysKey = subject.resolvedSystemID(for: mod) ?? ""
                systemHasAnyLinked[sysKey] = true
            }

            for mod in subject.qbankModules {
                let orderIdx = globalOrder
                globalOrder += 1
                guard !excludeModuleIDs.contains(mod.id), isUndone(mod, in: state.progress) else { continue }

                let resolvedSysID = subject.resolvedSystemID(for: mod)
                let sysDisplay = subject.systems.first(where: { $0.id == resolvedSysID })?.name
                    ?? mod.systemName
                    ?? subject.name
                let scopeKey = "\(subject.id)|\(resolvedSysID ?? "any")"
                let isActiveScope = activeSystemKeys.contains(scopeKey)
                    || activeSystemKeys.contains("\(subject.id)|any")

                let relevance: QBankRelevance
                let matchedWatched: Int
                let matchedPlanned: Int
                let matchedOption: Int
                let reasonLabel: String?
                let coverageRatio: Double
                var latestWatch = Date.distantPast

                if !mod.linkedChapterIDs.isEmpty {
                    let links = mod.linkedChapterIDs
                    var wCount = 0
                    var pCount = 0
                    var oCount = 0
                    for cid in links {
                        if let d = watchedDates[cid] {
                            wCount += 1
                            if d > latestWatch { latestWatch = d }
                        } else if plannedOrSelected.contains(cid) {
                            pCount += 1
                        } else if optionDraftChapterIDs.contains(cid) {
                            oCount += 1
                        }
                    }
                    matchedWatched = wCount
                    matchedPlanned = pCount
                    matchedOption = oCount

                    if wCount == links.count {
                        relevance = .allWatched
                        coverageRatio = 1.0
                        reasonLabel = links.count == 1 ? "Ready (lecture watched)" : "Ready (\(wCount) watched)"
                    } else if wCount + pCount == links.count {
                        relevance = .coveredByWatchedAndPlanned
                        coverageRatio = 1.0
                        reasonLabel = wCount > 0 ? "Ready after planned lecture" : "Matches planned lecture"
                    } else if wCount + pCount > 0 {
                        relevance = .partialWatchedOrPlanned
                        coverageRatio = Double(wCount + pCount) / Double(links.count)
                        reasonLabel = "Covers \(wCount + pCount)/\(links.count) lectures"
                    } else if oCount > 0 {
                        relevance = .matchesDraftOption
                        coverageRatio = Double(oCount) / Double(links.count)
                        reasonLabel = "Matches Plan Day lecture"
                    } else {
                        relevance = .unrelated
                        coverageRatio = 0
                        reasonLabel = nil
                    }
                } else {
                    matchedWatched = 0
                    matchedPlanned = 0
                    matchedOption = 0
                    let sysKey = resolvedSysID ?? ""
                    let hasLinkedInSystem = systemHasAnyLinked[sysKey] == true
                    let modTokens = qbankLexicalTokens(mod.title)
                    let sysTokens = watchedOrPlannedBySystem["\(subject.id)|\(sysKey)"] ?? []
                    let hasTitleOverlap = !modTokens.isEmpty && !modTokens.isDisjoint(with: sysTokens)
                    if isActiveScope && (!hasLinkedInSystem || hasTitleOverlap) {
                        relevance = .unlinkedFallback
                        coverageRatio = hasTitleOverlap ? 0.5 : 0.0
                        reasonLabel = hasTitleOverlap ? "Matches active topic" : nil
                    } else {
                        relevance = .unrelated
                        coverageRatio = 0
                        reasonLabel = nil
                    }
                }

                if relevance == .unrelated && !includeUnrelated {
                    continue
                }

                let candidate = RankedQBankCandidate(
                    subjectID: subject.id,
                    subjectName: subject.name,
                    systemID: resolvedSysID,
                    systemName: sysDisplay,
                    module: mod,
                    relevance: relevance,
                    matchedWatchedCount: matchedWatched,
                    matchedPlannedCount: matchedPlanned,
                    matchedOptionCount: matchedOption,
                    reasonLabel: reasonLabel
                )
                scored.append(
                    ScoredEntry(
                        candidate: candidate,
                        coverageRatio: coverageRatio,
                        isActiveScope: isActiveScope,
                        latestWatchedDate: latestWatch,
                        orderIndex: orderIdx
                    )
                )
            }
        }

        return scored.sorted { a, b in
            if a.candidate.relevance != b.candidate.relevance {
                return a.candidate.relevance > b.candidate.relevance
            }
            if a.coverageRatio != b.coverageRatio {
                return a.coverageRatio > b.coverageRatio
            }
            if a.isActiveScope != b.isActiveScope {
                return a.isActiveScope
            }
            if a.latestWatchedDate != b.latestWatchedDate {
                return a.latestWatchedDate > b.latestWatchedDate
            }
            return a.orderIndex < b.orderIndex
        }
        .map(\.candidate)
    }

    /// Returns the next undone lecture draft item not yet in `excludingChapterIDs`.
    public static func nextUnscheduledLectureDraft(
        in state: PlanState,
        excludingChapterIDs: Set<String>,
        tags: SubjectTagList,
        chapterHasCards: (PlanChapter) -> Bool = { !$0.allTags.isEmpty }
    ) -> PlanDayDraftItem? {
        let systemItems = nextPerSystem(in: state, chapterHasCards: chapterHasCards)
        var scopes: [(subject: PlanSubject, system: PlanSystem, preferredChapterID: String?)] = []
        var seenSystems = Set<String>()

        for item in systemItems {
            guard let subj = state.syllabus.subjects.first(where: { $0.id == item.subjectID }),
                  let sys = subj.systems.first(where: { $0.id == item.systemID }) else { continue }
            if seenSystems.insert(sys.id).inserted {
                scopes.append((subj, sys, item.chapterID))
            }
            if item.isSubjectLevel {
                for otherSys in subj.systems where seenSystems.insert(otherSys.id).inserted {
                    scopes.append((subj, otherSys, nil))
                }
            }
        }
        for subj in state.syllabus.subjects {
            for sys in subj.systems where seenSystems.insert(sys.id).inserted {
                scopes.append((subj, sys, nil))
            }
        }

        for scope in scopes {
            let independentQB = scope.subject.usesIndependentQBank
            var ordered = scope.system.chapters
            if let pref = scope.preferredChapterID,
               let idx = ordered.firstIndex(where: { $0.id == pref }), idx > 0 {
                let ch = ordered.remove(at: idx)
                ordered.insert(ch, at: 0)
            }
            for ch in ordered where !excludingChapterIDs.contains(ch.id) {
                let p = state.progress[ch.id]
                let steps = requiredSteps(for: ch, usesIndependentQBank: independentQB, chapterHasCards: chapterHasCards)
                guard let nextKind = steps.first(where: { !p.isDone($0) }) else { continue }
                let duration: Int = switch nextKind {
                case .video:
                    state.videoDurations[ch.id].map { state.settings.suggestedVideoMinutes(forRawMinutes: $0) } ?? 45
                case .qbank:
                    state.settings.calculatorQBankMinutesPerChapter
                case .flashcards:
                    25
                case .notes:
                    20
                }
                return PlanDayDraftItem(
                    id: "upnext-\(ch.id)-\(nextKind.rawValue)",
                    title: PlanTask.chapterTitle(ch.name, kind: nextKind),
                    subtitle: "\(scope.subject.name) › \(scope.system.name) · \(duration)m",
                    durationMinutes: duration,
                    subjectTagID: tags.tag(forSubjectName: scope.subject.name)?.id,
                    chapterID: ch.id,
                    subjectID: scope.subject.id,
                    systemID: scope.system.id,
                    kind: nextKind,
                    category: .upNext(chapterID: ch.id, kind: nextKind),
                    isSelectedByDefault: true
                )
            }
        }
        return nil
    }

    public static func planDayDraft(
        targetDay: Date,
        state: PlanState,
        tasks: PlanTaskList,
        tags: SubjectTagList,
        cardsDue: Int,
        requiredDailyMinutes: Int? = nil,
        chapterHasCards: (PlanChapter) -> Bool = { !$0.allTags.isEmpty },
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [PlanDayDraftItem] {
        let dayStart = calendar.startOfDay(for: targetDay)
        let todayStart = calendar.startOfDay(for: now)
        let isPlanningToday = calendar.isDate(dayStart, inSameDayAs: todayStart)
        let alreadyOnTarget = PlanSchedule.planned(on: dayStart, in: tasks, calendar: calendar)
        var existingKeys = Set(alreadyOnTarget.compactMap { t -> String? in
            guard let cid = t.chapterID, let k = t.kind else { return nil }
            return "\(cid)|\(k.rawValue)"
        })
        let existingQBankIDs = Set(alreadyOnTarget.compactMap(\.qbankModuleID))

        var items: [PlanDayDraftItem] = []
        var scheduledChapterIDs = Set(alreadyOnTarget.compactMap(\.chapterID))
        var scheduledUndoneVideos = 0
        var scheduledUndoneQBanks = 0
        for task in alreadyOnTarget where !task.isDone(in: state.progress) {
            if task.isQBankModuleTask || task.kind == .qbank {
                scheduledUndoneQBanks += 1
            } else if task.kind == .video || (task.isChapterTask && task.kind == nil) {
                scheduledUndoneVideos += 1
            }
        }

        // 1. Carry-overs
        let carrySource: [PlanTask]
        if isPlanningToday {
            carrySource = PlanSchedule.overdue(in: tasks, progress: state.progress, now: now, calendar: calendar)
        } else {
            carrySource = PlanSchedule.tasks(on: todayStart, in: tasks, progress: state.progress, now: now, calendar: calendar)
                .filter { !$0.isBreak && !$0.isDone(in: state.progress) }
        }
        var carryOverQBankIDs = Set<String>()
        var carryOverVideos = 0
        var carryOverQBanks = 0
        for task in carrySource where !alreadyOnTarget.contains(where: { $0.id == task.id }) {
            let mins = max(15, task.durationMinutes ?? PlanTask.defaultDuration)
            if let cid = task.chapterID {
                scheduledChapterIDs.insert(cid)
                if let k = task.kind {
                    existingKeys.insert("\(cid)|\(k.rawValue)")
                }
            }
            if let qbID = task.qbankModuleID {
                carryOverQBankIDs.insert(qbID)
                carryOverQBanks += 1
            } else if task.kind == .qbank {
                carryOverQBanks += 1
            } else if task.kind == .video {
                carryOverVideos += 1
            }
            items.append(
                PlanDayDraftItem(
                    id: "carry-\(task.id)",
                    title: task.title,
                    subtitle: "Carry-over · \(mins)m",
                    durationMinutes: mins,
                    subjectTagID: task.subjectTagID,
                    chapterID: task.chapterID,
                    qbankModuleID: task.qbankModuleID,
                    kind: task.kind,
                    category: .carryOver(taskID: task.id),
                    isSelectedByDefault: true
                )
            )
        }

        // 2. Spaced revisions due
        let revisions = dueSpacedRevisions(in: state, on: dayStart, calendar: calendar)
        for rev in revisions.prefix(2) {
            let key = "\(rev.chapterID)|\(PlanItemKind.notes.rawValue)"
            guard !existingKeys.contains(key) else { continue }
            existingKeys.insert(key)
            items.append(
                PlanDayDraftItem(
                    id: "rev-\(rev.chapterID)",
                    title: "\(rev.chapterName) — Notes Revision",
                    subtitle: "\(rev.subjectName) · \(rev.intervalDays)d revisit · 20m",
                    durationMinutes: 20,
                    subjectTagID: tags.tag(forSubjectName: rev.subjectName)?.id,
                    chapterID: rev.chapterID,
                    kind: .notes,
                    category: .spacedRevision(chapterID: rev.chapterID, intervalDays: rev.intervalDays),
                    isSelectedByDefault: true
                )
            )
        }

        // 3. Flashcards due
        let hasFlashcardTask = alreadyOnTarget.contains { $0.kind == .flashcards && $0.chapterID == nil }
        if cardsDue > 0, !hasFlashcardTask {
            let mins = max(15, state.settings.calculatorFlashcardsMinutesPerDay)
            items.append(
                PlanDayDraftItem(
                    id: "flashcards-due",
                    title: "Daily Flashcards Review",
                    subtitle: "\(cardsDue) due · \(mins)m",
                    durationMinutes: mins,
                    subjectTagID: nil,
                    chapterID: nil,
                    kind: .flashcards,
                    category: .flashcardsDue(count: cardsDue),
                    isSelectedByDefault: true
                )
            )
        }

        // 4. Daily Goal budget + Up Next lectures (sequential within active systems to meet dailyVideoGoal)
        let doneToday = isPlanningToday ? today(state.progress, now: now, calendar: calendar) : (videos: 0, qbanks: 0)
        let videoGoal = max(0, state.settings.dailyVideoGoal)
        let qbankGoal = max(0, state.settings.dailyQBankGoal)
        let remainingVideoGoal = max(0, videoGoal - (doneToday.videos + scheduledUndoneVideos + carryOverVideos))
        let remainingQBankGoal = max(0, qbankGoal - (doneToday.qbanks + scheduledUndoneQBanks + carryOverQBanks))

        let studyGoalMinutes = state.settings.dailyStudyMinutes
        let fallbackMinutes = requiredDailyMinutes.flatMap { $0 > 0 ? $0 : nil } ?? 240
        let effectiveDailyBudget = studyGoalMinutes > 0 ? studyGoalMinutes : fallbackMinutes
        let softGoalCeiling = Int((Double(effectiveDailyBudget) * 1.15).rounded())

        var accumulated = items.reduce(0) { $0 + $1.durationMinutes }
            + alreadyOnTarget.reduce(0) { $0 + ($1.durationMinutes ?? 30) }

        let systemItems = nextPerSystem(in: state, chapterHasCards: chapterHasCards)

        struct ChapterStepCandidate {
            var subject: PlanSubject
            var system: PlanSystem
            var chapter: PlanChapter
            var nextKind: PlanItemKind
        }

        struct ScopeQueue {
            var subject: PlanSubject
            var system: PlanSystem
            var steps: [ChapterStepCandidate]
            var nextIndex: Int = 0
        }

        var scopeQueues: [ScopeQueue] = []
        var queuedSystemIDs = Set<String>()

        func enqueueSystem(_ subj: PlanSubject, _ sys: PlanSystem, preferredChapterID: String?) {
            guard seenSystemInsert(sys.id) else { return }
            let independentQB = subj.usesIndependentQBank
            var ordered = sys.chapters
            if let pref = preferredChapterID,
               let idx = ordered.firstIndex(where: { $0.id == pref }), idx > 0 {
                let first = ordered.remove(at: idx)
                ordered.insert(first, at: 0)
            }
            var steps: [ChapterStepCandidate] = []
            for ch in ordered {
                let p = state.progress[ch.id]
                let req = requiredSteps(for: ch, usesIndependentQBank: independentQB, chapterHasCards: chapterHasCards)
                guard let nk = req.first(where: { !p.isDone($0) }) else { continue }
                let key = "\(ch.id)|\(nk.rawValue)"
                guard !existingKeys.contains(key) else { continue }
                steps.append(ChapterStepCandidate(subject: subj, system: sys, chapter: ch, nextKind: nk))
                if steps.count >= 8 { break }
            }
            if !steps.isEmpty {
                scopeQueues.append(ScopeQueue(subject: subj, system: sys, steps: steps))
            }
        }

        func seenSystemInsert(_ id: String) -> Bool {
            queuedSystemIDs.insert(id).inserted
        }

        for item in systemItems {
            guard let subj = state.syllabus.subjects.first(where: { $0.id == item.subjectID }),
                  let sys = subj.systems.first(where: { $0.id == item.systemID }) else { continue }
            enqueueSystem(subj, sys, preferredChapterID: item.chapterID)
            if item.isSubjectLevel {
                for otherSys in subj.systems {
                    enqueueSystem(subj, otherSys, preferredChapterID: nil)
                }
            }
        }

        if scopeQueues.isEmpty, let fallback = next(in: state),
           let loc = state.syllabus.location(of: fallback.chapterID) {
            enqueueSystem(loc.subject, loc.system, preferredChapterID: fallback.chapterID)
            for otherSys in loc.subject.systems {
                enqueueSystem(loc.subject, otherSys, preferredChapterID: nil)
            }
        }

        let desiredLectureOptions = min(8, max(remainingVideoGoal + 3, 5))
        var lectureCandidates: [ChapterStepCandidate] = []
        var pickedStepKeys = Set<String>()

        while lectureCandidates.count < desiredLectureOptions {
            var progressed = false
            for qIdx in scopeQueues.indices {
                while scopeQueues[qIdx].nextIndex < scopeQueues[qIdx].steps.count {
                    let cand = scopeQueues[qIdx].steps[scopeQueues[qIdx].nextIndex]
                    scopeQueues[qIdx].nextIndex += 1
                    let key = "\(cand.chapter.id)|\(cand.nextKind.rawValue)"
                    if pickedStepKeys.insert(key).inserted {
                        lectureCandidates.append(cand)
                        progressed = true
                        break
                    }
                }
                if lectureCandidates.count >= desiredLectureOptions { break }
            }
            if !progressed { break }
        }

        var selectedVideos = 0
        var selectedLegacyQBanks = 0
        var selectedDraftChapterIDs = Set<String>()
        var optionDraftChapterIDs = Set<String>()

        for (index, cand) in lectureCandidates.enumerated() {
            let duration: Int = switch cand.nextKind {
            case .video:
                state.videoDurations[cand.chapter.id].map { state.settings.suggestedVideoMinutes(forRawMinutes: $0) } ?? 45
            case .qbank:
                state.settings.calculatorQBankMinutesPerChapter
            case .flashcards:
                25
            case .notes:
                20
            }

            let select: Bool
            switch cand.nextKind {
            case .video:
                if videoGoal > 0 {
                    select = selectedVideos < remainingVideoGoal
                        && (selectedVideos == 0 || accumulated + duration <= softGoalCeiling)
                } else {
                    select = (qbankGoal == 0 && index == 0 && accumulated + duration <= softGoalCeiling)
                }
                if select { selectedVideos += 1 }
            case .qbank:
                select = qbankGoal > 0
                    && selectedLegacyQBanks < remainingQBankGoal
                    && (selectedLegacyQBanks == 0 || accumulated + duration <= softGoalCeiling)
                if select { selectedLegacyQBanks += 1 }
            case .flashcards, .notes:
                select = accumulated + duration <= softGoalCeiling
            }

            if select {
                accumulated += duration
                selectedDraftChapterIDs.insert(cand.chapter.id)
            } else {
                optionDraftChapterIDs.insert(cand.chapter.id)
            }

            items.append(
                PlanDayDraftItem(
                    id: "upnext-\(cand.chapter.id)-\(cand.nextKind.rawValue)",
                    title: PlanTask.chapterTitle(cand.chapter.name, kind: cand.nextKind),
                    subtitle: "\(cand.subject.name) › \(cand.system.name) · \(duration)m",
                    durationMinutes: duration,
                    subjectTagID: tags.tag(forSubjectName: cand.subject.name)?.id,
                    chapterID: cand.chapter.id,
                    subjectID: cand.subject.id,
                    systemID: cand.system.id,
                    kind: cand.nextKind,
                    category: .upNext(chapterID: cand.chapter.id, kind: cand.nextKind),
                    isSelectedByDefault: select
                )
            )
        }

        // 5. Relevant Independent QBanks (linked to watched, scheduled, or Plan Day lectures)
        var activeScopeKeys = Set<String>()
        for item in systemItems {
            activeScopeKeys.insert("\(item.subjectID)|\(item.systemID)")
        }
        let recentCutoff = calendar.date(byAdding: .day, value: -14, to: now) ?? now
        for subj in state.syllabus.subjects where subj.usesIndependentQBank {
            for sys in subj.systems {
                let scopeKey = "\(subj.id)|\(sys.id)"
                guard !activeScopeKeys.contains(scopeKey) else { continue }
                let hadRecentVideo = sys.chapters.contains { ch in
                    [state.progress[ch.id].video, state.progress[ch.id].flashcards]
                        .compactMap { $0 }
                        .contains { $0 >= recentCutoff }
                }
                let hadRecentQBank = subj.qbankModules.contains { mod in
                    subj.resolvedSystemID(for: mod) == sys.id
                        && (state.progress[qbankModule: mod.id].completedAt ?? .distantPast) >= recentCutoff
                }
                if hadRecentVideo || hadRecentQBank {
                    activeScopeKeys.insert(scopeKey)
                }
            }
        }
        if activeScopeKeys.isEmpty {
            for subj in state.syllabus.subjects where subj.usesIndependentQBank {
                activeScopeKeys.insert("\(subj.id)|any")
            }
        }

        let rankedQBanks = relevantQBankCandidates(
            in: state,
            scheduledChapterIDs: scheduledChapterIDs,
            selectedDraftChapterIDs: selectedDraftChapterIDs,
            optionDraftChapterIDs: optionDraftChapterIDs,
            activeSystemKeys: activeScopeKeys,
            excludeModuleIDs: existingQBankIDs.union(carryOverQBankIDs),
            includeUnrelated: false
        )

        let qbankDisplayCap = min(6, max(remainingQBankGoal + 2, 3))
        var selectedQBanks = selectedLegacyQBanks
        for cand in rankedQBanks.prefix(qbankDisplayCap) {
            let mod = cand.module
            let duration = estimatedQBankMinutes(for: mod, fallbackMinutesPerChapter: state.settings.calculatorQBankMinutesPerChapter)
            let eligibleForAutoSelect = cand.relevance >= .partialWatchedOrPlanned || cand.relevance == .unlinkedFallback
            let select = qbankGoal > 0
                && selectedQBanks < remainingQBankGoal
                && eligibleForAutoSelect
                && (selectedQBanks == 0 || accumulated + duration <= softGoalCeiling)
            if select {
                accumulated += duration
                selectedQBanks += 1
            }

            let reasonText = cand.reasonLabel.map { " · \($0)" } ?? ""
            let countText = mod.questionCount > 0 ? " · \(mod.questionCount) MCQs" : ""
            items.append(
                PlanDayDraftItem(
                    id: "sysqbank-\(mod.id)",
                    title: PlanTask.qbankModuleTitle(mod.title),
                    subtitle: "\(cand.subjectName) › \(cand.systemName)\(reasonText)\(countText) · \(duration)m",
                    durationMinutes: duration,
                    subjectTagID: tags.tag(forSubjectName: cand.subjectName)?.id,
                    chapterID: nil,
                    qbankModuleID: mod.id,
                    subjectID: cand.subjectID,
                    systemID: cand.systemID,
                    kind: .qbank,
                    category: .systemQBank(
                        subjectID: cand.subjectID,
                        systemID: cand.systemID,
                        moduleID: mod.id,
                        questionCount: mod.questionCount
                    ),
                    isSelectedByDefault: select
                )
            )
        }

        return items
    }

    /// Estimates flashcard review duration at 30 seconds per card,
    /// rounded up to 5-minute blocks (minimum 5 minutes).
    public static func estimatedFlashcardsMinutes(cardCount: Int) -> Int {
        let safeCount = max(1, cardCount)
        let rawMinutes = (safeCount + 1) / 2 // ceil(safeCount * 30s / 60s)
        return max(PlanSchedule.gridStepMinutes, PlanSchedule.ceilToGrid(rawMinutes))
    }

    private static func estimatedStepDuration(
        for chapter: PlanChapter,
        kind: PlanItemKind,
        in state: PlanState,
        chapterCardCount: (PlanChapter) -> Int? = { _ in nil }
    ) -> Int {
        switch kind {
        case .video:
            return state.videoDurations[chapter.id]
                .map { state.settings.suggestedVideoMinutes(forRawMinutes: $0) } ?? 45
        case .qbank:
            return state.settings.calculatorQBankMinutesPerChapter
        case .flashcards:
            if let count = chapterCardCount(chapter), count > 0 {
                return estimatedFlashcardsMinutes(cardCount: count)
            }
            return 25
        case .notes:
            return 20
        }
    }

    /// Fixed anchor rows for Plan Day (Option B):
    /// carry-overs (excluding breaks), due spaced revisions, and Daily Flashcards start checked;
    /// the immediate next lecture per active/tracked system and already-ready QBanks start unchecked.
    public static func planDayBaseDraft(
        targetDay: Date,
        state: PlanState,
        tasks: PlanTaskList,
        tags: SubjectTagList,
        cardsDue: Int,
        chapterHasCards: (PlanChapter) -> Bool = { !$0.allTags.isEmpty },
        chapterCardCount: (PlanChapter) -> Int? = { _ in nil },
        extended: Bool = false,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [PlanDayDraftItem] {
        let dayStart = calendar.startOfDay(for: targetDay)
        let todayStart = calendar.startOfDay(for: now)
        let isPlanningToday = calendar.isDate(dayStart, inSameDayAs: todayStart)
        let alreadyOnTarget = PlanSchedule.planned(on: dayStart, in: tasks, calendar: calendar)
        var existingKeys = Set(alreadyOnTarget.compactMap { t -> String? in
            guard let cid = t.chapterID, let k = t.kind else { return nil }
            return "\(cid)|\(k.rawValue)"
        })
        let existingQBankIDs = Set(alreadyOnTarget.compactMap(\.qbankModuleID))

        var items: [PlanDayDraftItem] = []
        var scheduledChapterIDs = Set(alreadyOnTarget.compactMap(\.chapterID))

        // 1. Carry-overs (never carry over break blocks)
        let carrySource: [PlanTask]
        if isPlanningToday {
            carrySource = PlanSchedule.overdue(in: tasks, progress: state.progress, now: now, calendar: calendar)
        } else {
            carrySource = PlanSchedule.tasks(on: todayStart, in: tasks, progress: state.progress, now: now, calendar: calendar)
                .filter { !$0.isBreak && !$0.isDone(in: state.progress) }
        }
        var carryOverQBankIDs = Set<String>()
        for task in carrySource where !task.isBreak && !alreadyOnTarget.contains(where: { $0.id == task.id }) {
            let mins = max(15, task.durationMinutes ?? PlanTask.defaultDuration)
            if let cid = task.chapterID {
                scheduledChapterIDs.insert(cid)
                if let k = task.kind {
                    existingKeys.insert("\(cid)|\(k.rawValue)")
                }
            }
            if let qbID = task.qbankModuleID {
                carryOverQBankIDs.insert(qbID)
            }
            items.append(
                PlanDayDraftItem(
                    id: "carry-\(task.id)",
                    title: task.title,
                    subtitle: "Carry-over · \(mins)m",
                    durationMinutes: mins,
                    subjectTagID: task.subjectTagID,
                    chapterID: task.chapterID,
                    qbankModuleID: task.qbankModuleID,
                    kind: task.kind,
                    category: .carryOver(taskID: task.id),
                    isSelectedByDefault: true
                )
            )
        }

        // 2. Spaced revisions due
        let revisions = dueSpacedRevisions(in: state, on: dayStart, calendar: calendar)
        for rev in revisions.prefix(extended ? 6 : 2) {
            let key = "\(rev.chapterID)|\(PlanItemKind.notes.rawValue)"
            guard !existingKeys.contains(key) else { continue }
            existingKeys.insert(key)
            items.append(
                PlanDayDraftItem(
                    id: "rev-\(rev.chapterID)",
                    title: "\(rev.chapterName) — Notes Revision",
                    subtitle: "\(rev.subjectName) · \(rev.intervalDays)d revisit · 20m",
                    durationMinutes: 20,
                    subjectTagID: tags.tag(forSubjectName: rev.subjectName)?.id,
                    chapterID: rev.chapterID,
                    kind: .notes,
                    category: .spacedRevision(chapterID: rev.chapterID, intervalDays: rev.intervalDays),
                    isSelectedByDefault: true
                )
            )
        }

        // 3. Flashcards due
        let hasFlashcardTask = alreadyOnTarget.contains { $0.kind == .flashcards && $0.chapterID == nil }
        if cardsDue > 0, !hasFlashcardTask {
            let mins = max(15, state.settings.calculatorFlashcardsMinutesPerDay)
            items.append(
                PlanDayDraftItem(
                    id: "flashcards-due",
                    title: "Daily Flashcards Review",
                    subtitle: "\(cardsDue) due · \(mins)m",
                    durationMinutes: mins,
                    subjectTagID: nil,
                    chapterID: nil,
                    kind: .flashcards,
                    category: .flashcardsDue(count: cardsDue),
                    isSelectedByDefault: true
                )
            )
        }

        // 4. Fixed immediate next lecture per active/tracked system (Option B: start unchecked)
        let systemItems = nextPerSystem(in: state, chapterHasCards: chapterHasCards)
        var emittedSystems = Set<String>()
        var emittedStepKeys = Set<String>()
        var activeScopeKeys = Set<String>()

        func firstAvailableStep(
            in sys: PlanSystem,
            subject: PlanSubject,
            preferredChapterID: String?,
            skipping: Set<String> = []
        ) -> (PlanChapter, PlanItemKind)? {
            let independentQB = subject.usesIndependentQBank
            var ordered = sys.chapters
            if let pref = preferredChapterID,
               let idx = ordered.firstIndex(where: { $0.id == pref }), idx > 0 {
                let first = ordered.remove(at: idx)
                ordered.insert(first, at: 0)
            }
            for ch in ordered where !scheduledChapterIDs.contains(ch.id) && !skipping.contains(ch.id) {
                let p = state.progress[ch.id]
                let req = requiredSteps(for: ch, usesIndependentQBank: independentQB, chapterHasCards: chapterHasCards)
                guard let nk = req.first(where: { !p.isDone($0) }) else { continue }
                let key = "\(ch.id)|\(nk.rawValue)"
                if !existingKeys.contains(key) {
                    return (ch, nk)
                }
            }
            return nil
        }

        func appendAnchorStep(subject: PlanSubject, system: PlanSystem, preferredChapterID: String?) {
            activeScopeKeys.insert("\(subject.id)|\(system.id)")
            guard emittedSystems.insert(system.id).inserted else { return }
            // The next lecture per system; the extended list offers the next few in order.
            let limit = extended ? 3 : 1
            var emittedHere = 0
            var skipped = Set<String>()
            while emittedHere < limit,
                  let (ch, nk) = firstAvailableStep(
                      in: system,
                      subject: subject,
                      preferredChapterID: emittedHere == 0 ? preferredChapterID : nil,
                      skipping: skipped
                  ) {
                skipped.insert(ch.id)
                let key = "\(ch.id)|\(nk.rawValue)"
                guard emittedStepKeys.insert(key).inserted else { continue }
                let duration = estimatedStepDuration(for: ch, kind: nk, in: state, chapterCardCount: chapterCardCount)
                let countPart: String = if nk == .flashcards, let c = chapterCardCount(ch), c > 0 {
                    " · \(c) cards"
                } else {
                    ""
                }
                items.append(
                    PlanDayDraftItem(
                        id: "upnext-\(ch.id)-\(nk.rawValue)",
                        title: PlanTask.chapterTitle(ch.name, kind: nk),
                        subtitle: "\(subject.name) › \(system.name)\(countPart) · \(duration)m",
                        durationMinutes: duration,
                        subjectTagID: tags.tag(forSubjectName: subject.name)?.id,
                        chapterID: ch.id,
                        subjectID: subject.id,
                        systemID: system.id,
                        kind: nk,
                        category: .upNext(chapterID: ch.id, kind: nk),
                        isSelectedByDefault: false
                    )
                )
                emittedHere += 1
            }
        }

        for item in systemItems {
            guard let subj = state.syllabus.subjects.first(where: { $0.id == item.subjectID }),
                  let sys = subj.systems.first(where: { $0.id == item.systemID }) else { continue }
            appendAnchorStep(subject: subj, system: sys, preferredChapterID: item.chapterID)
        }

        if emittedStepKeys.isEmpty, let fallback = next(in: state),
           let loc = state.syllabus.location(of: fallback.chapterID) {
            appendAnchorStep(subject: loc.subject, system: loc.system, preferredChapterID: fallback.chapterID)
        }

        let recentCutoff = calendar.date(byAdding: .day, value: -14, to: now) ?? now
        for subj in state.syllabus.subjects where subj.usesIndependentQBank {
            for sys in subj.systems {
                let scopeKey = "\(subj.id)|\(sys.id)"
                guard !activeScopeKeys.contains(scopeKey) else { continue }
                let hadRecentVideo = sys.chapters.contains { ch in
                    [state.progress[ch.id].video, state.progress[ch.id].flashcards]
                        .compactMap { $0 }
                        .contains { $0 >= recentCutoff }
                }
                let hadRecentQBank = subj.qbankModules.contains { mod in
                    subj.resolvedSystemID(for: mod) == sys.id
                        && (state.progress[qbankModule: mod.id].completedAt ?? .distantPast) >= recentCutoff
                }
                if hadRecentVideo || hadRecentQBank {
                    activeScopeKeys.insert(scopeKey)
                }
            }
        }
        if activeScopeKeys.isEmpty {
            for subj in state.syllabus.subjects where subj.usesIndependentQBank {
                activeScopeKeys.insert("\(subj.id)|any")
            }
        }

        // 5. Already-ready independent QBanks based purely on watched + already-scheduled lectures (max 2, Option B unchecked)
        let readyQBanks = relevantQBankCandidates(
            in: state,
            scheduledChapterIDs: scheduledChapterIDs,
            selectedDraftChapterIDs: [],
            optionDraftChapterIDs: [],
            activeSystemKeys: activeScopeKeys,
            excludeModuleIDs: existingQBankIDs.union(carryOverQBankIDs),
            includeUnrelated: extended
        )
        .filter { extended || $0.relevance >= .partialWatchedOrPlanned || $0.relevance == .unlinkedFallback }

        // Extended list: lectures already watched whose flashcards are still waiting.
        if extended {
            var catchUp = 0
            outer: for subj in state.syllabus.subjects {
                for sys in subj.systems {
                    for ch in sys.chapters {
                        guard catchUp < 4 else { break outer }
                        let p = state.progress[ch.id]
                        guard p.video != nil, p.flashcards == nil, chapterHasCards(ch),
                              !scheduledChapterIDs.contains(ch.id) else { continue }
                        let key = "\(ch.id)|\(PlanItemKind.flashcards.rawValue)"
                        guard !existingKeys.contains(key), emittedStepKeys.insert(key).inserted else { continue }
                        let duration = estimatedStepDuration(for: ch, kind: .flashcards, in: state, chapterCardCount: chapterCardCount)
                        let countPart: String = if let c = chapterCardCount(ch), c > 0 { " · \(c) cards" } else { "" }
                        items.append(
                            PlanDayDraftItem(
                                id: "upnext-\(ch.id)-\(PlanItemKind.flashcards.rawValue)",
                                title: PlanTask.chapterTitle(ch.name, kind: .flashcards),
                                subtitle: "Catch-up · \(subj.name) › \(sys.name)\(countPart) · \(duration)m",
                                durationMinutes: duration,
                                subjectTagID: tags.tag(forSubjectName: subj.name)?.id,
                                chapterID: ch.id,
                                subjectID: subj.id,
                                systemID: sys.id,
                                kind: .flashcards,
                                category: .upNext(chapterID: ch.id, kind: .flashcards),
                                isSelectedByDefault: false
                            )
                        )
                        catchUp += 1
                    }
                }
            }
        }

        for cand in readyQBanks.prefix(extended ? 6 : 2) {
            let mod = cand.module
            let duration = estimatedQBankMinutes(for: mod, fallbackMinutesPerChapter: state.settings.calculatorQBankMinutesPerChapter)
            let reasonText = cand.reasonLabel.map { " · \($0)" } ?? ""
            let countText = mod.questionCount > 0 ? " · \(mod.questionCount) MCQs" : ""
            items.append(
                PlanDayDraftItem(
                    id: "sysqbank-\(mod.id)",
                    title: PlanTask.qbankModuleTitle(mod.title),
                    subtitle: "\(cand.subjectName) › \(cand.systemName)\(reasonText)\(countText) · \(duration)m",
                    durationMinutes: duration,
                    subjectTagID: tags.tag(forSubjectName: cand.subjectName)?.id,
                    chapterID: nil,
                    qbankModuleID: mod.id,
                    subjectID: cand.subjectID,
                    systemID: cand.systemID,
                    kind: .qbank,
                    category: .systemQBank(
                        subjectID: cand.subjectID,
                        systemID: cand.systemID,
                        moduleID: mod.id,
                        questionCount: mod.questionCount
                    ),
                    isSelectedByDefault: false
                )
            )
        }

        return items
    }

    /// Computes live follow-up tasks driven by the lectures currently selected in Plan Day:
    /// selected lecture's Flashcards (30s per card rounded up to 5-min blocks), +1 next
    /// sequential lecture per selected system (or embedded chapter QBank when not using
    /// independent QBanks), plus up to 2 newly unlocked related QBank modules.
    public static func planDayAdaptiveFollowUps(
        in state: PlanState,
        alreadyScheduledChapterIDs: Set<String>,
        selectedLectureChapterIDs: [String],
        existingDraftChapterKindKeys: Set<String>,
        existingDraftQBankIDs: Set<String>,
        activeSystemKeys: Set<String>,
        tags: SubjectTagList,
        chapterHasCards: (PlanChapter) -> Bool = { !$0.allTags.isEmpty },
        chapterCardCount: (PlanChapter) -> Int? = { _ in nil }
    ) -> [PlanDayDraftItem] {
        guard !selectedLectureChapterIDs.isEmpty else { return [] }

        var followUps: [PlanDayDraftItem] = []
        var emittedKeys = existingDraftChapterKindKeys
        var touchedScopes = activeSystemKeys
        let selectedSet = Set(selectedLectureChapterIDs)

        // Group selected chapters by system in order of selection.
        var orderedSystemIDs: [String] = []
        var systemLookup: [String: (subject: PlanSubject, system: PlanSystem)] = [:]
        for cid in selectedLectureChapterIDs {
            guard let loc = state.syllabus.location(of: cid) else { continue }
            touchedScopes.insert("\(loc.subject.id)|\(loc.system.id)")
            if systemLookup[loc.system.id] == nil {
                orderedSystemIDs.append(loc.system.id)
                systemLookup[loc.system.id] = (loc.subject, loc.system)
            }
        }

        // Selected lecture follow-ups (Flashcards at 30s/card, embedded QBank when non-independent) + next sequential lecture.
        for sysID in orderedSystemIDs {
            guard let pair = systemLookup[sysID] else { continue }
            let subj = pair.subject
            let sys = pair.system
            let independentQB = subj.usesIndependentQBank

            for ch in sys.chapters where selectedSet.contains(ch.id) {
                // Selected lecture's chapter Flashcards (30 sec per card rounded up to 5m blocks)
                if state.progress[ch.id].flashcards == nil {
                    let knownCount = chapterCardCount(ch)
                    let hasCardsForChapter = knownCount.map { $0 > 0 } ?? chapterHasCards(ch)
                    if hasCardsForChapter {
                        let fcKey = "\(ch.id)|\(PlanItemKind.flashcards.rawValue)"
                        if emittedKeys.insert(fcKey).inserted {
                            let dur = estimatedStepDuration(
                                for: ch,
                                kind: .flashcards,
                                in: state,
                                chapterCardCount: chapterCardCount
                            )
                            let countPart: String = if let knownCount, knownCount > 0 {
                                " · \(knownCount) cards"
                            } else {
                                ""
                            }
                            followUps.append(
                                PlanDayDraftItem(
                                    id: "upnext-\(ch.id)-\(PlanItemKind.flashcards.rawValue)",
                                    title: PlanTask.chapterTitle(ch.name, kind: .flashcards),
                                    subtitle: "\(subj.name) › \(sys.name)\(countPart) · \(dur)m",
                                    durationMinutes: dur,
                                    subjectTagID: tags.tag(forSubjectName: subj.name)?.id,
                                    chapterID: ch.id,
                                    subjectID: subj.id,
                                    systemID: sys.id,
                                    kind: .flashcards,
                                    category: .upNext(chapterID: ch.id, kind: .flashcards),
                                    isSelectedByDefault: false
                                )
                            )
                        }
                    }
                }

                // For non-independent systems, also surface the selected chapter's own QBank if undone.
                if !independentQB, state.progress[ch.id].qbank == nil {
                    let key = "\(ch.id)|\(PlanItemKind.qbank.rawValue)"
                    if emittedKeys.insert(key).inserted {
                        let dur = estimatedStepDuration(for: ch, kind: .qbank, in: state, chapterCardCount: chapterCardCount)
                        followUps.append(
                            PlanDayDraftItem(
                                id: "upnext-\(ch.id)-\(PlanItemKind.qbank.rawValue)",
                                title: PlanTask.chapterTitle(ch.name, kind: .qbank),
                                subtitle: "\(subj.name) › \(sys.name) · \(dur)m",
                                durationMinutes: dur,
                                subjectTagID: tags.tag(forSubjectName: subj.name)?.id,
                                chapterID: ch.id,
                                subjectID: subj.id,
                                systemID: sys.id,
                                kind: .qbank,
                                category: .upNext(chapterID: ch.id, kind: .qbank),
                                isSelectedByDefault: false
                            )
                        )
                    }
                }
            }

            let highestSelectedIdx = sys.chapters.indices.last {
                selectedSet.contains(sys.chapters[$0].id)
            } ?? -1

            var nextIndices = Array((highestSelectedIdx + 1)..<sys.chapters.count)
            if highestSelectedIdx > 0 {
                nextIndices += Array(0..<highestSelectedIdx)
            }

            for idx in nextIndices {
                let ch = sys.chapters[idx]
                guard !selectedSet.contains(ch.id), !alreadyScheduledChapterIDs.contains(ch.id) else {
                    continue
                }
                let p = state.progress[ch.id]
                let req = requiredSteps(for: ch, usesIndependentQBank: independentQB, chapterHasCards: chapterHasCards)
                guard let nk = req.first(where: { !p.isDone($0) }) else { continue }
                let key = "\(ch.id)|\(nk.rawValue)"
                guard emittedKeys.insert(key).inserted else { continue }
                let dur = estimatedStepDuration(for: ch, kind: nk, in: state, chapterCardCount: chapterCardCount)
                let countPart: String = if nk == .flashcards, let c = chapterCardCount(ch), c > 0 {
                    " · \(c) cards"
                } else {
                    ""
                }
                followUps.append(
                    PlanDayDraftItem(
                        id: "upnext-\(ch.id)-\(nk.rawValue)",
                        title: PlanTask.chapterTitle(ch.name, kind: nk),
                        subtitle: "\(subj.name) › \(sys.name)\(countPart) · \(dur)m",
                        durationMinutes: dur,
                        subjectTagID: tags.tag(forSubjectName: subj.name)?.id,
                        chapterID: ch.id,
                        subjectID: subj.id,
                        systemID: sys.id,
                        kind: nk,
                        category: .upNext(chapterID: ch.id, kind: nk),
                        isSelectedByDefault: false
                    )
                )
                break
            }
        }

        // Up to 2 related independent QBank modules unlocked/matched by selected lectures.
        let candidates = relevantQBankCandidates(
            in: state,
            scheduledChapterIDs: alreadyScheduledChapterIDs,
            selectedDraftChapterIDs: selectedSet,
            optionDraftChapterIDs: [],
            activeSystemKeys: touchedScopes,
            excludeModuleIDs: existingDraftQBankIDs,
            includeUnrelated: false
        )
        .filter { $0.relevance >= .partialWatchedOrPlanned }

        let directlyTriggered = candidates.filter { cand in
            !selectedSet.isDisjoint(with: cand.module.linkedChapterIDs)
        }
        let remainder = candidates.filter { cand in
            selectedSet.isDisjoint(with: cand.module.linkedChapterIDs)
        }
        for cand in (directlyTriggered + remainder).prefix(2) {
            let mod = cand.module
            let duration = estimatedQBankMinutes(for: mod, fallbackMinutesPerChapter: state.settings.calculatorQBankMinutesPerChapter)
            let reasonText = cand.reasonLabel.map { " · \($0)" } ?? ""
            let countText = mod.questionCount > 0 ? " · \(mod.questionCount) MCQs" : ""
            followUps.append(
                PlanDayDraftItem(
                    id: "sysqbank-\(mod.id)",
                    title: PlanTask.qbankModuleTitle(mod.title),
                    subtitle: "\(cand.subjectName) › \(cand.systemName)\(reasonText)\(countText) · \(duration)m",
                    durationMinutes: duration,
                    subjectTagID: tags.tag(forSubjectName: cand.subjectName)?.id,
                    chapterID: nil,
                    qbankModuleID: mod.id,
                    subjectID: cand.subjectID,
                    systemID: cand.systemID,
                    kind: .qbank,
                    category: .systemQBank(
                        subjectID: cand.subjectID,
                        systemID: cand.systemID,
                        moduleID: mod.id,
                        questionCount: mod.questionCount
                    ),
                    isSelectedByDefault: false
                )
            )
        }

        return followUps
    }

    /// Automatically inserts/updates breaks whenever a single selected task or combined
    /// consecutive selected study tasks reach `>= 90` minutes without an intervening break.
    public static func reconcileAutoBreaks(
        items: [PlanDayDraftItem],
        selectedIDs: Set<String>,
        defaultBreakMinutes: Int,
        suppressedAutoBreakAfterIDs: Set<String> = []
    ) -> (items: [PlanDayDraftItem], selectedIDs: Set<String>) {
        let clampedBreak = max(5, min(60, defaultBreakMinutes))
        let nonAuto = items.filter { item in
            if case .breakBlock(let isAuto) = item.category, isAuto {
                return false
            }
            return true
        }

        var nextSelected = Set(nonAuto.map(\.id)).intersection(selectedIDs)
        var result: [PlanDayDraftItem] = []
        var consecutiveStudyMinutes = 0

        for idx in nonAuto.indices {
            let item = nonAuto[idx]
            result.append(item)
            guard nextSelected.contains(item.id) else { continue }

            if item.isBreak {
                consecutiveStudyMinutes = 0
                continue
            }

            consecutiveStudyMinutes += max(0, item.durationMinutes)
            if consecutiveStudyMinutes >= 90 {
                let nextSelectedItem = nonAuto[(idx + 1)...].first { nextSelected.contains($0.id) }
                let alreadyHasBreakNext = nextSelectedItem?.isBreak == true
                if !alreadyHasBreakNext, !suppressedAutoBreakAfterIDs.contains(item.id) {
                    let autoID = "autobreak-after-\(item.id)"
                    let autoBreak = PlanDayDraftItem(
                        id: autoID,
                        title: "Break",
                        subtitle: "Auto break (90m+ focus) · \(clampedBreak)m",
                        durationMinutes: clampedBreak,
                        subjectTagID: nil,
                        chapterID: nil,
                        qbankModuleID: nil,
                        kind: nil,
                        category: .breakBlock(isAuto: true),
                        isSelectedByDefault: true
                    )
                    result.append(autoBreak)
                    nextSelected.insert(autoID)
                    consecutiveStudyMinutes = 0
                }
            }
        }

        return (result, nextSelected)
    }

    /// Returns the insertion index for a custom break: right after the latest
    /// checked study task in list order (or after the latest checked non-auto-break item),
    /// never at the start of the day.
    public static func recommendedBreakInsertIndex(
        in items: [PlanDayDraftItem],
        selectedIDs: Set<String>
    ) -> Int {
        if let lastCheckedTaskIdx = items.indices.last(where: {
            selectedIDs.contains(items[$0].id) && !items[$0].isBreak
        }) {
            return lastCheckedTaskIdx + 1
        }
        if let lastCheckedNonAutoIdx = items.indices.last(where: {
            guard selectedIDs.contains(items[$0].id) else { return false }
            if case .breakBlock(true) = items[$0].category { return false }
            return true
        }) {
            return lastCheckedNonAutoIdx + 1
        }
        return items.count
    }

    /// Computes a break-end alarm briefing whose motivational copy depends strictly on
    /// how much of today's planned non-break task list is finished (never the clock time).
    public static func breakEndBriefing(
        for breakTask: PlanTask,
        state: PlanState,
        tasks: PlanTaskList,
        studiedSecondsToday: Int,
        cardsDue: Int,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> BreakEndBriefing {
        let dayStart = calendar.startOfDay(for: breakTask.day ?? now)
        let plannedToday = PlanSchedule.planned(on: dayStart, in: tasks, calendar: calendar)
        let studyTasks = plannedToday.filter { !$0.isBreak }
        let totalCount = studyTasks.count
        let completedCount = studyTasks.filter { $0.isDone(in: state.progress) }.count
        let remainingCount = max(0, totalCount - completedCount)
        let fraction = totalCount > 0 ? Double(completedCount) / Double(totalCount) : 0

        let headline: String
        let subline: String
        if totalCount == 0 {
            headline = "Break complete — ready when you are."
            subline = "Pick your next study block to keep today moving."
        } else if remainingCount == 0 {
            headline = "Today's planned list is cleared."
            subline = "All \(totalCount) planned block\(totalCount == 1 ? "" : "s") complete — anything extra is bonus."
        } else if totalCount >= 2 && remainingCount == 1 {
            headline = "Last task on today's plan. Bring it home."
            subline = "\(completedCount) of \(totalCount) planned tasks finished — one final block left."
        } else if completedCount == 0 {
            headline = "Just getting started on today's plan."
            subline = "\(totalCount) planned block\(totalCount == 1 ? "" : "s") ahead — the first one sets your rhythm."
        } else if fraction < 0.35 {
            headline = "You're on the board — keep rolling."
            subline = "\(completedCount) of \(totalCount) planned tasks complete — steady blocks add up fast."
        } else if fraction < 0.70 {
            headline = "Past the halfway mark on today's plan."
            subline = "\(completedCount) of \(totalCount) planned tasks complete — stay locked into the rhythm."
        } else {
            headline = "You're almost done with today's plan."
            subline = "\(completedCount) of \(totalCount) tasks complete — only \(remainingCount) left."
        }

        let undoneStudy = studyTasks.filter { !$0.isDone(in: state.progress) }
        let breakAnchorMin = breakTask.startMinutes ?? 0
        let nextTask = undoneStudy.first { ($0.startMinutes ?? Int.max) >= breakAnchorMin } ?? undoneStudy.first
        let afterNext = undoneStudy.first { $0.id != nextTask?.id }

        let remainingStudyMins = undoneStudy.reduce(0) { $0 + max(5, $1.durationMinutes ?? PlanTask.defaultDuration) }
        let breakEndMinutes = breakTask.endMinutes ?? (breakAnchorMin + max(5, breakTask.durationMinutes ?? PlanTask.defaultDuration))
        let breakEndDate = calendar.date(byAdding: .minute, value: breakEndMinutes, to: dayStart) ?? now

        let laterBreaksMins = plannedToday
            .filter { $0.isBreak && $0.id != breakTask.id && !$0.isDone(in: state.progress) && ($0.startMinutes ?? 0) >= breakEndMinutes }
            .reduce(0) { $0 + max(5, $1.durationMinutes ?? PlanTask.defaultDuration) }

        let projectedFinish = remainingStudyMins > 0
            ? max(now, breakEndDate).addingTimeInterval(TimeInterval((remainingStudyMins + laterBreaksMins) * 60))
            : nil

        var subjectName: String?
        var systemName: String?
        if let cid = nextTask?.chapterID, let loc = state.syllabus.location(of: cid) {
            subjectName = loc.subject.name
            systemName = loc.system.name
        } else if let qid = nextTask?.qbankModuleID, let qLoc = state.syllabus.qbankLocation(of: qid) {
            subjectName = qLoc.subject.name
            let sysID = qLoc.subject.resolvedSystemID(for: qLoc.module)
            systemName = qLoc.subject.systems.first(where: { $0.id == sysID })?.name ?? qLoc.module.systemName
        }

        let doneToday = today(state.progress, now: now, calendar: calendar)
        let daysToExam: Int? = state.settings.examDate.map { max(0, days(from: now, to: $0, calendar: calendar)) }

        return BreakEndBriefing(
            breakTaskID: breakTask.id,
            breakTitle: breakTask.title,
            breakEndDate: breakEndDate,
            headline: headline,
            subline: subline,
            completedTasksCount: completedCount,
            totalPlannedTasksCount: totalCount,
            completionFraction: fraction,
            studiedMinutesToday: max(0, studiedSecondsToday / 60),
            remainingPlannedMinutesToday: remainingStudyMins,
            videosDoneToday: doneToday.videos,
            videoGoal: max(0, state.settings.dailyVideoGoal),
            qbanksDoneToday: doneToday.qbanks,
            qbankGoal: max(0, state.settings.dailyQBankGoal),
            cardsDue: max(0, cardsDue),
            nextTask: nextTask,
            nextTaskSubjectName: subjectName,
            nextTaskSystemName: systemName,
            afterNextTask: afterNext,
            projectedFinishTime: projectedFinish,
            examName: state.settings.examName,
            daysUntilExam: daysToExam
        )
    }

    /// Identifies the most recently studied (subject, system) pair across `PlanProgress`,
    /// falling back to the active next system or first tagged system when no progress exists yet.
    public static func mostRecentlyStudiedSystem(in state: PlanState) -> LatestStudiedScope? {
        func systemTagQuery(_ sys: PlanSystem, in syllabus: PlanSyllabus) -> String? {
            let tags = Array(Set(sys.chapters.flatMap(\.allTags))).sorted()
            guard !tags.isEmpty else { return nil }
            let firstParts = tags[0].components(separatedBy: "::")
            if firstParts.count >= 4 {
                let prefix = "\(firstParts[0])::\(firstParts[1])::\(firstParts[2])::"
                if tags.allSatisfy({ $0.hasPrefix(prefix) }) {
                    let otherHasSamePrefix = syllabus.subjects.contains { subj in
                        subj.systems.contains { otherSys in
                            otherSys.id != sys.id && otherSys.chapters.contains { ch in
                                ch.allTags.contains { $0.hasPrefix(prefix) }
                            }
                        }
                    }
                    if !otherHasSamePrefix {
                        return "\"tag:\(prefix)*\""
                    }
                }
            }
            if tags.count == 1 {
                return "\"tag:\(tags[0])\""
            }
            return "(" + tags.map { "\"tag:\($0)\"" }.joined(separator: " OR ") + ")"
        }

        var best: (subject: PlanSubject, system: PlanSystem, date: Date)?
        for subject in state.syllabus.subjects {
            for system in subject.systems {
                var latest: Date?
                for chapter in system.chapters {
                    let p = state.progress[chapter.id]
                    let candidates: [Date?] = [
                        p.video,
                        p.qbank,
                        p.notes,
                        p.flashcards,
                        p.lastRevisedAt,
                        p.updatedAt > .distantPast && !p.isEmpty ? p.updatedAt : nil,
                    ]
                    if let d = candidates.compactMap({ $0 }).max(), latest.map({ d > $0 }) ?? true {
                        latest = d
                    }
                }
                for mod in subject.qbankModules where subject.resolvedSystemID(for: mod) == system.id {
                    let mp = state.progress[qbankModule: mod.id]
                    let candidates: [Date?] = [
                        mp.completedAt,
                        mp.updatedAt > .distantPast && !mp.isEmpty ? mp.updatedAt : nil,
                    ]
                    if let d = candidates.compactMap({ $0 }).max(), latest.map({ d > $0 }) ?? true {
                        latest = d
                    }
                }
                if let latest {
                    if best.map({ latest > $0.date }) ?? true {
                        best = (subject, system, latest)
                    }
                }
            }
        }

        if let best {
            return LatestStudiedScope(
                subjectID: best.subject.id,
                subjectName: best.subject.name,
                systemID: best.system.id,
                systemName: best.system.name,
                lastActivityAt: best.date,
                tagQuery: systemTagQuery(best.system, in: state.syllabus)
            )
        }

        if let nextItem = nextPerSystem(in: state).first,
           let subj = state.syllabus.subjects.first(where: { $0.id == nextItem.subjectID }),
           let sys = subj.systems.first(where: { $0.id == nextItem.systemID }) {
            return LatestStudiedScope(
                subjectID: subj.id,
                subjectName: subj.name,
                systemID: sys.id,
                systemName: sys.name,
                lastActivityAt: nil,
                tagQuery: systemTagQuery(sys, in: state.syllabus)
            )
        }

        for subj in state.syllabus.subjects {
            for sys in subj.systems {
                if let q = systemTagQuery(sys, in: state.syllabus) {
                    return LatestStudiedScope(
                        subjectID: subj.id,
                        subjectName: subj.name,
                        systemID: sys.id,
                        systemName: sys.name,
                        lastActivityAt: nil,
                        tagQuery: q
                    )
                }
            }
        }
        return nil
    }
}

public struct VideoWorkload: Sendable, Equatable {
    public var knownCount: Int
    public var estimatedCount: Int
    public var rawKnownMinutes: Int
    public var rawEstimatedMinutes: Int
    public var knownAdjustedMinutes: Int
    public var estimatedAdjustedMinutes: Int

    public var remainingChapters: Int { knownCount + estimatedCount }
    public var totalRawMinutes: Int { rawKnownMinutes + rawEstimatedMinutes }
    public var totalAdjustedMinutes: Int { knownAdjustedMinutes + estimatedAdjustedMinutes }

    public init(
        knownCount: Int = 0,
        estimatedCount: Int = 0,
        rawKnownMinutes: Int = 0,
        rawEstimatedMinutes: Int = 0,
        knownAdjustedMinutes: Int = 0,
        estimatedAdjustedMinutes: Int = 0
    ) {
        self.knownCount = knownCount
        self.estimatedCount = estimatedCount
        self.rawKnownMinutes = rawKnownMinutes
        self.rawEstimatedMinutes = rawEstimatedMinutes
        self.knownAdjustedMinutes = knownAdjustedMinutes
        self.estimatedAdjustedMinutes = estimatedAdjustedMinutes
    }
}

public struct TimeframeProjection: Sendable, Equatable {
    public var targetDate: Date
    public var calendarDaysLeft: Int
    public var studyDaysLeft: Int
    public var remainingVideoMinutes: Int
    public var remainingQBankChapters: Int
    public var remainingQBankMinutes: Int
    public var flashcardsDailyMinutes: Int
    public var syllabusPerStudyDayMinutes: Int
    public var requiredDailyMinutes: Int
    public var doneTodayMinutes: Int
    public var leftTodayMinutes: Int

    public var totalSyllabusMinutesLeft: Int { remainingVideoMinutes + remainingQBankMinutes }
}

public struct SpacedRevisionItem: Sendable, Equatable, Identifiable {
    public var id: String { chapterID }
    public var chapterID: String
    public var chapterName: String
    public var systemName: String
    public var subjectName: String
    public var stageIndex: Int
    public var intervalDays: Int
    public var dueDate: Date
    public var daysOverdue: Int
}

public struct DailyChapterSummary: Sendable, Equatable, Identifiable {
    public var id: String { chapterID }
    public var chapterID: String
    public var chapterName: String
    public var systemName: String
    public var subjectName: String
    public var videoDone: Bool
    public var qbankDone: Bool
    public var flashcardsDone: Bool
    public var hasCards: Bool
    public var qbankResult: QBankResult?
    public var isChapterComplete: Bool
    public var usesIndependentQBank: Bool
    public var lastTouched: Date

    public init(
        chapterID: String,
        chapterName: String,
        systemName: String,
        subjectName: String,
        videoDone: Bool,
        qbankDone: Bool,
        flashcardsDone: Bool,
        hasCards: Bool,
        qbankResult: QBankResult?,
        isChapterComplete: Bool,
        usesIndependentQBank: Bool = false,
        lastTouched: Date
    ) {
        self.chapterID = chapterID
        self.chapterName = chapterName
        self.systemName = systemName
        self.subjectName = subjectName
        self.videoDone = videoDone
        self.qbankDone = qbankDone
        self.flashcardsDone = flashcardsDone
        self.hasCards = hasCards
        self.qbankResult = qbankResult
        self.isChapterComplete = isChapterComplete
        self.usesIndependentQBank = usesIndependentQBank
        self.lastTouched = lastTouched
    }
}

public struct DailyQBankSummary: Sendable, Equatable, Identifiable {
    public var id: String { moduleID }
    public var moduleID: String
    public var title: String
    public var subjectName: String
    public var systemName: String
    public var questionCount: Int
    public var result: QBankResult?
    public var completedAt: Date

    public init(
        moduleID: String,
        title: String,
        subjectName: String,
        systemName: String,
        questionCount: Int,
        result: QBankResult?,
        completedAt: Date
    ) {
        self.moduleID = moduleID
        self.title = title
        self.subjectName = subjectName
        self.systemName = systemName
        self.questionCount = questionCount
        self.result = result
        self.completedAt = completedAt
    }
}

public struct EveningPayoff: Sendable, Equatable {
    public var beforeDailyMinutes: Int
    public var afterDailyMinutes: Int
    public var minutesSaved: Int
    public var completedTodayCount: Int
}

public enum QBankRelevance: Int, Sendable, Equatable, Comparable {
    case unrelated = 0
    case unlinkedFallback = 1
    case matchesDraftOption = 2
    case partialWatchedOrPlanned = 3
    case coveredByWatchedAndPlanned = 4
    case allWatched = 5

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public struct RankedQBankCandidate: Sendable, Equatable, Identifiable {
    public var id: String { module.id }
    public var subjectID: String
    public var subjectName: String
    public var systemID: String?
    public var systemName: String
    public var module: PlanQBankModule
    public var relevance: QBankRelevance
    public var matchedWatchedCount: Int
    public var matchedPlannedCount: Int
    public var matchedOptionCount: Int
    public var reasonLabel: String?

    public init(
        subjectID: String,
        subjectName: String,
        systemID: String?,
        systemName: String,
        module: PlanQBankModule,
        relevance: QBankRelevance,
        matchedWatchedCount: Int,
        matchedPlannedCount: Int,
        matchedOptionCount: Int,
        reasonLabel: String?
    ) {
        self.subjectID = subjectID
        self.subjectName = subjectName
        self.systemID = systemID
        self.systemName = systemName
        self.module = module
        self.relevance = relevance
        self.matchedWatchedCount = matchedWatchedCount
        self.matchedPlannedCount = matchedPlannedCount
        self.matchedOptionCount = matchedOptionCount
        self.reasonLabel = reasonLabel
    }
}

public struct PlanDayDraftItem: Sendable, Equatable, Identifiable {
    public enum Category: Sendable, Equatable {
        case carryOver(taskID: String)
        case spacedRevision(chapterID: String, intervalDays: Int)
        case flashcardsDue(count: Int)
        case upNext(chapterID: String, kind: PlanItemKind)
        case systemQBank(subjectID: String, systemID: String?, moduleID: String, questionCount: Int)
        case breakBlock(isAuto: Bool)
        case custom
    }

    public var id: String
    public var title: String
    public var subtitle: String
    public var durationMinutes: Int
    public var subjectTagID: String?
    public var chapterID: String?
    public var qbankModuleID: String?
    public var subjectID: String?
    public var systemID: String?
    public var kind: PlanItemKind?
    public var category: Category
    public var isSelectedByDefault: Bool

    public var isBreak: Bool {
        if case .breakBlock = category { return true }
        return false
    }

    public init(
        id: String,
        title: String,
        subtitle: String,
        durationMinutes: Int,
        subjectTagID: String?,
        chapterID: String?,
        qbankModuleID: String? = nil,
        subjectID: String? = nil,
        systemID: String? = nil,
        kind: PlanItemKind?,
        category: Category,
        isSelectedByDefault: Bool
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.durationMinutes = durationMinutes
        self.subjectTagID = subjectTagID
        self.chapterID = chapterID
        self.qbankModuleID = qbankModuleID
        self.subjectID = subjectID
        self.systemID = systemID
        self.kind = kind
        self.category = category
        self.isSelectedByDefault = isSelectedByDefault
    }
}

public struct BreakEndBriefing: Sendable, Equatable, Identifiable {
    public var id: String { breakTaskID }
    public var breakTaskID: String
    public var breakTitle: String
    public var breakEndDate: Date
    public var headline: String
    public var subline: String
    public var completedTasksCount: Int
    public var totalPlannedTasksCount: Int
    public var completionFraction: Double
    public var studiedMinutesToday: Int
    public var remainingPlannedMinutesToday: Int
    public var videosDoneToday: Int
    public var videoGoal: Int
    public var qbanksDoneToday: Int
    public var qbankGoal: Int
    public var cardsDue: Int
    public var nextTask: PlanTask?
    public var nextTaskSubjectName: String?
    public var nextTaskSystemName: String?
    public var afterNextTask: PlanTask?
    public var projectedFinishTime: Date?
    public var examName: String
    public var daysUntilExam: Int?

    public var remainingTasksCount: Int {
        max(0, totalPlannedTasksCount - completedTasksCount)
    }

    public var percentComplete: Int {
        Int((completionFraction * 100).rounded())
    }

    public var isNearFinish: Bool {
        totalPlannedTasksCount > 0 && (remainingTasksCount <= 1 || completionFraction >= 0.70)
    }

    public init(
        breakTaskID: String,
        breakTitle: String,
        breakEndDate: Date,
        headline: String,
        subline: String,
        completedTasksCount: Int,
        totalPlannedTasksCount: Int,
        completionFraction: Double,
        studiedMinutesToday: Int,
        remainingPlannedMinutesToday: Int,
        videosDoneToday: Int,
        videoGoal: Int,
        qbanksDoneToday: Int,
        qbankGoal: Int,
        cardsDue: Int,
        nextTask: PlanTask?,
        nextTaskSubjectName: String?,
        nextTaskSystemName: String?,
        afterNextTask: PlanTask?,
        projectedFinishTime: Date?,
        examName: String,
        daysUntilExam: Int?
    ) {
        self.breakTaskID = breakTaskID
        self.breakTitle = breakTitle
        self.breakEndDate = breakEndDate
        self.headline = headline
        self.subline = subline
        self.completedTasksCount = completedTasksCount
        self.totalPlannedTasksCount = totalPlannedTasksCount
        self.completionFraction = completionFraction
        self.studiedMinutesToday = studiedMinutesToday
        self.remainingPlannedMinutesToday = remainingPlannedMinutesToday
        self.videosDoneToday = videosDoneToday
        self.videoGoal = videoGoal
        self.qbanksDoneToday = qbanksDoneToday
        self.qbankGoal = qbankGoal
        self.cardsDue = cardsDue
        self.nextTask = nextTask
        self.nextTaskSubjectName = nextTaskSubjectName
        self.nextTaskSystemName = nextTaskSystemName
        self.afterNextTask = afterNextTask
        self.projectedFinishTime = projectedFinishTime
        self.examName = examName
        self.daysUntilExam = daysUntilExam
    }
}

public struct LatestStudiedScope: Sendable, Equatable {
    public var subjectID: String
    public var subjectName: String
    public var systemID: String
    public var systemName: String
    public var lastActivityAt: Date?
    public var tagQuery: String?

    public init(
        subjectID: String,
        subjectName: String,
        systemID: String,
        systemName: String,
        lastActivityAt: Date?,
        tagQuery: String?
    ) {
        self.subjectID = subjectID
        self.subjectName = subjectName
        self.systemID = systemID
        self.systemName = systemName
        self.lastActivityAt = lastActivityAt
        self.tagQuery = tagQuery
    }
}
