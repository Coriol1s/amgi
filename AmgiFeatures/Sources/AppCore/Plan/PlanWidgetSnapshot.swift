//
//  PlanWidgetSnapshot.swift
//  AppCore
//
//  What the Plan widgets show, written to the app group by the app.
//

public import Foundation

public struct PlanWidgetSnapshot: Codable, Sendable, Equatable {
    public var examName: String
    public var examDate: Date?
    public var syllabusFraction: Double
    public var streak: Int
    public var next: PlanNextItem?
    public var videosToday: Int
    public var qbanksToday: Int
    public var videoGoal: Int
    public var qbankGoal: Int
    public var cardsDue: Int
    public var snapshotDate: Date
    /// The next few unwatched chapters, so a widget tap can move on to the
    /// next one before the app runs.
    public var upcoming: [PlanNextItem]?
    /// Planner tasks for today: done and total.
    public var tasksDone: Int?
    public var tasksTotal: Int?
    /// Today's tasks (overdue ones included) and tomorrow's, for the Tasks
    /// and Timeline widgets. Filter with `forDay(_:)`.
    public var tasks: [PlanWidgetTask]?
    /// Per-subject progress, for the Subject Rings and Plan Progress widgets.
    public var subjects: [PlanWidgetSubject]?
    public var pace: PlanWidgetPace?

    public init(
        examName: String,
        examDate: Date?,
        syllabusFraction: Double,
        streak: Int,
        next: PlanNextItem?,
        videosToday: Int,
        qbanksToday: Int,
        videoGoal: Int,
        qbankGoal: Int,
        cardsDue: Int,
        snapshotDate: Date = Date(),
        upcoming: [PlanNextItem]? = nil,
        tasksDone: Int? = nil,
        tasksTotal: Int? = nil,
        tasks: [PlanWidgetTask]? = nil,
        subjects: [PlanWidgetSubject]? = nil,
        pace: PlanWidgetPace? = nil
    ) {
        self.examName = examName
        self.examDate = examDate
        self.syllabusFraction = syllabusFraction
        self.streak = streak
        self.next = next
        self.videosToday = videosToday
        self.qbanksToday = qbanksToday
        self.videoGoal = videoGoal
        self.qbankGoal = qbankGoal
        self.cardsDue = cardsDue
        self.snapshotDate = snapshotDate
        self.upcoming = upcoming
        self.tasksDone = tasksDone
        self.tasksTotal = tasksTotal
        self.tasks = tasks
        self.subjects = subjects
        self.pace = pace
    }

    /// Today's goals met, as a fraction (videos + QBanks).
    public var goalFraction: Double {
        let goal = videoGoal + qbankGoal
        guard goal > 0 else { return 0 }
        return min(1, Double(min(videosToday, videoGoal) + min(qbanksToday, qbankGoal)) / Double(goal))
    }

    /// Days left counted from `now`, so the widget stays right past midnight
    /// without a new snapshot.
    public func daysLeft(now: Date = Date()) -> Int? {
        examDate.map { max(0, PlanMath.days(from: now, to: $0)) }
    }

    public static let placeholder = PlanWidgetSnapshot(
        examName: "NEET PG",
        examDate: Calendar.current.date(byAdding: .day, value: 87, to: Date()),
        syllabusFraction: 0.38,
        streak: 12,
        next: PlanNextItem(chapterID: "", chapterName: "05 Heart failure", systemName: "Cardiology", subjectName: "Medicine", kind: .video),
        videosToday: 1,
        qbanksToday: 0,
        videoGoal: 2,
        qbankGoal: 1,
        cardsDue: 143,
        tasks: [
            PlanWidgetTask(id: "p1", title: "Heart failure — Video", day: Calendar.current.startOfDay(for: Date()), startMinutes: 9 * 60, endMinutes: 10 * 60 + 30, colorHex: "#EF5350", subjectName: "Medicine", done: true, chapterID: nil, kind: .video, priority: 4),
            PlanWidgetTask(id: "p2", title: "Fractures — QBank", day: Calendar.current.startOfDay(for: Date()), startMinutes: 11 * 60, endMinutes: 12 * 60, colorHex: "#A1887F", subjectName: "Orthopaedics", done: false, chapterID: nil, kind: .qbank, priority: 4),
            PlanWidgetTask(id: "p3", title: "Revise Anki", day: Calendar.current.startOfDay(for: Date()), startMinutes: 16 * 60, endMinutes: 17 * 60, colorHex: "#64B5F6", subjectName: "Microbiology", done: false, chapterID: nil, kind: .flashcards, priority: 4),
            PlanWidgetTask(id: "p4", title: "Clinic notes", day: Calendar.current.startOfDay(for: Date()), startMinutes: nil, endMinutes: nil, colorHex: nil, subjectName: nil, done: false, chapterID: nil, kind: nil, priority: 4),
        ],
        subjects: [
            PlanWidgetSubject(id: "Medicine", name: "Medicine", colorHex: "#EF5350", chapters: 60, videosDone: 38, qbanksDone: 25, cards: PlanWidgetCards(total: 2400, seen: 1300, review: 900)),
            PlanWidgetSubject(id: "Surgery", name: "Surgery", colorHex: "#FF8A65", chapters: 45, videosDone: 12, qbanksDone: 6, cards: nil),
            PlanWidgetSubject(id: "Orthopaedics", name: "Orthopaedics", colorHex: "#A1887F", chapters: 20, videosDone: 15, qbanksDone: 12, cards: PlanWidgetCards(total: 600, seen: 480, review: 300)),
        ],
        pace: PlanWidgetPace(status: .onTrack, targetDate: nil, neededPerDay: 2.1, recentPerDay: 2.4)
    )
}

