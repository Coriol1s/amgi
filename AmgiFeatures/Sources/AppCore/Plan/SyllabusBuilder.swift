//
//  SyllabusBuilder.swift
//  AppCore
//
//  Builds syllabus subjects from Anki tags, or from a pasted chapter list.
//

import Foundation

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

    public static func normalise(_ s: String) -> String {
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

    /// Parses a pasted list, such as a notes PDF's contents page. A line
    /// starting with `#`, ending with `:`, written in capitals, or starting
    /// with "Unit", "Section" or "Part" starts a system; every other line is
    /// a chapter. Page numbers, dot leaders, list markers and lines like
    /// "Contents" are dropped. Chapters before any system heading go into a
    /// system named after the subject. Each chapter gets a chapter tag
    /// (`Marrow_ED8::<Subject>::<System>::<NN_Chapter>`), so cards tagged
    /// with it later link to the chapter.
    public static func subject(named name: String, fromText text: String) -> PlanSubject {
        let subjectName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let subjectID = "manual::\(UUID().uuidString)"
        var systems: [PlanSystem] = []
        var current: PlanSystem?

        func flush() {
            if let s = current, !s.chapters.isEmpty { systems.append(s) }
        }

        let lines = text.components(separatedBy: .newlines)
            .map(cleanLine)
            .filter { !$0.isEmpty && !isJunkLine($0) }
        let lettered = lines.filter { $0.contains { $0.isLetter } }
        // When every line is in capitals, capitals mean nothing.
        let capsMeanHeading = lettered.contains { !isCapsLine($0) }

        for raw in lines {
            var line = raw
            let isHeading = line.hasPrefix("#") || line.hasSuffix(":")
                || line.range(of: #"^(unit|section|part|module|block)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
                || (capsMeanHeading && isCapsLine(line) && line.split(separator: " ").count >= 2)
            if isHeading {
                flush()
                line = line.trimmingCharacters(in: CharacterSet(charactersIn: "#:").union(.whitespaces))
                current = PlanSystem(id: "\(subjectID)::\(systems.count)", name: tidyHeading(line), chapters: [])
                continue
            }
            if current == nil {
                current = PlanSystem(id: "\(subjectID)::\(systems.count)", name: subjectName, chapters: [])
            }
            let index = current!.chapters.count
            current!.chapters.append(PlanChapter(id: "\(current!.id)::\(index)", name: line))
        }
        flush()
        return withChapterTags(PlanSubject(id: subjectID, name: subjectName, source: .manual, systems: systems))
    }

    /// Strips list markers, "Chapter 3:", dot leaders and page numbers.
    static func cleanLine(_ raw: String) -> String {
        var line = raw.replacingOccurrences(of: "\t", with: "    ").trimmingCharacters(in: .whitespaces)
        let rules: [(String, String)] = [
            // Dot leaders and the page number (or range) after them.
            (#"\s*[.·…_]{2,}\s*\d+(\s*[-–]\s*\d+)?\s*$"#, ""),
            // "Page 23", "pg. 23", "p. 23" at the end.
            (#"\s*\b(page|pg\.?|p\.)\s*\d+\s*$"#, ""),
            // A number far to the right: a page column.
            (#"\s{2,}\d{1,4}(\s*[-–]\s*\d{1,4})?\s*$"#, ""),
            // "Chapter 3:", "Ch. 3 -" at the start.
            (#"^(chapter|ch\.?)\s*\d+\s*[:.\-–]\s*"#, ""),
            // List markers: "- ", "• ", "1. ", "1) ".
            (#"^([-•*▪◦●]|\d+[.)])\s+"#, ""),
        ]
        for (pattern, replacement) in rules {
            line = line.replacingOccurrences(of: pattern, with: replacement, options: [.regularExpression, .caseInsensitive])
        }
        return line.trimmingCharacters(in: .whitespaces)
    }

    static func isJunkLine(_ line: String) -> Bool {
        let key = normalise(line)
        if key.isEmpty { return true }
        let junk: Set<String> = [
            "contents", "tableofcontents", "index", "page", "pages", "pageno", "pagenumber", "pgno",
            "sno", "srno", "slno", "chapter", "chapters", "chaptername", "topic", "topics", "topicname", "content",
        ]
        if junk.contains(key) { return true }
        // Only digits or a roman numeral: a stray page or volume number.
        if key.allSatisfy(\.isNumber) { return true }
        if key.range(of: #"^[ivxlc]+$"#, options: .regularExpression) != nil, key.count <= 4 { return true }
        return false
    }

    static func isCapsLine(_ line: String) -> Bool {
        let letters = line.filter(\.isLetter)
        return letters.count >= 3 && letters.allSatisfy(\.isUppercase)
    }

    /// "UPPER LIMB TRAUMA" → "Upper Limb Trauma".
    static func tidyHeading(_ line: String) -> String {
        isCapsLine(line) ? line.capitalized : line
    }

    // MARK: Chapter tags for pasted subjects

    /// Tag-safe: spaces, hyphens and slashes become `_`, other symbols go.
    public static func tagComponent(_ s: String) -> String {
        let spaced = s.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: #"[\s\-/–]+"#, with: "_", options: .regularExpression)
        let kept = spaced.filter { $0.isLetter || $0.isNumber || $0 == "_" }
        return kept.replacingOccurrences(of: #"_+"#, with: "_", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "_"))
    }

    /// `Marrow_ED8::Anatomy::Upper_limb::03_Brachial_plexus`; a subject with a
    /// single system named after itself gets `Marrow_ED8::Anatomy::03_…`.
    public static func chapterTag(subject: String, system: String?, chapter: String, number: Int) -> String {
        var name = tagComponent(chapter)
        if name.first?.isNumber != true {
            name = String(format: "%02d_", number) + name
        }
        var parts = [tagPrefixes[0], tagComponent(subject)]
        if let system, normalise(system) != normalise(subject) { parts.append(tagComponent(system)) }
        parts.append(name)
        return parts.joined(separator: "::")
    }

    /// Gives every chapter of a pasted subject a chapter tag, keeping any it
    /// already has.
    public static func withChapterTags(_ subject: PlanSubject) -> PlanSubject {
        var subject = subject
        for s in subject.systems.indices {
            let system = subject.systems[s]
            for c in system.chapters.indices where subject.systems[s].chapters[c].tag == nil {
                subject.systems[s].chapters[c].tag = chapterTag(
                    subject: subject.name,
                    system: system.name,
                    chapter: system.chapters[c].name,
                    number: c + 1
                )
            }
        }
        return subject
    }

    /// Strips a leading chapter/module index such as `"08 "`, `"09_"`, `"12. "`, `"12 - "`.
    public static func stripLeadingNumber(_ s: String) -> String {
        s.replacingOccurrences(
            of: #"^\s*\d+\s*[-_.:)]*\s+"#,
            with: "",
            options: .regularExpression
        ).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Canonical key for matching chapter titles regardless of leading chapter numbers.
    public static func normalizedTitleKey(_ s: String) -> String {
        normalise(stripLeadingNumber(displayName(s)))
    }

    /// Counts how many duplicate-title chapter groups exist within `subject`.
    public static func duplicateGroupCount(in subject: PlanSubject) -> Int {
        var count = 0
        for system in subject.systems {
            var freq: [String: Int] = [:]
            for ch in system.chapters {
                let key = normalizedTitleKey(ch.name)
                if !key.isEmpty { freq[key, default: 0] += 1 }
            }
            count += freq.values.filter { $0 > 1 }.count
        }
        return count
    }

    /// Merges chapters in each system that share the same title (ignoring shifted chapter numbers,
    /// e.g. `08 Breast 1` [55m] + `09 Breast 1` [tag]), combining their linked Anki tags, video
    /// durations, and completion dates while pinning `customEdited = true`.
    public static func deduplicateChapters(
        in subject: PlanSubject,
        progress: inout PlanProgress,
        videoDurations: inout [String: Int]
    ) -> (subject: PlanSubject, mergedCount: Int) {
        var result = subject
        var mergedCount = 0

        for sIdx in result.systems.indices {
            let chapters = result.systems[sIdx].chapters
            var groups: [(key: String, items: [PlanChapter])] = []
            var keyToIndex: [String: Int] = [:]

            for ch in chapters {
                let rawKey = normalizedTitleKey(ch.name)
                let key = rawKey.isEmpty ? ch.id : rawKey
                if let gIdx = keyToIndex[key] {
                    groups[gIdx].items.append(ch)
                } else {
                    keyToIndex[key] = groups.count
                    groups.append((key, [ch]))
                }
            }

            var cleaned: [PlanChapter] = []
            for group in groups {
                guard group.items.count > 1 else {
                    if let single = group.items.first { cleaned.append(single) }
                    continue
                }
                mergedCount += group.items.count - 1
                // Prefer a chapter that already carries a synced video duration, otherwise earliest.
                let sorted = group.items.sorted { a, b in
                    let hasDurA = (videoDurations[a.id] ?? 0) > 0
                    let hasDurB = (videoDurations[b.id] ?? 0) > 0
                    if hasDurA != hasDurB { return hasDurA }
                    return false
                }
                var keeper = sorted[0]
                var combinedTags = keeper.allTags
                var keeperProg = progress[keeper.id]

                for dup in sorted.dropFirst() {
                    for tag in dup.allTags where !combinedTags.contains(tag) {
                        combinedTags.append(tag)
                    }
                    if (videoDurations[keeper.id] ?? 0) <= 0, let dur = videoDurations[dup.id], dur > 0 {
                        videoDurations[keeper.id] = dur
                    }
                    let dp = progress[dup.id]
                    if keeperProg.video == nil, let v = dp.video { keeperProg.video = v }
                    if keeperProg.qbank == nil, let q = dp.qbank { keeperProg.qbank = q }
                    if keeperProg.qbankResult == nil, let r = dp.qbankResult { keeperProg.qbankResult = r }
                    if keeperProg.notes == nil, let n = dp.notes { keeperProg.notes = n }
                    if keeperProg.flashcards == nil, let f = dp.flashcards { keeperProg.flashcards = f }
                    keeperProg.revisionCount = max(keeperProg.revisionCount, dp.revisionCount)
                    if let lr = dp.lastRevisedAt {
                        if let cur = keeperProg.lastRevisedAt {
                            if lr > cur { keeperProg.lastRevisedAt = lr }
                        } else {
                            keeperProg.lastRevisedAt = lr
                        }
                    }
                    keeperProg.updatedAt = max(keeperProg.updatedAt, dp.updatedAt)
                    progress[dup.id] = ChapterProgress(updatedAt: .distantPast)
                }
                keeper.setLinkedTags(combinedTags)
                progress[keeper.id] = keeperProg
                cleaned.append(keeper)
            }
            result.systems[sIdx].chapters = cleaned
        }

        if mergedCount > 0 {
            result.customEdited = true
        }
        return (result, mergedCount)
    }

    /// Replaces tag-derived subjects with a fresh build, keeping manual or custom-edited
    /// subjects untouched, preserving QBank modules, and merging Anki tags into existing
    /// title matches rather than creating duplicate chapters with shifted numbers.
    public static func merge(existing: PlanSyllabus, rebuiltFromTags: [PlanSubject]) -> PlanSyllabus {
        var pinnedByNormName: [String: Int] = [:]
        var result: [PlanSubject] = []
        var fresh = Dictionary(rebuiltFromTags.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

        for subject in existing.subjects {
            if subject.source == .manual || subject.customEdited {
                pinnedByNormName[normalise(subject.name)] = result.count
                result.append(subject.source == .manual && !subject.customEdited ? withChapterTags(subject) : subject)
            } else if var rebuilt = fresh.removeValue(forKey: subject.id) {
                rebuilt.qbankModules = subject.qbankModules
                result.append(rebuilt)
            }
        }
        result.append(contentsOf: rebuiltFromTags.filter { fresh[$0.id] != nil })

        // Fold tag subjects into any existing pinned subject of the same name.
        var merged: [PlanSubject] = []
        for subject in result {
            guard subject.source == .tags && !subject.customEdited,
                  let targetIdx = pinnedByNormName[normalise(subject.name)] else {
                merged.append(subject)
                continue
            }
            var host = result[targetIdx]
            let knownTags = Set(host.chapters.flatMap(\.allTags))

            for system in subject.systems {
                let sysIdx = host.systems.firstIndex { normalise($0.name) == normalise(system.name) }
                var toAppend: [PlanChapter] = []

                for tagChapter in system.chapters {
                    let candidateTags = tagChapter.allTags
                    if !candidateTags.isEmpty && candidateTags.allSatisfy({ knownTags.contains($0) }) {
                        continue
                    }
                    let titleKey = normalizedTitleKey(tagChapter.name)
                    if let sIdx = sysIdx,
                       !titleKey.isEmpty,
                       let cIdx = host.systems[sIdx].chapters.firstIndex(where: { normalizedTitleKey($0.name) == titleKey }) {
                        var existingTags = host.systems[sIdx].chapters[cIdx].allTags
                        for t in candidateTags where !existingTags.contains(t) { existingTags.append(t) }
                        host.systems[sIdx].chapters[cIdx].setLinkedTags(existingTags)
                    } else if !host.customEdited {
                        toAppend.append(tagChapter)
                    }
                }

                if !toAppend.isEmpty {
                    if let sIdx = sysIdx {
                        host.systems[sIdx].chapters.append(contentsOf: toAppend)
                    } else if !host.customEdited {
                        host.systems.append(PlanSystem(id: system.id, name: system.name, chapters: toAppend))
                    }
                }
            }
            result[targetIdx] = host
            if let m = merged.firstIndex(where: { $0.id == host.id }) { merged[m] = host }
        }
        merged = merged.map { subject in
            (subject.source == .manual || subject.customEdited)
                ? (result.first { $0.id == subject.id } ?? subject)
                : subject
        }
        return PlanSyllabus(subjects: merged)
    }
}
