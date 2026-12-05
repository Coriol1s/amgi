//
//  VideoDurations.swift
//  AppCore
//
//  Extracts Marrow lecture titles and video lengths from OCR bounding boxes
//  (screenshots or sampled screen-recording frames) or pasted/imported text
//  lists, and matches them to syllabus chapters by title and context.
//

public import Foundation

/// One line of recognized text with normalized top-down `[0, 1]` bounds.
public struct LectureOCRLine: Sendable, Equatable {
    public var text: String
    public var minX: Double
    public var minY: Double
    public var maxX: Double
    public var maxY: Double

    public var midY: Double { (minY + maxY) * 0.5 }
    public var height: Double { max(0, maxY - minY) }

    public init(text: String, minX: Double, minY: Double, maxX: Double, maxY: Double) {
        self.text = text
        self.minX = minX
        self.minY = minY
        self.maxX = maxX
        self.maxY = maxY
    }
}

/// A parsed `(lecture title, duration in minutes)` pair before syllabus matching.
public struct ExtractedLectureEntry: Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var minutes: Int
    public var contextHints: [String]

    public init(id: String = UUID().uuidString, title: String, minutes: Int, contextHints: [String] = []) {
        self.id = id
        self.title = title
        self.minutes = minutes
        self.contextHints = contextHints
    }
}

/// One syllabus chapter matched to an extracted lecture length.
public struct MatchedLectureDuration: Sendable, Equatable, Identifiable {
    public var id: String { chapterID }
    public var chapterID: String
    public var chapterName: String
    public var subjectName: String
    public var systemName: String
    public var extractedTitle: String
    public var minutes: Int
    public var previousMinutes: Int?
    public var confidence: Double

    public init(
        chapterID: String,
        chapterName: String,
        subjectName: String,
        systemName: String,
        extractedTitle: String,
        minutes: Int,
        previousMinutes: Int? = nil,
        confidence: Double
    ) {
        self.chapterID = chapterID
        self.chapterName = chapterName
        self.subjectName = subjectName
        self.systemName = systemName
        self.extractedTitle = extractedTitle
        self.minutes = minutes
        self.previousMinutes = previousMinutes
        self.confidence = confidence
    }
}

public struct LectureMatchReport: Sendable, Equatable {
    public var matched: [MatchedLectureDuration]
    public var unmatched: [ExtractedLectureEntry]

    public init(matched: [MatchedLectureDuration], unmatched: [ExtractedLectureEntry]) {
        self.matched = matched
        self.unmatched = unmatched
    }
}

public enum LectureDurationExtractor {
    private struct Row {
        var text: String
        var minX: Double
        var minY: Double
        var maxX: Double
        var maxY: Double
        var midY: Double { (minY + maxY) * 0.5 }
    }

    // MARK: - Duration Parsing

