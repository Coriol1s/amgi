//
//  QBankIndexExtractor.swift
//  AppCore
//
//  Extracts Marrow QBank module titles, module numbers, and question counts
//  from OCR bounding boxes (screenshots or sampled screen-recording frames)
//  or pasted lists, and suggests links to syllabus lecture chapters.
//

public import Foundation

public struct ExtractedQBankEntry: Sendable, Equatable, Identifiable {
    public var id: String
    public var number: Int?
    public var title: String
    public var questionCount: Int
    public var solvedCount: Int?
    public var systemName: String?
    public var isCompleted: Bool

    public init(
        id: String = UUID().uuidString,
        number: Int? = nil,
        title: String,
        questionCount: Int,
        solvedCount: Int? = nil,
        systemName: String? = nil,
        isCompleted: Bool = false
    ) {
        self.id = id
        self.number = number
        self.title = title
        self.questionCount = max(0, questionCount)
        self.solvedCount = solvedCount
        self.systemName = systemName
        self.isCompleted = isCompleted
    }
}

public enum QBankIndexExtractor {
    private struct Row {
        var text: String
        var minX: Double
        var minY: Double
        var maxX: Double
        var maxY: Double
        var midY: Double { (minY + maxY) * 0.5 }
    }

    private struct GutterNumber {
        var value: Int
        var midX: Double
        var midY: Double
    }

    // MARK: - Question count parsing

    /// Extracts question count from Marrow metadata rows such as:
    /// `"★ 4.5 | 13 MCQs"`, `"4.5 16 MCQs"`, `"21 MCQs"`, `"12/34 MCQs"`, `"30 Qs"`.
    public static func parseMCQCounts(_ text: String) -> (solved: Int?, total: Int)? {
        if let ratio = firstCaptures(
            in: text,
            pattern: #"(?i)\b(\d{1,3})\s*/\s*(\d{1,3})\s*(?:mcqs?|questions?|qs?)\b"#
        ), let solved = Int(ratio[0]), let total = Int(ratio[1]), (1...500).contains(total) {
            return (min(solved, total), total)
        }
        if let m = firstCaptures(
            in: text,
            pattern: #"(?i)(?<![\d.])(\d{1,3})\s*(?:mcqs?|questions?|qs?)\b"#
        ), let total = Int(m[0]), (1...500).contains(total) {
            return (nil, total)
        }
        return nil
    }

    // MARK: - OCR Extraction (Screen Recording / Screenshots)

