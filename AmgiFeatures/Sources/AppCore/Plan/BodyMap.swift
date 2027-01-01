//
//  BodyMap.swift
//  AppCore
//
//  Which organ each Medicine system lights up, and how far along it is.
//

/// The systems on the body map, from the back of the body to the front.
public enum BodySystem: String, Sendable, CaseIterable, Identifiable {
    case rheumatology, hematology, neurology, pulmonology, infectious
    case gastroenterology, hepatology, nephrology, endocrinology, cardiology
    /// A trace across the chest.
    case ecg
    /// The body's own outline.
    case acidBase

    public var id: String { rawValue }

    public var colorHex: String {
        switch self {
        case .rheumatology: "#E9DFC6"
        case .hematology: "#F2777A"
        case .neurology: "#C9A7F0"
        case .pulmonology: "#F29CB0"
        case .infectious: "#8FD08A"
        case .gastroenterology: "#F0A45C"
        case .hepatology: "#D9694F"
        case .nephrology: "#E88A78"
        case .endocrinology: "#FFD15C"
        case .cardiology: "#FF453A"
        case .ecg: "#FFFFFF"
        case .acidBase: "#7FD3F7"
        }
    }

    /// The organ for a syllabus system's name, whichever way it is spelled.
    public static func match(_ name: String) -> BodySystem? {
        let key = String(name.lowercased().filter(\.isLetter))
        let words: [(BodySystem, [String])] = [
            (.ecg, ["ecg", "ekg", "electrocardio"]),
            (.acidBase, ["acidbase"]),
            (.gastroenterology, ["gastro"]),
            (.hepatology, ["hepat", "liver"]),
            (.hematology, ["hemat", "haemat"]),
            (.pulmonology, ["pulmo", "respir"]),
            (.cardiology, ["cardio"]),
            (.rheumatology, ["rheum"]),
            (.neurology, ["neuro"]),
            (.nephrology, ["nephro", "renal", "kidney"]),
            (.endocrinology, ["endocrin"]),
            (.infectious, ["infect"]),
        ]
        // "Adrenal" contains "renal", so the endocrine name has to win there.
        if key.contains("adrenal") { return .endocrinology }
        return words.first { $0.1.contains { key.contains($0) } }?.0
    }
}

/// Medicine's progress, organ by organ.
public struct BodyMap: Sendable, Equatable {
    public struct Entry: Sendable, Equatable {
        /// The syllabus system to open.
        public var systemID: String
        public var name: String
        public var done: Int
        public var total: Int
        /// How much colour it has: finished videos and QBanks, 0…1.
        public var fraction: Double

        public var isDone: Bool { total > 0 && done == total }
    }

    public var subjectID: String
    public var subjectName: String
    public var entries: [BodySystem: Entry]

    /// Nil for a subject that isn't Medicine, or has too few of its systems to draw.
    public init?(subject: PlanSubject, progress: PlanProgress) {
        let name = subject.name.lowercased()
        guard name.contains("medicine"), !["preventive", "community", "social", "forensic", "nuclear"].contains(where: name.contains) else { return nil }
        var entries: [BodySystem: Entry] = [:]
        for system in subject.systems where !system.chapters.isEmpty {
            guard let organ = BodySystem.match(system.name) else { continue }
            let tally = RewardMath.systemTally(system, in: subject, progress: progress)
            let counts = PlanMath.tally(system.chapters, progress: progress)
            let fraction = subject.usesIndependentQBank ? Double(counts.videos) / Double(counts.chapters) : counts.fraction
            if var entry = entries[organ] {
                // Two syllabus systems on one organ share it.
                let total = entry.total + tally.total
                entry.fraction = (entry.fraction * Double(entry.total) + fraction * Double(tally.total)) / Double(total)
                entry.done += tally.done
                entry.total = total
                entries[organ] = entry
            } else {
                entries[organ] = Entry(systemID: system.id, name: system.name, done: tally.done, total: tally.total, fraction: fraction)
            }
        }
        guard entries.count >= 3 else { return nil }
        subjectID = subject.id
        subjectName = subject.name
        self.entries = entries
    }

    /// The first subject the map can be drawn for.
    public init?(state: PlanState) {
        for subject in state.syllabus.subjects {
            if let map = BodyMap(subject: subject, progress: state.progress) {
                self = map
                return
            }
        }
        return nil
    }

    public var systemsDone: Int { entries.values.filter(\.isDone).count }
    public var isComplete: Bool { systemsDone == entries.count }

    public func organ(ofSystem id: String) -> BodySystem? { entries.first { $0.value.systemID == id }?.key }

    /// Nearest to finished first, then not started, then finished.
    public var byNearestToDone: [BodySystem] {
        BodySystem.allCases.filter { entries[$0] != nil }.sorted { a, b in
            func rank(_ organ: BodySystem) -> Double {
                guard let entry = entries[organ] else { return 2 }
                return entry.isDone ? 2 : 1 - entry.fraction
            }
            return rank(a) < rank(b)
        }
    }
}