    /// Extracts a lecture duration in whole minutes (`1...600`) from text like
    /// `"40 Min"`, `"4.6 | 54 Min"`, `"1 hr 12 min"`, `"1.5h"`, or optionally `"1:12:00"`.
    public static func parseDurationMinutes(_ text: String, allowColon: Bool = false) -> Int? {
        let lower = text.lowercased()
        // Exclude clock times like "2:12 AM" or "4:00 pm".
        if lower.range(of: #"\b\d{1,2}(:\d{2})?\s*(?:am|pm|a\.m\.|p\.m\.)\b"#, options: .regularExpression) != nil {
            return nil
        }

        // 1. Decimal hours: "1.5 hr", "1.5h", "1.25 hours"
        if let dec = matchCaptures(in: text, pattern: #"(?i)(?<![\d.])(\d+\.\d+)\s*(?:hours?|hrs?|h)\b"#),
           let hours = Double(dec[0]) {
            let total = Int((hours * 60.0).rounded())
            return (1...600).contains(total) ? total : nil
        }

        // 2. Integer hours + optional minutes: "1 hr 12 min", "1h 15m", "2 hrs"
        if let hm = matchCaptures(
            in: text,
            pattern: #"(?i)(?<![\d.])(\d+)\s*(?:hours?|hrs?|h)(?:\s*(\d+)\s*(?:minutes?|mins?|m))?\b"#
        ), let hours = Int(hm[0]) {
            let mins = hm.count > 1 ? (Int(hm[1]) ?? 0) : 0
            let total = hours * 60 + mins
            return (1...600).contains(total) ? total : nil
        }

        // 3. Minutes only: "40 Min", "40 mins", "40m", "54 minutes"
        if let m = matchCaptures(
            in: text,
            pattern: #"(?i)(?<![\d.])(\d{1,3})\s*(?:minutes?|mins?|m)\b"#
        ), let mins = Int(m[0]) {
            return (1...600).contains(mins) ? mins : nil
        }

        // 4. Optional hh:mm:ss or mm:ss for structured lists/CSV.
        if allowColon {
            if let hms = matchCaptures(in: text, pattern: #"\b(\d{1,2}):(\d{2}):(\d{2})\b"#),
               let h = Int(hms[0]), let m = Int(hms[1]), let s = Int(hms[2]), m < 60, s < 60 {
                let total = h * 60 + m + (s >= 30 ? 1 : 0)
                return (1...600).contains(total) ? total : nil
            }
            if let ms = matchCaptures(in: text, pattern: #"\b(\d{1,3}):(\d{2})\b"#),
               let m = Int(ms[0]), let s = Int(ms[1]), s < 60 {
                let total = m + (s >= 30 ? 1 : 0)
                return (1...600).contains(total) ? total : nil
            }
        }

        return nil
    }

    // MARK: - OCR Screenshot / Frame Extraction

    public static func extractEntries(from lines: [LectureOCRLine]) -> [ExtractedLectureEntry] {
        let filtered = lines
            .map { line in
                LectureOCRLine(
                    text: line.text.trimmingCharacters(in: .whitespacesAndNewlines),
                    minX: line.minX,
                    minY: line.minY,
                    maxX: line.maxX,
                    maxY: line.maxY
                )
            }
            .filter { !$0.text.isEmpty && $0.minY >= 0.032 }
            .sorted { a, b in
                if abs(a.midY - b.midY) > 0.012 { return a.midY < b.midY }
                return a.minX < b.minX
            }

        guard !filtered.isEmpty else { return [] }

        // Merge horizontal fragments sitting on the same visual line.
        var rows: [Row] = []
        for line in filtered {
            if let last = rows.last, abs(last.midY - line.midY) < 0.012 {
                rows[rows.count - 1].text += " " + line.text
                rows[rows.count - 1].minX = min(last.minX, line.minX)
                rows[rows.count - 1].minY = min(last.minY, line.minY)
                rows[rows.count - 1].maxX = max(last.maxX, line.maxX)
                rows[rows.count - 1].maxY = max(last.maxY, line.maxY)
            } else {
                rows.append(Row(text: line.text, minX: line.minX, minY: line.minY, maxX: line.maxX, maxY: line.maxY))
            }
        }

        // Precompute which rows carry a duration token.
        var rowDuration: [Int?] = rows.map { row in
            let lower = row.text.lowercased()
            if lower.contains("videos watched") || lower.contains("video watched") { return nil }
            return parseDurationMinutes(row.text)
        }

        var subjectHint: String?
        var systemHint: String?
        var results: [ExtractedLectureEntry] = []

        for i in rows.indices {
            let row = rows[i]

            if isTopSubjectHeader(row, hasDuration: rowDuration[i] != nil) {
                subjectHint = row.text
                continue
            }

            let nextIsCloseDuration = (i + 1 < rows.count)
                && rowDuration[i + 1] != nil
                && (rows[i + 1].midY - row.midY) < 0.045
            if let header = parseSystemHeader(row.text, nextIsCloseDuration: nextIsCloseDuration) {
                systemHint = header
                continue
            }

            guard let minutes = rowDuration[i] else { continue }
            let hints = [subjectHint, systemHint].compactMap { $0 }

            // Case 1: Inline title + duration on the same visual row.
            if let inlineTitle = extractInlineTitle(from: row.text),
               !isNoiseTitle(inlineTitle) {
                results.append(ExtractedLectureEntry(title: inlineTitle, minutes: minutes, contextHints: hints))
                continue
            }

            // Case 2: Marrow index card — title row sits directly above the rating/duration row.
            guard let titleIndex = findTitleIndexAbove(durationIndex: i, rows: rows, rowDuration: rowDuration) else {
                continue
            }
            var combinedTitle = cleanTitleText(rows[titleIndex].text)

            // Check for a second wrapped line immediately above `titleIndex`.
            if titleIndex > 0 {
                let prev = rows[titleIndex - 1]
                let gap = rows[titleIndex].midY - prev.midY
                let xAligned = abs(prev.minX - rows[titleIndex].minX) < 0.08
                if gap > 0.004, gap < 0.045, xAligned,
                   rowDuration[titleIndex - 1] == nil,
                   !isNoiseTitle(prev.text),
                   !isTopSubjectHeader(prev, hasDuration: false),
                   parseSystemHeader(prev.text, nextIsCloseDuration: false) == nil {
                    combinedTitle = cleanTitleText(prev.text) + " " + combinedTitle
                }
            }

            guard !combinedTitle.isEmpty, !isNoiseTitle(combinedTitle) else { continue }
            results.append(ExtractedLectureEntry(title: combinedTitle, minutes: minutes, contextHints: hints))
        }

        return results
    }

    // MARK: - Text / CSV Import

    public static func parseTextList(_ text: String) -> [ExtractedLectureEntry] {
        let lines = text.components(separatedBy: .newlines)
        var results: [ExtractedLectureEntry] = []
        var contextHints: [String] = []

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            let lower = line.lowercased()
            if lower.hasPrefix("topic,") || lower.hasPrefix("chapter,") || lower.hasPrefix("lecture,") || lower.hasPrefix("#") {
                continue
            }

            // Try delimited formats first: tab or comma ("Subject, System, Topic, 40" or "Topic, 40 min")
            let parts = line.split(whereSeparator: { $0 == "\t" || $0 == "," }).map {
                String($0).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if parts.count >= 2, let mins = parseDurationMinutes(parts.last ?? "", allowColon: true) ?? bareMinutes(parts.last ?? "") {
                let titlePart = parts[parts.count - 2]
                let prefixHints = parts.count > 2 ? Array(parts.dropLast(2)) : contextHints
                let cleaned = cleanTitleText(titlePart)
                if !cleaned.isEmpty, !isNoiseTitle(cleaned) {
                    results.append(ExtractedLectureEntry(title: cleaned, minutes: mins, contextHints: prefixHints))
                }
                continue
            }

            // Dash / colon / pipe separator near the end ("Diarrhea - 40 min", "Diarrhea: 1h 10m")
            if let splitMatch = splitTrailingDuration(line, allowColon: true),
               !isNoiseTitle(splitMatch.title) {
                results.append(ExtractedLectureEntry(title: splitMatch.title, minutes: splitMatch.minutes, contextHints: contextHints))
                continue
            }

            // Section context line without duration (e.g. "Medicine > Gastroenterology" or "GASTROENTEROLOGY")
            if parseDurationMinutes(line, allowColon: false) == nil, !isNoiseTitle(line) {
                let splitHints = line
                    .components(separatedBy: CharacterSet(charactersIn: ">›/"))
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                if !splitHints.isEmpty {
                    contextHints = splitHints
                }
            }
        }

        return results
    }

    // MARK: - Syllabus Matching

    public static func match(
        entries: [ExtractedLectureEntry],
        in syllabus: PlanSyllabus,
        existingDurations: [String: Int] = [:],
        scopedSubjectID: String? = nil,
        scopedSystemID: String? = nil
    ) -> LectureMatchReport {
        struct ChapterVote {
            var subjectName: String
            var systemName: String
            var chapter: PlanChapter
            var extractedTitle: String
            var confidence: Double
            var minuteCounts: [Int: (count: Int, bestConfidence: Double)] = [:]
        }

        struct UnmatchedBucket {
            var title: String
            var contextHints: [String]
            var minuteCounts: [Int: Int] = [:]
        }

        let targetSubjects = syllabus.subjects.filter { scopedSubjectID == nil || $0.id == scopedSubjectID }

        var matchedByChapter: [String: ChapterVote] = [:]
        var unmatchedBuckets: [String: UnmatchedBucket] = [:]

        for entry in entries {
            let entryWords = normalizedWords(entry.title, stripLeadingNumber: true)
            guard !entryWords.isEmpty else { continue }
            let entryNormalized = entryWords.joined(separator: " ")

            let hintTokens: [[String]] = entry.contextHints
                .map { normalizedWords($0, stripLeadingNumber: false) }
                .filter { !$0.isEmpty }

            var best: (subject: PlanSubject, system: PlanSystem, chapter: PlanChapter, score: Double)?

            for subject in targetSubjects {
                let subjectWords = Set(normalizedWords(subject.name, stripLeadingNumber: false))
                let subjectHintMatches = hintTokens.contains { hint in
                    !subjectWords.isEmpty && Set(hint).intersection(subjectWords).count >= min(1, subjectWords.count)
                }

                let systems = subject.systems.filter { scopedSystemID == nil || $0.id == scopedSystemID }
                for system in systems {
                    let systemWords = Set(normalizedWords(system.name, stripLeadingNumber: false))
                    let systemHintMatches = hintTokens.contains { hint in
                        let overlap = Set(hint).intersection(systemWords).count
                        return !systemWords.isEmpty && Double(overlap) / Double(min(hint.count, systemWords.count)) >= 0.5
                    }

                    for chapter in system.chapters {
                        let chWords = normalizedWords(chapter.name, stripLeadingNumber: true)
                        guard !chWords.isEmpty else { continue }

                        let titleScore = titleSimilarity(
                            entryWords: entryWords,
                            entryJoined: entryNormalized,
                            chapterWords: chWords
                        )
                        let minThreshold = systemHintMatches ? 0.50 : 0.62
                        guard titleScore >= minThreshold else { continue }

                        var totalScore = titleScore
                        if systemHintMatches { totalScore += 0.20 }
                        if subjectHintMatches { totalScore += 0.08 }

                        if let currentBest = best {
                            if totalScore > currentBest.score {
                                best = (subject, system, chapter, totalScore)
                            }
                        } else {
                            best = (subject, system, chapter, totalScore)
                        }
                    }
                }
            }

            if let best {
                var vote = matchedByChapter[best.chapter.id] ?? ChapterVote(
                    subjectName: best.subject.name,
                    systemName: best.system.name,
                    chapter: best.chapter,
                    extractedTitle: entry.title,
                    confidence: best.score
                )
                let prev = vote.minuteCounts[entry.minutes] ?? (count: 0, bestConfidence: 0)
                vote.minuteCounts[entry.minutes] = (
                    count: prev.count + 1,
                    bestConfidence: max(prev.bestConfidence, best.score)
                )
                if best.score > vote.confidence {
                    vote.confidence = best.score
                    vote.extractedTitle = entry.title
                }
                matchedByChapter[best.chapter.id] = vote
            } else {
                var bucket = unmatchedBuckets[entryNormalized] ?? UnmatchedBucket(
                    title: entry.title,
                    contextHints: entry.contextHints
                )
                bucket.minuteCounts[entry.minutes, default: 0] += 1
                unmatchedBuckets[entryNormalized] = bucket
            }
        }

        // Preserve syllabus order for the review list.
        var matched: [MatchedLectureDuration] = []
        for subject in targetSubjects {
            for system in subject.systems where scopedSystemID == nil || system.id == scopedSystemID {
                for chapter in system.chapters {
                    guard let vote = matchedByChapter[chapter.id] else { continue }
                    let bestMinutes = vote.minuteCounts.max { a, b in
                        if a.value.count != b.value.count { return a.value.count < b.value.count }
                        if a.value.bestConfidence != b.value.bestConfidence { return a.value.bestConfidence < b.value.bestConfidence }
                        return a.key < b.key
                    }?.key ?? 0
                    guard bestMinutes > 0 else { continue }
                    matched.append(
                        MatchedLectureDuration(
                            chapterID: chapter.id,
                            chapterName: chapter.name,
                            subjectName: vote.subjectName,
                            systemName: vote.systemName,
                            extractedTitle: vote.extractedTitle,
                            minutes: bestMinutes,
                            previousMinutes: existingDurations[chapter.id],
                            confidence: min(1.0, vote.confidence)
                        )
                    )
                }
            }
        }

        let unmatched: [ExtractedLectureEntry] = unmatchedBuckets.values
            .compactMap { bucket in
                guard let mins = bucket.minuteCounts.max(by: { $0.value < $1.value })?.key else { return nil }
                return ExtractedLectureEntry(title: bucket.title, minutes: mins, contextHints: bucket.contextHints)
            }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }

        return LectureMatchReport(matched: matched, unmatched: unmatched)
    }

    // MARK: - Helpers

    private static func findTitleIndexAbove(durationIndex: Int, rows: [Row], rowDuration: [Int?]) -> Int? {
        let durRow = rows[durationIndex]
        for j in stride(from: durationIndex - 1, through: 0, by: -1) {
            let cand = rows[j]
            let dy = durRow.midY - cand.midY
            if dy > 0.11 { break }
            guard dy > 0.006 else { continue }
            guard rowDuration[j] == nil else { continue }
            if isNoiseTitle(cand.text) { continue }
            if isTopSubjectHeader(cand, hasDuration: false) { continue }
            if parseSystemHeader(cand.text, nextIsCloseDuration: false) != nil { continue }

            let aligned = cand.minX <= durRow.maxX + 0.05 && cand.maxX >= durRow.minX - 0.18
            if aligned {
                return j
            }
        }
        return nil
    }

    private static func isTopSubjectHeader(_ row: Row, hasDuration: Bool) -> Bool {
        guard !hasDuration, row.minY < 0.12 else { return false }
        let cleaned = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isNoiseTitle(cleaned) else { return false }
        let words = cleaned.split(whereSeparator: \.isWhitespace)
        return (1...3).contains(words.count)
    }

    private static func parseSystemHeader(_ text: String, nextIsCloseDuration: Bool) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4 else { return nil }

        // "GASTROENTEROLOGY - E8" or "CARDIOLOGY - EDITION 8"
        if let stripped = trimmed.range(
            of: #"(?i)\s*[-–—]\s*(?:e\d+|edition\s*\d+)\s*$"#,
            options: .regularExpression
        ) {
            let head = String(trimmed[..<stripped.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if head.count >= 3 { return head.capitalized }
        }

        // All-caps header not immediately paired with a lecture duration directly below.
        guard !nextIsCloseDuration else { return nil }
        let letters = trimmed.filter(\.isLetter)
        guard letters.count >= 4, letters.allSatisfy(\.isUppercase) else { return nil }
        let lower = trimmed.lowercased()
        if lower == "pro" { return nil }
        return trimmed.capitalized
    }

    private static func isNoiseTitle(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count < 3 { return true }
        let lower = trimmed.lowercased()
        let exactNoise: Set<String> = [
            "all", "paused", "completed", "unattempted", "pro", "contributing editor", "marrow",
        ]
        if exactNoise.contains(lower) { return true }
        if lower.hasPrefix("all paused") || lower.contains("videos watched") || lower.contains("video watched") {
            return true
        }
        if lower.hasPrefix("dr.") || lower.hasPrefix("dr ") || lower.contains("contributing editor") {
            return true
        }
        if lower.hasPrefix("note:") || lower.contains("years of experience") {
            return true
        }
        // Standalone rating ("4.5", "4.6") or small index badge ("1", "2", "14/204")
        if trimmed.range(of: #"^\d+(?:[./]\d+)?$"#, options: .regularExpression) != nil {
            return true
        }
        if !trimmed.contains(where: \.isLetter) { return true }
        return false
    }

    private static func cleanTitleText(_ text: String) -> String {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = s.range(of: #"^\d{1,3}[\s.)-]+(?=[A-Za-z])"#, options: .regularExpression) {
            s.removeSubrange(r)
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractInlineTitle(from text: String) -> String? {
        splitTrailingDuration(text, allowColon: false)?.title
    }

    private static func splitTrailingDuration(_ line: String, allowColon: Bool) -> (title: String, minutes: Int)? {
        let pattern = allowColon
            ? #"(?i)(?:\s*[-–—:|(]\s*)?(?:★\s*)?(?:\d\.\d\s*[|·]?\s*)?(?:(\d+(?:\.\d+)?\s*(?:hours?|hrs?|h)\s*(?:\d+\s*(?:minutes?|mins?|m))?)|(\d{1,3}\s*(?:minutes?|mins?|m))|(\d{1,3}:\d{2}(?::\d{2})?))\)?\s*$"#
            : #"(?i)(?:\s*[-–—:|(]\s*)?(?:★\s*)?(?:\d\.\d\s*[|·]?\s*)?(?:(\d+(?:\.\d+)?\s*(?:hours?|hrs?|h)\s*(?:\d+\s*(?:minutes?|mins?|m))?)|(\d{1,3}\s*(?:minutes?|mins?|m)))\)?\s*$"#

        guard let range = line.range(of: pattern, options: .regularExpression) else { return nil }
        let suffix = String(line[range])
        guard let mins = parseDurationMinutes(suffix, allowColon: allowColon) else { return nil }
        let head = cleanTitleText(String(line[..<range.lowerBound]))
        guard head.filter(\.isLetter).count >= 3 else { return nil }
        return (head, mins)
    }

    private static func bareMinutes(_ s: String) -> Int? {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let v = Int(trimmed), (1...600).contains(v) else { return nil }
        return v
    }

    private static func matchCaptures(in text: String, pattern: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)
        guard let match = regex.firstMatch(in: text, range: range) else { return nil }
        var captures: [String] = []
        for idx in 1..<match.numberOfRanges {
            let r = match.range(at: idx)
            if r.location != NSNotFound {
                captures.append(ns.substring(with: r))
            }
        }
        return captures.isEmpty ? nil : captures
    }

    private static let matchStopwords: Set<String> = [
        "the", "and", "of", "in", "for", "to", "with", "on", "a", "an", "part",
    ]

    private static let spellingNormalizations: [String: String] = [
        "diarrhoea": "diarrhea",
        "anaemia": "anemia",
        "oedema": "edema",
        "oesophagus": "esophagus",
        "oesophageal": "esophageal",
        "haemorrhage": "hemorrhage",
        "haematology": "hematology",
        "haemolytic": "hemolytic",
        "paediatric": "pediatric",
        "paediatrics": "pediatrics",
        "gynaecology": "gynecology",
        "aetiology": "etiology",
        "ischaemic": "ischemic",
        "ischaemia": "ischemia",
        "tumour": "tumor",
        "tumours": "tumors",
        "leukaemia": "leukemia",
        "coeliac": "celiac",
        "foetal": "fetal",
        "faecal": "fecal",
        "git": "gi",
        "gastrointestinal": "gi",
    ]

    private static func normalizedWords(_ raw: String, stripLeadingNumber: Bool) -> [String] {
        var text = raw.lowercased()
            .replacingOccurrences(of: "&", with: " and ")
            .replacingOccurrences(of: "_", with: " ")

        if stripLeadingNumber,
           let r = text.range(of: #"^\s*\d+[a-z]?(?:[\s.:_-]+|$)"#, options: .regularExpression) {
            text.removeSubrange(r)
        }

        let tokens = text
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map { token -> String in
                let s = String(token)
                if let mapped = spellingNormalizations[s] { return mapped }
                if s.hasPrefix("haem") { return "hem" + s.dropFirst(4) }
                if s.hasPrefix("oesoph") { return "esoph" + s.dropFirst(6) }
                return s
            }
            .filter { $0.count > 1 || $0.allSatisfy(\.isNumber) }

        let content = tokens.filter { !matchStopwords.contains($0) }
        return content.isEmpty ? tokens : content
    }

    private static func titleSimilarity(
        entryWords: [String],
        entryJoined: String,
        chapterWords: [String]
    ) -> Double {
        let chapterJoined = chapterWords.joined(separator: " ")
        if entryJoined == chapterJoined { return 1.0 }

        let eSet = Set(entryWords)
        let cSet = Set(chapterWords)
        let shared = eSet.intersection(cSet).count
        guard shared > 0 else { return 0 }

        var dice = (2.0 * Double(shared)) / Double(eSet.count + cSet.count)

        // Small boost when every content word of a multi-word title matches inside the other.
        let minCount = min(eSet.count, cSet.count)
        if minCount >= 2, shared == minCount {
            dice = max(dice, 0.72)
        }
        return dice
    }
}
