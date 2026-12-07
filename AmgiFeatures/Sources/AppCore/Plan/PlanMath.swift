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
            for system in subject.systems {
                for chapter in system.chapters {
                    let p = state.progress[chapter.id]
                    guard let completedAt = p.completedAt else { continue }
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
        chapterHasCards: (PlanChapter) -> Bool = { $0.tag != nil },
        calendar: Calendar = .current
    ) -> [DailyChapterSummary] {
        var result: [DailyChapterSummary] = []

        for subject in state.syllabus.subjects {
            for system in subject.systems {
                for chapter in system.chapters {
                    let p = state.progress[chapter.id]
                    let touchedDates = [p.video, p.qbank, p.flashcards, p.notes, p.lastRevisedAt].compactMap { $0 }
                    let dayTouches = touchedDates.filter { calendar.isDate($0, inSameDayAs: day) }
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
                            isChapterComplete: p.isComplete,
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

    public static func eveningPacePayoff(
        state: PlanState,
        studiedTodaySeconds: TimeInterval = 0,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> EveningPayoff {
        let todayStart = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? now
        let targetDate = state.settings.effectiveTargetDate ?? calendar.date(byAdding: .month, value: 3, to: tomorrow) ?? tomorrow

        var beforeProgress = state.progress
        var todayCompleted = 0
        for (id, var p) in state.progress.chapters {
            var changed = false
            if let v = p.video, calendar.isDate(v, inSameDayAs: now) {
                p.video = nil
                changed = true
            }
            if let q = p.qbank, calendar.isDate(q, inSameDayAs: now) {
                p.qbank = nil
                changed = true
            }
            if state.progress[id].isComplete,
               let c = state.progress[id].completedAt,
               calendar.isDate(c, inSameDayAs: now) {
                todayCompleted += 1
            }
            if changed {
                beforeProgress.chapters[id] = p.isEmpty ? nil : p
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

    public static func planDayDraft(
        targetDay: Date,
        state: PlanState,
        tasks: PlanTaskList,
        tags: SubjectTagList,
        cardsDue: Int,
        chapterHasCards: (PlanChapter) -> Bool = { !$0.allTags.isEmpty },
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [PlanDayDraftItem] {
        let dayStart = calendar.startOfDay(for: targetDay)
        let todayStart = calendar.startOfDay(for: now)
        let alreadyOnTarget = PlanSchedule.planned(on: dayStart, in: tasks, calendar: calendar)
        let existingKeys = Set(alreadyOnTarget.compactMap { t -> String? in
            guard let cid = t.chapterID, let k = t.kind else { return nil }
            return "\(cid)|\(k.rawValue)"
        })

        var items: [PlanDayDraftItem] = []

        // 1. Carry-overs
        let carrySource: [PlanTask]
        if calendar.isDate(dayStart, inSameDayAs: todayStart) {
            carrySource = PlanSchedule.overdue(in: tasks, progress: state.progress, now: now, calendar: calendar)
        } else {
            carrySource = PlanSchedule.tasks(on: todayStart, in: tasks, progress: state.progress, now: now, calendar: calendar)
                .filter { !$0.isDone(in: state.progress) }
        }
        for task in carrySource where !alreadyOnTarget.contains(where: { $0.id == task.id }) {
            let mins = max(15, task.durationMinutes ?? PlanTask.defaultDuration)
            items.append(
                PlanDayDraftItem(
                    id: "carry-\(task.id)",
                    title: task.title,
                    subtitle: "Carry-over · \(mins)m",
                    durationMinutes: mins,
                    subjectTagID: task.subjectTagID,
                    chapterID: task.chapterID,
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

        // 4. Up Next chapters
        let targetDaily = state.settings.dailyStudyMinutes > 0 ? state.settings.dailyStudyMinutes : 240
        var accumulated = items.reduce(0) { $0 + $1.durationMinutes } + alreadyOnTarget.reduce(0) { $0 + ($1.durationMinutes ?? 30) }

        let systemItems = nextPerSystem(in: state, chapterHasCards: chapterHasCards)
        var addedChapters = 0
        for item in systemItems {
            let key = "\(item.chapterID)|\(item.nextKind.rawValue)"
            guard !existingKeys.contains(key) else { continue }
            let duration: Int = switch item.nextKind {
            case .video:
                state.videoDurations[item.chapterID].map { state.settings.suggestedVideoMinutes(forRawMinutes: $0) } ?? 45
            case .qbank:
                state.settings.calculatorQBankMinutesPerChapter
            case .flashcards:
                25
            case .notes:
                20
            }
            let select = addedChapters == 0 || accumulated + duration <= targetDaily
            accumulated += duration
            addedChapters += 1
            items.append(
                PlanDayDraftItem(
                    id: "upnext-\(item.chapterID)-\(item.nextKind.rawValue)",
                    title: PlanTask.chapterTitle(item.chapterName, kind: item.nextKind),
                    subtitle: "\(item.subjectName) › \(item.systemName) · \(duration)m",
                    durationMinutes: duration,
                    subjectTagID: tags.tag(forSubjectName: item.subjectName)?.id,
                    chapterID: item.chapterID,
                    kind: item.nextKind,
                    category: .upNext(chapterID: item.chapterID, kind: item.nextKind),
                    isSelectedByDefault: select
                )
            )
            if addedChapters >= 5 { break }
        }

        if addedChapters == 0, let fallback = next(in: state) {
            let key = "\(fallback.chapterID)|\(fallback.kind.rawValue)"
            if !existingKeys.contains(key) {
                let duration = fallback.kind == .video
                    ? (state.videoDurations[fallback.chapterID].map { state.settings.suggestedVideoMinutes(forRawMinutes: $0) } ?? 45)
                    : state.settings.calculatorQBankMinutesPerChapter
                items.append(
                    PlanDayDraftItem(
                        id: "fallback-\(fallback.chapterID)-\(fallback.kind.rawValue)",
                        title: PlanTask.chapterTitle(fallback.chapterName, kind: fallback.kind),
                        subtitle: "\(fallback.subjectName) › \(fallback.systemName) · \(duration)m",
                        durationMinutes: duration,
                        subjectTagID: tags.tag(forSubjectName: fallback.subjectName)?.id,
                        chapterID: fallback.chapterID,
                        kind: fallback.kind,
                        category: .upNext(chapterID: fallback.chapterID, kind: fallback.kind),
                        isSelectedByDefault: true
                    )
                )
            }
        }

        return items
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
    public var lastTouched: Date
}

public struct EveningPayoff: Sendable, Equatable {
    public var beforeDailyMinutes: Int
    public var afterDailyMinutes: Int
    public var minutesSaved: Int
    public var completedTodayCount: Int
}

public struct PlanDayDraftItem: Sendable, Equatable, Identifiable {
    public enum Category: Sendable, Equatable {
        case carryOver(taskID: String)
        case spacedRevision(chapterID: String, intervalDays: Int)
        case flashcardsDue(count: Int)
        case upNext(chapterID: String, kind: PlanItemKind)
    }

    public var id: String
    public var title: String
    public var subtitle: String
    public var durationMinutes: Int
    public var subjectTagID: String?
    public var chapterID: String?
    public var kind: PlanItemKind?
    public var category: Category
    public var isSelectedByDefault: Bool
}
