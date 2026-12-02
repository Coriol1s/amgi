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
        tasksTotal: Int? = nil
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
        cardsDue: 143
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

    public static func clear() {
        AppGroup.defaults.removeObject(forKey: key)
    }
}
