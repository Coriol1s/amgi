//
//  Weakness.swift
//  AppCore
//
//  How weak a chapter is, from flashcard performance (and QBank score when
//  one was logged). Counts come from card searches in PlanFeature.
//

public import Foundation

public enum WeaknessLevel: Int, Codable, Sendable, Comparable {
    case notEnoughData = -1
    case strong = 0
    case watch = 1
    case weak = 2

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    public var title: String {
        switch self {
        case .notEnoughData: "Not enough reviews yet"
        case .strong: "Strong"
        case .watch: "Watch"
        case .weak: "Weak"
        }
    }
}

public enum WeaknessSource: String, Sendable {
    case flashcards, qbank, both, none

    public var label: String {
        switch self {
        case .flashcards: "From flashcards"
        case .qbank: "From QBank score"
        case .both: "From flashcards and QBank"
        case .none: "Not enough data"
        }
    }
}

public struct ChapterWeakness: Codable, Sendable, Equatable {
    /// Cards studied at least once.
    public var seen: Int
    /// Cards reviewed in the last 30 days, and how many of them were failed.
    public var reviewed30: Int
    public var failed30: Int
    /// Cards FSRS thinks you have probably forgotten by now.
    public var forgotten: Int
    /// Cards failed three or more times.
    public var trouble: Int
    public var qbank: QBankResult?
    public var computedAt: Date

    public init(seen: Int, reviewed30: Int, failed30: Int, forgotten: Int, trouble: Int, qbank: QBankResult?, computedAt: Date = Date()) {
        self.seen = seen
        self.reviewed30 = reviewed30
        self.failed30 = failed30
        self.forgotten = forgotten
        self.trouble = trouble
        self.qbank = qbank
        self.computedAt = computedAt
    }

    public var failRate: Double? { reviewed30 >= 5 ? Double(failed30) / Double(reviewed30) : nil }

    /// How weak the chapter looks from flashcards alone, 0 when unseen.
    public var cardScore: Double {
        guard seen > 0 else { return 0 }
        let fail = failRate ?? 0
        let forgottenRate = Double(forgotten) / Double(seen)
        let troubleRate = min(1, Double(trouble) / Double(seen) * 4)
        return 0.5 * fail + 0.3 * forgottenRate + 0.2 * troubleRate
    }

    /// How weak the chapter looks from its QBank score: 50% scores as weak,
    /// 65% as one to watch, 80% and up as strong.
    public var qbankScore: Double? {
        guard let q = qbank, q.total > 0 else { return nil }
        return max(0, 0.8 - q.fraction)
    }

    public var hasCardData: Bool { seen >= 8 || reviewed30 >= 5 }

    /// What the verdict rests on.
    public var source: WeaknessSource {
        switch (hasCardData, qbankScore != nil) {
        case (true, true): .both
        case (true, false): .flashcards
        case (false, true): .qbank
        case (false, false): .none
        }
    }

    public var score: Double {
        switch source {
        case .both: 0.6 * cardScore + 0.4 * (qbankScore ?? 0)
        case .flashcards: cardScore
        case .qbank: qbankScore ?? 0
        case .none: 0
        }
    }

    public var level: WeaknessLevel {
        if source == .none { return .notEnoughData }
        if score >= 0.3 { return .weak }
        if score >= 0.15 { return .watch }
        return .strong
    }

    /// Sums chapters into a system or subject total.
    public static func combine(_ items: [ChapterWeakness]) -> ChapterWeakness? {
        guard !items.isEmpty else { return nil }
        var total = ChapterWeakness(seen: 0, reviewed30: 0, failed30: 0, forgotten: 0, trouble: 0, qbank: nil)
        var correct = 0, questions = 0
        for i in items {
            total.seen += i.seen
            total.reviewed30 += i.reviewed30
            total.failed30 += i.failed30
            total.forgotten += i.forgotten
            total.trouble += i.trouble
            if let q = i.qbank { correct += q.correct; questions += q.total }
        }
        if questions > 0 { total.qbank = QBankResult(correct: correct, total: questions) }
        return total
    }
}

public enum WeaknessQueries {
    /// Anki search for one tag (and its children).
    public static func tag(_ tag: String) -> String { "\"tag:\(tag)\"" }

    public static func seen(_ t: String) -> String { "\(tag(t)) -is:new" }
    public static func reviewed30(_ t: String) -> String { "\(tag(t)) rated:30" }
    public static func failed30(_ t: String) -> String { "\(tag(t)) rated:30:1" }
    public static func forgotten(_ t: String) -> String { "\(tag(t)) -is:new -is:suspended prop:r<0.8" }
    public static func trouble(_ t: String) -> String { "\(tag(t)) prop:lapses>=3" }

    /// The cards worth studying in a weak chapter or system.
    public static func weakCards(_ t: String) -> String {
        "\(tag(t)) -is:new -is:suspended (rated:30:1 OR prop:r<0.8 OR prop:lapses>=3)"
    }

    /// Parent tag of a chapter tag (its system).
    public static func parent(_ tag: String) -> String? {
        let parts = tag.components(separatedBy: "::")
        guard parts.count > 1 else { return nil }
        return parts.dropLast().joined(separator: "::")
    }
}

/// Last results, kept so the Plan tab can show weak chapters at once.
public enum WeaknessCache {
    private static let key = "vitals.plan.weakness"

    public static func load() -> [String: ChapterWeakness] {
        guard let data = AppGroup.defaults.data(forKey: key) else { return [:] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([String: ChapterWeakness].self, from: data)) ?? [:]
    }

    public static func save(_ value: [String: ChapterWeakness]) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(value) { AppGroup.defaults.set(data, forKey: key) }
    }
}
