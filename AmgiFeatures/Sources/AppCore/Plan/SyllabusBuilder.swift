//
//  SyllabusBuilder.swift
//  AppCore
//
//  Builds syllabus subjects from Anki tags, or from a pasted chapter list.
//

public import Foundation

public enum SyllabusBuilder {
    /// Tag prefixes recognised as `<prefix>::<Subject>::<System>::<NN_Chapter>`,
    /// or `<prefix>::<Subject>::<NN_Chapter>` for subjects without systems.
    public static let tagPrefixes = ["Marrow_ED8"]

    /// Chapters named like this are question dumps, not chapters to watch.
    static func isSkippedChapter(_ name: String) -> Bool {
        name.lowercased().contains("pyq_not_in_notes")
    }

    /// Turns `05_Heart_failure` into `05 Heart failure`.
    public static func displayName(_ raw: String) -> String {
        raw.replacingOccurrences(of: "::", with: " › ").replacingOccurrences(of: "_", with: " ")
    }

    /// Builds tag-backed subjects. `deckNames` (full `A::B::C` deck names)
    /// supply the order of systems when a deck is named `NN <System>`; without
    /// a match, systems sort alphabetically. Chapters sort by their number.
    public static func subjects(fromTags tags: [String], deckNames: [String] = []) -> [PlanSubject] {
        // subject -> system -> [chapter tag]
        var tree: [String: [String: [String]]] = [:]
        var subjectOrder: [String] = []
        let ours = tags.filter { tag in
            let parts = tag.components(separatedBy: "::")
            return parts.count >= 3 && tagPrefixes.contains(parts[0])
        }
        // Anki also lists parent tags (`Marrow_ED8::Medicine::Cardiology`);
        // only leaf tags are chapters.
        let parents = Set(ours.flatMap { tag -> [String] in
            let parts = tag.components(separatedBy: "::")
            return (1..<parts.count).map { parts.prefix($0).joined(separator: "::") }
        })
        for tag in ours where !parents.contains(tag) {
            let parts = tag.components(separatedBy: "::")
            // `<prefix>::<Subject>::<NN_Chapter>` (no systems, e.g. Orthopaedics)
            // puts every chapter in one system named after the subject.
            let subject = parts[1]
            let chapter = parts[parts.count - 1]
            let system = parts.count == 3 ? subject : parts[2..<(parts.count - 1)].joined(separator: "::")
            guard !isSkippedChapter(chapter) else { continue }
            if tree[subject] == nil { subjectOrder.append(subject) }
            tree[subject, default: [:]][system, default: []].append(tag)
        }

        let systemRank = systemOrder(from: deckNames)

        return subjectOrder.sorted().map { subject in
            let systems = (tree[subject] ?? [:]).keys.sorted { a, b in
                let ra = systemRank[normalise(displayName(a))]
                let rb = systemRank[normalise(displayName(b))]
                switch (ra, rb) {
                case let (x?, y?): return x < y
                case (_?, nil): return true
                case (nil, _?): return false
                default: return a < b
                }
            }
            return PlanSubject(
                id: "tags::\(subject)",
                name: displayName(subject),
                source: .tags,
                systems: systems.map { system in
                    let chapterTags = (tree[subject]?[system] ?? []).sorted { a, b in
                        let na = a.components(separatedBy: "::").last ?? a
                        let nb = b.components(separatedBy: "::").last ?? b
                        return na.localizedStandardCompare(nb) == .orderedAscending
                    }
                    return PlanSystem(
                        id: "tags::\(subject)::\(system)",
                        name: displayName(system),
                        chapters: chapterTags.map { tag in
                            PlanChapter(id: tag, name: displayName(tag.components(separatedBy: "::").last ?? tag), tag: tag)
                        }
                    )
                }
            )
        }
    }

    static func normalise(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Maps system name → its number, from deck path components like `03 Nephrology`.
    static func systemOrder(from deckNames: [String]) -> [String: Int] {
        var rank: [String: Int] = [:]
        for name in deckNames {
            for component in name.components(separatedBy: "::") {
                let pieces = component.split(separator: " ", maxSplits: 1)
                guard pieces.count == 2, let number = Int(pieces[0]) else { continue }
                let key = normalise(String(pieces[1]))
                if rank[key] == nil { rank[key] = number }
            }
        }
        return rank
    }

    /// Parses a pasted list. A line starting with `#` (or ending with `:`)
    /// starts a system; every other non-empty line is a chapter. Chapters
    /// before any system heading go into a system named after the subject.
    public static func subject(named name: String, fromText text: String) -> PlanSubject {
        let subjectName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let subjectID = "manual::\(UUID().uuidString)"
        var systems: [PlanSystem] = []
        var current: PlanSystem?

        func flush() {
            if let s = current, !s.chapters.isEmpty { systems.append(s) }
        }

        for raw in text.components(separatedBy: .newlines) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("#") || line.hasSuffix(":") {
                flush()
                line = line.trimmingCharacters(in: CharacterSet(charactersIn: "#:").union(.whitespaces))
                current = PlanSystem(id: "\(subjectID)::\(systems.count)", name: line, chapters: [])
                continue
            }
            // Drop list markers like "- ", "• ", "1. ".
            line = line.replacingOccurrences(of: #"^([-•*]|\d+[.)])\s+"#, with: "", options: .regularExpression)
            if current == nil {
                current = PlanSystem(id: "\(subjectID)::\(systems.count)", name: subjectName, chapters: [])
            }
            let index = current!.chapters.count
            current!.chapters.append(PlanChapter(id: "\(current!.id)::\(index)", name: line))
        }
        flush()
        return PlanSubject(id: subjectID, name: subjectName, source: .manual, systems: systems)
    }

    /// Replaces tag-derived subjects with a fresh build, keeping manual ones
    /// and the existing order of subjects already present.
    public static func merge(existing: PlanSyllabus, rebuiltFromTags: [PlanSubject]) -> PlanSyllabus {
        var result: [PlanSubject] = []
        var fresh = Dictionary(uniqueKeysWithValues: rebuiltFromTags.map { ($0.id, $0) })
        for subject in existing.subjects {
            if subject.source == .manual {
                result.append(subject)
            } else if let rebuilt = fresh.removeValue(forKey: subject.id) {
                result.append(rebuilt)
            }
        }
        result.append(contentsOf: rebuiltFromTags.filter { fresh[$0.id] != nil })
        return PlanSyllabus(subjects: result)
    }
}
