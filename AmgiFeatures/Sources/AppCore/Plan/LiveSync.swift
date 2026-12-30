//
//  LiveSync.swift
//  AppCore
//
//  What live sync sends and how it settles differences. The planner is
//  split into items (one per task, chapter, QBank module and logged
//  session, plus the timer), each stamped with when it was last edited, and
//  the newest edit of an item wins. Engine-free and network-free, so the
//  rules can be tested on their own.
//

public import Foundation

/// One planner item as the relay stores it.
public struct LiveItem: Codable, Sendable, Equatable {
    public var id: String
    /// When it was last edited, in Unix seconds: the saved plan keeps dates
    /// to the second, so finer times would not survive a reload.
    public var u: Int
    /// The item as JSON. Nil once deleted.
    public var v: String?

    public init(id: String, u: Int, v: String?) {
        self.id = id
        self.u = u
        self.v = v
    }

    private enum CodingKeys: String, CodingKey { case id, u, v }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        u = try c.decode(Int.self, forKey: .u)
        v = try c.decodeIfPresent(String.self, forKey: .v)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(u, forKey: .u)
        // An explicit null: the relay reads a missing value as a mistake.
        if let v { try c.encode(v, forKey: .v) } else { try c.encodeNil(forKey: .v) }
    }
}

/// What an item's id says it is.
public enum LiveKind: Sendable, Equatable {
    case task(String)
    case chapter(round: Int, String)
    case qbank(round: Int, String)
    case session(day: String)
    case timer
    /// What the desk display shows. Never read back into the plan.
    case feed

    public init?(id: String) {
        if id == Self.timerID { self = .timer; return }
        if id == Self.feedID { self = .feed; return }
        let parts = id.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        if parts[0] == "task" { self = .task(parts[1]); return }
        let rest = parts[1].split(separator: "/", maxSplits: 1).map(String.init)
        guard rest.count == 2 else { return nil }
        switch parts[0] {
        case "chapter": guard let round = Int(rest[0]) else { return nil }; self = .chapter(round: round, rest[1])
        case "qbank": guard let round = Int(rest[0]) else { return nil }; self = .qbank(round: round, rest[1])
        case "session": self = .session(day: rest[0])
        default: return nil
        }
    }

    public static let timerID = "timer"
    public static let feedID = "feed"
    public static func taskID(_ id: String) -> String { "task/\(id)" }
    public static func chapterID(_ id: String, round: Int) -> String { "chapter/\(round)/\(id)" }
    public static func qbankID(_ id: String, round: Int) -> String { "qbank/\(round)/\(id)" }
    public static func sessionID(_ session: FocusSession) -> String {
        "session/\(FocusDay.key(session.startedAt))/\(session.id)"
    }
}

public enum LiveCoding {
    public static func encode(_ value: some Encodable) -> String? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) }
    }

    public static func decode<T: Decodable>(_ type: T.Type, _ json: String?) -> T? {
        guard let json else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(type, from: Data(json.utf8))
    }

    public static func seconds(_ date: Date) -> Int {
        Int(date.timeIntervalSince1970.rounded(.down))
    }
}

public extension LiveItem {
    init?(_ task: PlanTask) {
        self.init(id: LiveKind.taskID(task.id), edited: task.updatedAt, value: task)
    }

    init?(_ session: FocusSession) {
        self.init(id: LiveKind.sessionID(session), edited: session.updatedAt ?? session.endedAt, value: session)
    }

    init?(_ timer: ActiveFocusRecord) {
        self.init(id: LiveKind.timerID, edited: timer.updatedAt, value: timer)
    }

    internal init?(id: String, edited: Date, value: some Encodable) {
        guard let v = LiveCoding.encode(value) else { return nil }
        self.init(id: id, u: LiveCoding.seconds(edited), v: v)
    }