    /// Extracts Marrow QBank module entries from OCR lines of a single frame or screenshot.
    /// Set `cropScrollingEdges = true` for screen-recording frames so half-clipped bottom rows
    /// are skipped cleanly and captured intact on the following scroll frame.
    public static func extractEntries(
        from lines: [LectureOCRLine],
        cropScrollingEdges: Bool = false
    ) -> [ExtractedQBankEntry] {
        let minYBound = cropScrollingEdges ? 0.04 : 0.032
        let maxYBound = cropScrollingEdges ? 0.935 : 0.995

        let cleaned = lines
            .map { l in
                LectureOCRLine(
                    text: l.text.trimmingCharacters(in: .whitespacesAndNewlines),
                    minX: l.minX,
                    minY: l.minY,
                    maxX: l.maxX,
                    maxY: l.maxY
                )
            }
            .filter { !$0.text.isEmpty && $0.minY >= minYBound && $0.maxY <= maxYBound }
            .sorted { a, b in
                if abs(a.midY - b.midY) > 0.012 { return a.midY < b.midY }
                return a.minX < b.minX
            }

        guard !cleaned.isEmpty else { return [] }

        // Split out left-gutter step/module number badges (e.g. "3", "4", ... on Marrow timeline)
        // when another OCR box sits horizontally to the right around the same band, so the
        // step number never glues onto the start of card titles or section headers.
        var gutterNumbers: [GutterNumber] = []
        var mainLines: [LectureOCRLine] = []

        for line in cleaned {
            if let num = Int(line.text), (1...500).contains(num), line.minX < 0.25 {
                let hasCardTextToRight = cleaned.contains { other in
                    other.minX >= line.maxX + 0.03 && abs(other.midY - line.midY) < 0.06
                }
                if hasCardTextToRight {
                    gutterNumbers.append(GutterNumber(value: num, midX: (line.minX + line.maxX) * 0.5, midY: line.midY))
                    continue
                }
            }
            mainLines.append(line)
        }

        // Merge horizontal fragments inside the main card/header column.
        var rows: [Row] = []
        for line in mainLines {
            if isThumbnailOrFilterChrome(line) { continue }
            if let last = rows.last, abs(last.midY - line.midY) < 0.012, line.minX - last.maxX < 0.22 {
                rows[rows.count - 1].text += " " + line.text
                rows[rows.count - 1].minX = min(last.minX, line.minX)
                rows[rows.count - 1].minY = min(last.minY, line.minY)
                rows[rows.count - 1].maxX = max(last.maxX, line.maxX)
                rows[rows.count - 1].maxY = max(last.maxY, line.maxY)
            } else {
                rows.append(Row(text: line.text, minX: line.minX, minY: line.minY, maxX: line.maxX, maxY: line.maxY))
            }
        }

        let meta = rows.map { parseMCQCounts($0.text) }
        var currentSystem: String?
        var results: [ExtractedQBankEntry] = []

        for i in rows.indices {
            let row = rows[i]

            if let header = parseSectionHeader(row, index: i, rows: rows, meta: meta) {
                currentSystem = header
                continue
            }

            guard let counts = meta[i] else { continue }
            guard let titleIndex = findTitleIndexAbove(metaIndex: i, rows: rows, meta: meta) else {
                continue
            }

            var title = cleanTitle(rows[titleIndex].text)

            // Support two-line wrapped module titles directly above `titleIndex`.
            if titleIndex > 0 {
                let prev = rows[titleIndex - 1]
                let gap = rows[titleIndex].midY - prev.midY
                let aligned = abs(prev.minX - rows[titleIndex].minX) < 0.08
                if gap > 0.004, gap < 0.046, aligned,
                   meta[titleIndex - 1] == nil,
                   !isNoiseTitle(prev.text),
                   parseSectionHeader(prev, index: titleIndex - 1, rows: rows, meta: meta) == nil {
                    title = cleanTitle(prev.text) + " " + title
                }
            }

            guard !title.isEmpty, !isNoiseTitle(title) else { continue }

            // Attach the closest left-gutter module number aligned with this card.
            let cardMidY = (rows[titleIndex].midY + row.midY) * 0.5
            let matchedNum = gutterNumbers
                .filter { $0.midX < rows[titleIndex].minX && abs($0.midY - cardMidY) < 0.055 }
                .min { abs($0.midY - cardMidY) < abs($1.midY - cardMidY) }?
                .value

            let lowerMeta = row.text.lowercased()
            let done = lowerMeta.contains("completed")
                || (counts.solved != nil && counts.solved == counts.total)

            results.append(
                ExtractedQBankEntry(
                    number: matchedNum,
                    title: title,
                    questionCount: counts.total,
                    solvedCount: counts.solved,
                    systemName: currentSystem,
                    isCompleted: done
                )
            )
        }

        return results
    }

    // MARK: - Multi-frame merge

    /// Combines extracted QBank entries across video frames/screenshots, keeping scroll order
    /// (or module number order when numbers are present) and picking the cleanest metadata.
    public static func mergeFrames(_ frames: [[ExtractedQBankEntry]]) -> [ExtractedQBankEntry] {
        var ordered: [ExtractedQBankEntry] = []
        var indexByKey: [String: Int] = [:]

        for entry in frames.flatMap({ $0 }) {
            let key = SyllabusBuilder.normalizedTitleKey(entry.title)
            guard !key.isEmpty else { continue }
            if let idx = indexByKey[key] {
                if entry.title.count > ordered[idx].title.count {
                    ordered[idx].title = entry.title
                }
                if ordered[idx].number == nil, let num = entry.number {
                    ordered[idx].number = num
                }
                if ordered[idx].systemName == nil, let sys = entry.systemName {
                    ordered[idx].systemName = sys
                }
                if entry.questionCount > ordered[idx].questionCount {
                    ordered[idx].questionCount = entry.questionCount
                }
                if ordered[idx].solvedCount == nil, let solved = entry.solvedCount {
                    ordered[idx].solvedCount = solved
                }
                if entry.isCompleted {
                    ordered[idx].isCompleted = true
                }
            } else {
                indexByKey[key] = ordered.count
                ordered.append(entry)
            }
        }

        let numberedCount = ordered.filter { $0.number != nil }.count
        if numberedCount >= max(2, ordered.count / 2) {
            return ordered.sorted { a, b in
                switch (a.number, b.number) {
                case let (x?, y?) where x != y: return x < y
                default: return false
                }
            }
        }
        return ordered
    }