public enum PlanWidgetSnapshotStore {
    private static let fileName = "plan-snapshot.json"

    private static var url: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: AppGroup.identifier)?
            .appendingPathComponent(fileName)
    }

    public static func write(_ snapshot: PlanWidgetSnapshot) throws {
        guard let url else { throw CocoaError(.fileNoSuchFile) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(snapshot).write(to: url, options: .atomic)
    }

    public static func read() -> PlanWidgetSnapshot? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(PlanWidgetSnapshot.self, from: data)
    }
}

/// Deep links the Plan widgets and notifications open.
public enum PlanLink {
    public static let scheme = "amgi"
    public static let host = "plan"

    /// Opens the Plan tab and marks `kind` done for `chapterID`.
    public static func mark(chapterID: String, kind: PlanItemKind) -> URL? {
        var c = URLComponents()
        c.scheme = scheme
        c.host = host
        c.path = "/mark"
        c.queryItems = [URLQueryItem(name: "chapter", value: chapterID), URLQueryItem(name: "kind", value: kind.rawValue)]
        return c.url
    }

    public static var open: URL? { URL(string: "\(scheme)://\(host)") }

    /// Opens the Calendar tab.
    public static var calendar: URL? { URL(string: "\(scheme)://\(host)/calendar") }

    /// Parses a mark link; nil for anything else.
    public static func parseMark(_ url: URL) -> (chapterID: String, kind: PlanItemKind)? {
        guard url.scheme == scheme, url.host == host, url.path == "/mark",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let chapter = items.first(where: { $0.name == "chapter" })?.value,
              let kind = items.first(where: { $0.name == "kind" })?.value.flatMap(PlanItemKind.init(rawValue:))
        else { return nil }
        return (chapter, kind)
    }
}

/// Marks made from a widget, waiting for the app to save them.
public struct PlanPendingMark: Codable, Sendable, Equatable {
    public var chapterID: String
    public var kind: PlanItemKind
    public var date: Date

    public init(chapterID: String, kind: PlanItemKind, date: Date = Date()) {
        self.chapterID = chapterID
        self.kind = kind
        self.date = date
    }
}

public extension PlanWidgetSnapshot {
    /// Counts belong to the snapshot's day; a new day starts at zero.
    func isSameDay(as date: Date) -> Bool {
        Calendar.current.isDate(snapshotDate, inSameDayAs: date)
    }

    /// What the app will do with a pending mark, done to the snapshot now so
    /// every widget shows it at once.
    mutating func applyMark(chapterID: String, kind: PlanItemKind, now: Date = Date()) {
        if !isSameDay(as: now) {
            videosToday = 0
            qbanksToday = 0
            snapshotDate = now
        }
        if kind == .video { videosToday += 1 } else if kind == .qbank { qbanksToday += 1 }
        if kind == .video || next?.chapterID == chapterID {
            let remaining = (upcoming ?? []).filter { $0.chapterID != chapterID }
            next = remaining.first
            upcoming = remaining
        }
        // A QBank mark also marks the video, as the app does.
        let kinds: Set<PlanItemKind> = kind == .qbank ? [.qbank, .video] : [kind]
        if var list = tasks {
            for i in list.indices {
                guard list[i].chapterID == chapterID, let k = list[i].kind, kinds.contains(k) else { continue }
                list[i].done = true
            }
            tasks = list
            let today = list.forDay(now)
            tasksDone = today.filter(\.done).count
            tasksTotal = today.count
        }
    }

    /// Marks a custom or unlinked planner task done in the snapshot immediately.
    mutating func applyTaskTick(taskID: String, now: Date = Date()) {
        guard var list = tasks, let i = list.firstIndex(where: { $0.id == taskID }) else { return }
        list[i].done = true
        tasks = list
        let today = list.forDay(now)
        tasksDone = today.filter(\.done).count
        tasksTotal = today.count
    }
}

public enum PlanPendingMarks {
    private static let key = "vitals.plan.pendingMarks"

    public static func load() -> [PlanPendingMark] {
        guard let data = AppGroup.defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([PlanPendingMark].self, from: data)) ?? []
    }

    public static func append(_ mark: PlanPendingMark) {
        var marks = load()
        marks.append(mark)
        if let data = try? JSONEncoder().encode(marks) { AppGroup.defaults.set(data, forKey: key) }
    }

    public static func remove(_ settled: [PlanPendingMark]) {
        let remaining = load().filter { !settled.contains($0) }
        if remaining.isEmpty {
            clear()
        } else if let data = try? JSONEncoder().encode(remaining) {
            AppGroup.defaults.set(data, forKey: key)
        }
    }

    public static func clear() {
        AppGroup.defaults.removeObject(forKey: key)
    }
}