    /// The same item read and written again by this version of the app, so
    /// text that differs only in layout doesn't look like an edit. Pass
    /// `edited` to stamp it with a new time. Nil when it can't be read.
    func rewritten(edited: Int? = nil) -> LiveItem? {
        guard let v else { return LiveItem(id: id, u: edited ?? u, v: nil) }
        let date = edited.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        func remake<T: Codable>(_ type: T.Type, _ stamp: (inout T, Date) -> Void) -> LiveItem? {
            guard var value = LiveCoding.decode(type, v) else { return nil }
            if let date { stamp(&value, date) }
            return LiveCoding.encode(value).map { LiveItem(id: id, u: edited ?? u, v: $0) }
        }
        switch LiveKind(id: id) {
        case .task: return remake(PlanTask.self) { $0.updatedAt = $1 }
        case .chapter: return remake(ChapterProgress.self) { $0.updatedAt = $1 }
        case .qbank: return remake(QBankModuleProgress.self) { $0.updatedAt = $1 }
        case .session: return remake(FocusSession.self) { $0.updatedAt = $1 }
        case .timer: return remake(ActiveFocusRecord.self) { $0.updatedAt = $1 }
        case .feed: return LiveItem(id: id, u: edited ?? u, v: v)
        case nil: return nil
        }
    }
}

/// The parts of the plan that sync live, as saved on this device.
public struct LivePlan: Sendable {
    public var tasks: [PlanTask]
    public var round: Int
    public var progress: PlanProgress
    public var timer: ActiveFocusRecord?
    /// Logged sessions, deleted ones included, of the days in `sessionDays`.
    public var sessions: [FocusSession]
    public var sessionDays: Set<String>

    public init(
        tasks: [PlanTask],
        round: Int,
        progress: PlanProgress,
        timer: ActiveFocusRecord?,
        sessions: [FocusSession],
        sessionDays: Set<String>
    ) {
        self.tasks = tasks
        self.round = round
        self.progress = progress
        self.timer = timer
        self.sessions = sessions
        self.sessionDays = sessionDays
    }

    public func items() -> [String: LiveItem] {
        var all = tasks.compactMap { LiveItem($0) } + sessions.compactMap { LiveItem($0) }
        all += progress.chapters.compactMap { LiveItem(id: LiveKind.chapterID($0.key, round: round), edited: $0.value.updatedAt, value: $0.value) }
        all += progress.qbankModules.compactMap { LiveItem(id: LiveKind.qbankID($0.key, round: round), edited: $0.value.updatedAt, value: $0.value) }
        if let timer, let item = LiveItem(timer) { all.append(item) }
        return Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, b in a.u >= b.u ? a : b })
    }

    /// Whether an item missing from `items()` is really missing, rather than
    /// belonging to a day or round that wasn't read.
    func covers(_ kind: LiveKind) -> Bool {
        switch kind {
        case .task, .timer: true
        case .chapter(let round, _), .qbank(let round, _): round == self.round
        case .session(let day): sessionDays.contains(day)
        case .feed: false
        }
    }
}

/// This device's copy of what the relay holds, plus what it still has to
/// send. Kept outside the collection, because an AnkiWeb sync swaps the whole
/// saved plan for whichever device's is newer and can bring back an older one.
public struct LiveMirror: Codable, Sendable, Equatable {
    /// How far through the relay's changes this device has read.
    public var cursor = 0
    public var items: [String: LiveItem] = [:]
    /// Changed here and not yet accepted by the relay.
    public var dirty: Set<String> = []

    public init() {}

    /// Takes in what changed on this device. Returns the items whose saved
    /// copy is out of date and should be replaced.
    ///
    /// Deletions are passed in explicitly: an item that merely isn't there
    /// was dropped by an older plan arriving through AnkiWeb, and comes back.
    public mutating func takeLocal(_ plan: LivePlan, deletions: [String: Int], now: Date = Date()) -> [LiveItem] {
        let local = plan.items()
        var apply: [LiveItem] = []

        for (id, deletedAt) in deletions {
            if let item = local[id], item.u > deletedAt { continue }  // Added back since.
            let known = items[id]
            if let known, known.v == nil { continue }
            // Newer than every copy, so no device takes its own for an edit.
            let last = max(known?.u ?? .min, local[id]?.u ?? .min)
            items[id] = LiveItem(id: id, u: last == .min ? deletedAt : max(deletedAt, last + 1), v: nil)
            dirty.insert(id)
        }

        for (id, item) in local {
            guard let known = items[id], known.u <= item.u else {
                if let known = items[id] { apply.append(known) } else { set(item) }
                continue
            }
            if known == item { continue }
            if item.u > known.u {
                set(item)
            } else if let stamped = item.rewritten(edited: max(LiveCoding.seconds(now), known.u + 1)) {
                // Changed without a new edit time: give it one.
                set(stamped)
                apply.append(stamped)
            }
        }

        for (id, known) in items where known.v != nil && local[id] == nil {
            if let kind = LiveKind(id: id), plan.covers(kind) { apply.append(known) }
        }
        return apply
    }