    // MARK: - Pasted text list

    /// Parses lines such as:
    /// `# Endocrine System`
    /// `3. General Principles of Endocrinology - 13 MCQs`
    /// `Disorders of Anterior Pituitary (16 Qs)`
    public static func parseTextList(_ text: String) -> [ExtractedQBankEntry] {
        var results: [ExtractedQBankEntry] = []
        var system: String?
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("#") || line.hasSuffix(":") {
                let h = line.trimmingCharacters(in: CharacterSet(charactersIn: "#:").union(.whitespaces))
                if !h.isEmpty { system = tidySystemName(h) }
                continue
            }
            let counts = parseMCQCounts(line)
            var cleaned = line
                .replacingOccurrences(of: #"(?i)\(\s*(\d{1,3}\s*/\s*)?\d{1,3}\s*(?:mcqs?|questions?|qs?)\s*\)"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"(?i)\s*[-–|·,]\s*(\d{1,3}\s*/\s*)?\d{1,3}\s*(?:mcqs?|questions?|qs?)\s*$"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)

            var parsedNumber: Int?
            if let numMatch = firstCaptures(in: cleaned, pattern: #"^(\d{1,3})[.)\-\s]+(.+)$"#),
               let n = Int(numMatch[0]) {
                parsedNumber = n
                cleaned = numMatch[1].trimmingCharacters(in: .whitespaces)
            }

            let finalTitle = cleanTitle(cleaned)
            guard !finalTitle.isEmpty, !isNoiseTitle(finalTitle) else { continue }
            results.append(
                ExtractedQBankEntry(
                    number: parsedNumber,
                    title: finalTitle,
                    questionCount: counts?.total ?? 20,
                    solvedCount: counts?.solved,
                    systemName: system
                )
            )
        }
        return mergeFrames([results])
    }

    // MARK: - Lecture auto-linking

    private static let linkStopWords: Set<String> = [
        "of", "and", "the", "in", "to", "for", "with", "on", "a", "an",
        "part", "video", "qbank", "module", "disorders", "principles", "general",
        "clinical", "features", "management", "overview", "introduction"
    ]

    /// Suggests matching lecture chapters for a QBank module using token overlap and
    /// same-system bias so non-1:1 modules (e.g. "Pituitary Tumours") can link naturally.
    public static func suggestLectureLinks(
        for entry: ExtractedQBankEntry,
        in subject: PlanSubject,
        limit: Int = 3
    ) -> [String] {
        let qTokens = meaningfulTokens(entry.title)
        guard !qTokens.isEmpty else { return [] }
        let entrySys = entry.systemName.map(SyllabusBuilder.normalise) ?? ""

        var scored: [(id: String, score: Double)] = []
        for system in subject.systems {
            let sysNorm = SyllabusBuilder.normalise(system.name)
            let sameSys = !entrySys.isEmpty && (sysNorm.contains(entrySys) || entrySys.contains(sysNorm))
            for chapter in system.chapters {
                let cTokens = meaningfulTokens(chapter.name)
                guard !cTokens.isEmpty else { continue }
                let inter = qTokens.intersection(cTokens).count
                guard inter > 0 else { continue }
                let dice = (2.0 * Double(inter)) / Double(qTokens.count + cTokens.count)
                let containBonus = (SyllabusBuilder.normalizedTitleKey(chapter.name) == SyllabusBuilder.normalizedTitleKey(entry.title)) ? 0.35 : 0.0
                let total = dice + containBonus + (sameSys ? 0.08 : 0.0)
                if total >= 0.45 {
                    scored.append((chapter.id, total))
                }
            }
        }
        return scored.sorted { $0.score > $1.score }.prefix(limit).map(\.id)
    }

    private static func meaningfulTokens(_ s: String) -> Set<String> {
        let stripped = SyllabusBuilder.stripLeadingNumber(s).lowercased()
        let rawWords = stripped.components(separatedBy: CharacterSet.alphanumerics.inverted)
        return Set(rawWords.filter { $0.count >= 2 && !linkStopWords.contains($0) })
    }

    // MARK: - Internals

    private static func isThumbnailOrFilterChrome(_ line: LectureOCRLine) -> Bool {
        let t = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = t.lowercased()
        if lower == "pro" || lower == "free" || lower == "new" || lower == "attempted" { return true }
        if ["all", "paused", "completed", "unattempted", "free"].contains(lower), line.minY < 0.22 {
            return true
        }
        // Top navigation bar centered subject name (above tabs)
        if line.minY < 0.115 && line.minX > 0.28 && line.maxX < 0.72 { return true }
        return false
    }

    private static func parseSectionHeader(
        _ row: Row,
        index: Int,
        rows: [Row],
        meta: [(solved: Int?, total: Int)?]
    ) -> String? {
        let text = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        guard meta[index] == nil else { return nil }
        guard !isNoiseTitle(text) else { return nil }
        if lower.contains("all paused completed") || lower == "all paused completed unattempted free" {
            return nil
        }
        // Filter pill row combined across screen
        if row.minY < 0.20, lower.contains("paused") || lower.contains("unattempted") { return nil }

        // If the very next row is close and carries MCQs, this is a card title, not a header.
        if index + 1 < rows.count,
           meta[index + 1] != nil,
           (rows[index + 1].midY - row.midY) < 0.055 {
            return nil
        }

        let letters = text.filter(\.isLetter)
        let isAllCaps = letters.count >= 4 && letters.allSatisfy(\.isUppercase)
        let hasSystemKeyword = lower.contains("system") || lower.contains("unit") || lower.contains("module")
        if (isAllCaps || hasSystemKeyword) && text.count <= 60 {
            return tidySystemName(text)
        }
        return nil
    }

    private static func tidySystemName(_ s: String) -> String {
        let letters = s.filter(\.isLetter)
        if letters.count >= 3, letters.allSatisfy(\.isUppercase) {
            return s.capitalized
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func findTitleIndexAbove(
        metaIndex: Int,
        rows: [Row],
        meta: [(solved: Int?, total: Int)?]
    ) -> Int? {
        let metaRow = rows[metaIndex]
        var idx = metaIndex - 1
        while idx >= 0 {
            let candidate = rows[idx]
            let gap = metaRow.midY - candidate.midY
            if gap > 0.085 { return nil }
            if gap <= 0.003 {
                idx -= 1
                continue
            }
            if meta[idx] != nil { return nil }
            let trimmed = cleanTitle(candidate.text)
            if trimmed.isEmpty || isNoiseTitle(trimmed) {
                idx -= 1
                continue
            }
            return idx
        }
        return nil
    }

    private static func cleanTitle(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: #"(?i)\b(pro|free)\b\s*$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"^\s*[•·★☆|]+\s*"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isNoiseTitle(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty { return true }
        if lower == "pro" || lower == "free" || lower == "new" { return true }
        if ["all", "paused", "completed", "unattempted"].contains(lower) { return true }
        if lower.contains("mcqs") || lower.contains("questions") { return true }
        if lower.range(of: #"^\d{1,2}:\d{2}\s*(am|pm)?$"#, options: .regularExpression) != nil { return true }
        return false
    }

    private static func firstCaptures(in text: String, pattern: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range) else { return nil }
        return (1..<match.numberOfRanges).compactMap { idx in
            let r = match.range(at: idx)
            guard r.location != NSNotFound, let swiftRange = Range(r, in: text) else { return nil }
            return String(text[swiftRange])
        }
    }
}