    /// Queues `item` for sending.
    public mutating func set(_ item: LiveItem) {
        items[item.id] = item
        dirty.insert(item.id)
    }

    /// The next items to send, at most `limit`.
    public func outgoing(limit: Int = 400) -> [LiveItem] {
        dirty.sorted().prefix(limit).compactMap { items[$0] }
    }

    /// Takes in the relay's answer to `sent`. Returns the items to save here.
    public mutating func takeRemote(_ news: [LiveItem], seq: Int, sent: [LiveItem]) -> [LiveItem] {
        for item in sent where items[item.id] == item { dirty.remove(item.id) }
        var apply: [LiveItem] = []
        for raw in news {
            // Kept as it is when a newer version of the app sent something
            // this one can't read.
            let item = raw.rewritten() ?? raw
            if let known = items[item.id] {
                if known == item || known.u > item.u { continue }
                if known.u == item.u, dirty.contains(item.id) { continue }
            }
            items[item.id] = item
            dirty.remove(item.id)
            apply.append(item)
        }
        cursor = seq
        return apply
    }

    /// Forgets deletions and logged sessions from long ago.
    public mutating func prune(now: Date = Date(), days: Int = 120) {
        let cutoff = LiveCoding.seconds(now) - days * 86_400
        items = items.filter { id, item in
            if item.u >= cutoff || dirty.contains(id) { return true }
            if case .session = LiveKind(id: id) { return false }
            return item.v != nil
        }
    }
}

/// What the desk display needs beyond the timer, which it reads on its own.
public struct LiveFeed: Codable, Sendable, Equatable {
    public var plan: PlanWidgetSnapshot
    public var breakTitle: String?
    public var breakEndsAt: Date?
    /// Minutes ahead of UTC here, since the display may not know its zone.
    public var utcOffsetMinutes: Int

    public init(plan: PlanWidgetSnapshot, tasks: PlanTaskList, now: Date = Date(), calendar: Calendar = .current) {
        self.plan = plan
        utcOffsetMinutes = calendar.timeZone.secondsFromGMT(for: now) / 60
        let running = tasks.tasks
            .filter { $0.isBreakStarted && $0.completedAt == nil }
            .compactMap { task in task.breakEndDate(calendar: calendar).map { (title: task.title, end: $0) } }
            .filter { $0.end > now }
            .min { $0.end < $1.end }
        breakTitle = running?.title
        breakEndsAt = running?.end
    }

    /// The same apart from when it was made.
    public func matches(_ other: LiveFeed?) -> Bool {
        guard var other else { return false }
        other.plan.snapshotDate = plan.snapshotDate
        return LiveCoding.encode(self) == LiveCoding.encode(other)
    }
}

/// Planner items deleted on this device, until live sync passes them on.
public enum LiveDeletions {
    private static let limit = 1000

    private static func key(_ profile: String) -> String { "vitals.live.deletions.\(profile)" }

    public static func load(profile: String) -> [String: Int] {
        AppGroup.defaults.dictionary(forKey: key(profile)) as? [String: Int] ?? [:]
    }

    /// Notes what a change removed, and forgets what it added back.
    public static func record(removed: some Sequence<String>, added: some Sequence<String>, profile: String, now: Date = Date()) {
        var all = load(profile: profile)
        let before = all
        for id in added { all[id] = nil }
        for id in removed { all[id] = LiveCoding.seconds(now) }
        guard all != before else { return }
        if all.count > limit {
            all = Dictionary(uniqueKeysWithValues: all.sorted { $0.value > $1.value }.prefix(limit).map { ($0.key, $0.value) })
        }
        AppGroup.defaults.set(all, forKey: key(profile))
    }

    /// Drops the ones passed on, unless deleted again since.
    public static func remove(_ handled: [String: Int], profile: String) {
        let left = load(profile: profile).filter { handled[$0.key] != $0.value }
        AppGroup.defaults.set(left, forKey: key(profile))
    }
}
