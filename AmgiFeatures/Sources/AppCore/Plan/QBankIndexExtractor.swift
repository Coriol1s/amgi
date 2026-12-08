//
//  QBankIndexExtractor.swift
//  AppCore
//
//  Extracts Marrow QBank module titles, numbers, systems, MCQ counts, and
//  Schema topic breakdowns from OCR bounding boxes (screenshots or sampled
//  screen-recording frames) or pasted lists, and repairs / deduplicates
//  QBank lists cleanly.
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
    public var schemaTopics: [String]
    public var completedDateText: String?

    public init(
        id: String = UUID().uuidString,
        number: Int? = nil,
        title: String,
        questionCount: Int,
        solvedCount: Int? = nil,
        systemName: String? = nil,
        isCompleted: Bool = false,
        schemaTopics: [String] = [],
        completedDateText: String? = nil
    ) {
        self.id = id
        self.number = number
        self.title = title
        self.questionCount = max(0, questionCount)
        self.solvedCount = solvedCount
        self.systemName = systemName
        self.isCompleted = isCompleted
        self.schemaTopics = schemaTopics
        self.completedDateText = completedDateText
    }
}

public struct ExtractedQBankSchema: Sendable, Equatable, Identifiable {
    public var id: String
    public var moduleTitle: String
    public var subjectName: String?
    public var questionCount: Int?
    public var isCompleted: Bool
    public var schemaTopics: [String]

    public init(
        id: String = UUID().uuidString,
        moduleTitle: String,
        subjectName: String? = nil,
        questionCount: Int? = nil,
        isCompleted: Bool = false,
        schemaTopics: [String] = []
    ) {
        self.id = id
        self.moduleTitle = moduleTitle
        self.subjectName = subjectName
        self.questionCount = questionCount
        self.isCompleted = isCompleted
        self.schemaTopics = schemaTopics
    }
}

public enum QBankIndexExtractor {
    public enum DetectedScreenKind: Sendable, Equatable {
        case moduleList
        case schemaDetail
        case transitionOrIgnored
    }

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

    private struct ModuleKey {
        let number: Int?
        let title: String
        let normKey: String
        let bigrams: [String: Int]
        let bigramCount: Int
        let questionCount: Int
        let systemName: String?

        init(number: Int?, title: String, questionCount: Int, systemName: String?) {
            self.number = number
            self.title = title
            let key = SyllabusBuilder.normalizedTitleKey(title)
            self.normKey = key
            let (bg, total) = QBankIndexExtractor.makeBigrams(key)
            self.bigrams = bg
            self.bigramCount = total
            self.questionCount = questionCount
            self.systemName = systemName
        }
    }

    private enum Regex {
        static let mcqRatio = try? NSRegularExpression(pattern: #"(?i)\b(\d{1,3})\s*/\s*(\d{1,3})\s*(?:mcqs?|questions?|qs?)\b"#)
        static let mcqSingle = try? NSRegularExpression(pattern: #"(?i)(?<![\d.])(\d{1,3})\s*(?:mcqs?|questions?|qs?)\b"#)
        static let percentScore = try? NSRegularExpression(pattern: #"(?i)\b(\d{1,3})\s*%"#)
        static let schemaFractionSuffix = try? NSRegularExpression(pattern: #"\s+\d{1,2}\s*/\s*\d{1,2}\s*[>›]?\s*$"#)
        static let schemaFractionOnly = try? NSRegularExpression(pattern: #"^\s*\d{1,2}\s*/\s*\d{1,2}\s*[>›]?\s*$"#)
        static let internalFraction = try? NSRegularExpression(pattern: #"\b\d{1,2}\s*/\s*\d{1,2}\b"#)
        static let trailingArrow = try? NSRegularExpression(pattern: #"\s*[>›]\s*$"#)
        static let pastedMCQ = try? NSRegularExpression(pattern: #"(?i)\(\s*(\d{1,3}\s*/\s*)?\d{1,3}\s*(?:mcqs?|questions?|qs?)\s*\)"#)
        static let pastedMCQSuffix = try? NSRegularExpression(pattern: #"(?i)(?:\s*[-–|·,]\s*|\s+)(\d{1,3}\s*/\s*)?\d{1,3}\s*(?:mcqs?|questions?|qs?)\s*$"#)
        static let pastedNumber = try? NSRegularExpression(pattern: #"^(\d{1,3})[.)\-\s]+(.+)$"#)
        static let parenthetical = try? NSRegularExpression(pattern: #"\(([^)]*)\)"#)
        static let trailingBadge = try? NSRegularExpression(pattern: #"(?i)\b(a\s+pro|pro|free)\b\s*$"#)
        static let leadingGlyphs = try? NSRegularExpression(pattern: #"^\s*[°•·★☆|]+\s*"#)
        static let leadingZeroNoise = try? NSRegularExpression(pattern: #"^\s*(?:0{1,2}|[0°]\s*0)\s+(?=[A-Za-z])"#)
        static let clockTime = try? NSRegularExpression(pattern: #"^\d{1,2}:\d{2}\s*(am|pm)?$"#)
    }

    private static let filterBarWords: Set<String> = ["all", "paused", "completed", "unattempted", "free"]

    // MARK: - Question count & screen classification

    /// Extracts question count from Marrow metadata rows such as:
    /// `"★ 4.5 | 13 MCQs"`, `"4.5 16 MCQs"`, `"21 MCQs"`, `"12/34 MCQs"`, `"30 Qs"`.
    public static func parseMCQCounts(_ text: String) -> (solved: Int?, total: Int)? {
        if let ratio = firstCaptures(in: text, regex: Regex.mcqRatio),
           let solved = Int(ratio[0]), let total = Int(ratio[1]), (1...500).contains(total) {
            return (min(solved, total), total)
        }
        if let m = firstCaptures(in: text, regex: Regex.mcqSingle),
           let total = Int(m[0]), (1...500).contains(total) {
            return (nil, total)
        }
        return nil
    }

    private static func parsePercentScore(_ text: String) -> Int? {
        guard let m = firstCaptures(in: text, regex: Regex.percentScore),
              let pct = Int(m[0]), (0...100).contains(pct) else { return nil }
        return pct
    }

    /// Distinguishes clean Marrow QBank module lists from opened Schema detail screens
    /// and mid-slide/transition/loading frames so frames never cross-contaminate.
    public static func classifyScreen(from lines: [LectureOCRLine]) -> DetectedScreenKind {
        let nonEmpty = lines.compactMap { line -> LectureOCRLine? in
            let t = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return nil }
            return LectureOCRLine(text: t, minX: line.minX, minY: line.minY, maxX: line.maxX, maxY: line.maxY)
        }
        guard !nonEmpty.isEmpty else { return .transitionOrIgnored }

        var matchedFilterTokens = Set<String>()
        for line in nonEmpty where line.minY < 0.185 {
            let words = line.text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
            for w in words where filterBarWords.contains(w) {
                matchedFilterTokens.insert(w)
            }
        }
        let hasFilterBar = matchedFilterTokens.count >= 2

        var schemaHeadingMinX: Double?
        var schemaExplicitCue = false
        var schemaFractionRows = 0

        for line in nonEmpty {
            let lower = line.text.lowercased()
            let isSchemaHead = lower == "schema"
                || lower.hasPrefix("schema new")
                || lower.hasPrefix("schema ")
                || lower.contains("schema is a collection")
                || lower.contains("following schema topics")
            if isSchemaHead {
                schemaExplicitCue = true
                if schemaHeadingMinX == nil || line.minX < (schemaHeadingMinX ?? 1) {
                    schemaHeadingMinX = line.minX
                }
            }
            if lower.contains("completed this module")
                || lower.contains("this module covers")
                || lower.contains("0 bookmarks")
                || lower.contains("bookmarks")
                || lower.contains("you solved")
                || lower.contains("you performed")
                || lower == "solve"
                || lower == "solve now"
                || lower == "review" {
                schemaExplicitCue = true
            }
            if !lower.contains("mcq"), !lower.contains("question"), !lower.contains("completed on"),
               matchesRegex(Regex.schemaFractionSuffix, in: line.text)
                || matchesRegex(Regex.schemaFractionOnly, in: line.text) {
                schemaFractionRows += 1
            }
        }

        let hasSchemaCues = schemaExplicitCue || schemaFractionRows >= 2

        // Split navigation transition frames show both the left QBank list and sliding Schema pane.
        if hasFilterBar && hasSchemaCues {
            return .transitionOrIgnored
        }
        if hasSchemaCues {
            if let minX = schemaHeadingMinX, minX > 0.26 {
                return .transitionOrIgnored
            }
            return .schemaDetail
        }

        let metaLines = nonEmpty.filter { parseMCQCounts($0.text) != nil }
        guard !metaLines.isEmpty else { return .transitionOrIgnored }

        // If all MCQ cards are slid far off to the left edge during push animation, ignore.
        if metaLines.allSatisfy({ $0.minX < 0.14 }) {
            return .transitionOrIgnored
        }
        return .moduleList
    }

    // MARK: - OCR Extraction (Screen Recording / Screenshots)

    /// Extracts Marrow QBank module entries from OCR lines of a single frame or screenshot.
    /// Set `cropScrollingEdges = true` for screen-recording frames so half-clipped bottom/top
    /// rows and the sticky translucent filter bar are cropped cleanly.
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

        guard !cleaned.isEmpty, classifyScreen(from: cleaned) == .moduleList else { return [] }

        // Detect translucent sticky filter bar so partially scrolled cards behind it are excluded.
        let filterBarMaxY: Double? = {
            let ys = cleaned.compactMap { line -> Double? in
                guard line.minY < 0.175 else { return nil }
                let words = line.text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
                return words.contains(where: { filterBarWords.contains($0) }) ? line.maxY : nil
            }
            return ys.max()
        }()
        let cardMinY = cropScrollingEdges ? max(minYBound, (filterBarMaxY ?? 0) + 0.005) : minYBound

        // Locate all metadata ("MCQs") lines first so we can anchor each card's
        // true text column and isolate both the left number gutter and thumbnails.
        let metaLines = cleaned.filter { $0.minY >= cardMinY && parseMCQCounts($0.text) != nil }
        guard !metaLines.isEmpty else { return [] }
        let titleColumnMinX = estimateTitleColumnMinX(cleaned: cleaned, metaLines: metaLines)

        // Strict left-gutter number isolation (x ~ 0.188 on iPad, separated from thumbnail x ~ 0.220..0.282).
        let gutterMaxX = titleColumnMinX >= 0.25 ? (titleColumnMinX - 0.072) : (titleColumnMinX - 0.035)
        var gutterNumbers: [GutterNumber] = []
        var nonGutterLines: [LectureOCRLine] = []

        for line in cleaned {
            if line.minY >= cardMinY,
               let num = Int(line.text), (1...500).contains(num),
               line.maxX <= gutterMaxX, line.minX < 0.23 {
                let hasCardTextToRight = metaLines.contains { other in
                    other.minX >= titleColumnMinX - 0.03 && abs(other.midY - line.midY) < 0.068
                } || cleaned.contains { other in
                    other.minX >= titleColumnMinX - 0.02 && abs(other.midY - line.midY) < 0.055
                }
                if hasCardTextToRight {
                    gutterNumbers.append(GutterNumber(value: num, midX: (line.minX + line.maxX) * 0.5, midY: line.midY))
                    continue
                }
            }
            nonGutterLines.append(line)
        }

        let medianGutterX: Double? = {
            guard !gutterNumbers.isEmpty else { return nil }
            let sorted = gutterNumbers.map(\.midX).sorted()
            return sorted[sorted.count / 2]
        }()

        // Remove nav chrome, filter pills, occluded rows behind filter bar, and thumbnail text.
        let filteredLines = nonGutterLines.filter { line in
            if isThumbnailOrFilterChrome(line) { return false }
            if cropScrollingEdges, line.minY < cardMinY {
                let lower = line.text.lowercased()
                let isHeaderText = lower == "general" || lower.contains("system")
                if !isHeaderText { return false }
            }
            if isInsideThumbnailStrip(line, titleColumnMinX: titleColumnMinX, metaLines: metaLines) {
                return false
            }
            return true
        }

        // Merge horizontal boxes on the same line inside a bounded column gap (prevents split-pane concatenation).
        var rows: [Row] = []
        for line in filteredLines {
            if let last = rows.last,
               abs(last.midY - line.midY) < 0.013,
               line.minX >= last.minX - 0.02,
               (line.minX - last.maxX) <= 0.085 {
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

            if let header = parseSectionHeader(
                row,
                index: i,
                rows: rows,
                meta: meta,
                titleColumnMinX: titleColumnMinX
            ) {
                currentSystem = header
                continue
            }

            guard row.minY >= cardMinY, let counts = meta[i] else { continue }
            guard let titleIndex = findTitleIndexAbove(
                metaIndex: i,
                rows: rows,
                meta: meta,
                titleColumnMinX: titleColumnMinX,
                minTitleY: cardMinY
            ) else {
                continue
            }

            var title = cleanTitle(rows[titleIndex].text)

            // Support two-line wrapped module titles directly above `titleIndex`.
            if titleIndex > 0 {
                let prev = rows[titleIndex - 1]
                let gap = rows[titleIndex].midY - prev.midY
                let verticalEdgeGap = rows[titleIndex].minY - prev.maxY
                let aligned = abs(prev.minX - rows[titleIndex].minX) < 0.08
                if prev.minY >= cardMinY,
                   gap > 0.004, gap < 0.056, verticalEdgeGap < 0.028, aligned,
                   meta[titleIndex - 1] == nil,
                   !isNoiseTitle(prev.text),
                   parseSectionHeader(prev, index: titleIndex - 1, rows: rows, meta: meta, titleColumnMinX: titleColumnMinX) == nil {
                    let prevClean = cleanTitle(prev.text)
                    if !prevClean.isEmpty && isPlausibleModuleTitle(prevClean) && !isClippedOrDetailFragment(prevClean) {
                        title = prevClean + " " + title
                    }
                }
            }

            title = cleanTitle(title)
            guard isPlausibleModuleTitle(title), !isClippedOrDetailFragment(title) else { continue }

            // Attach the closest left-gutter module number aligned with this card.
            let cardMidY = (rows[titleIndex].midY + row.midY) * 0.5
            let matchedNum = gutterNumbers
                .filter { g in
                    guard g.midX < rows[titleIndex].minX && abs(g.midY - cardMidY) < 0.06 else { return false }
                    if let medianGutterX, abs(g.midX - medianGutterX) > 0.045 { return false }
                    return true
                }
                .min { abs($0.midY - cardMidY) < abs($1.midY - cardMidY) }?
                .value

            let lowerMeta = row.text.lowercased()
            let pct = parsePercentScore(row.text)
            var solvedCount = counts.solved
            if solvedCount == nil, let pct {
                solvedCount = Int((Double(pct) / 100.0 * Double(counts.total)).rounded())
            }

            // Inspect immediate completion-date line below the MCQ row (`Completed on 05 Dec 2026`).
            var completedDate: String?
            if i + 1 < rows.count, meta[i + 1] == nil {
                let nextRow = rows[i + 1]
                let dyBelow = nextRow.minY - row.maxY
                let nextLower = nextRow.text.lowercased()
                if dyBelow >= -0.005, dyBelow < 0.038,
                   nextRow.minX >= titleColumnMinX - 0.04,
                   (nextLower.contains("completed on") || nextLower.hasPrefix("completed ")) {
                    completedDate = nextRow.text.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }

            let done = lowerMeta.contains("completed")
                || pct != nil
                || completedDate != nil
                || (solvedCount != nil && solvedCount == counts.total)

            results.append(
                ExtractedQBankEntry(
                    number: matchedNum,
                    title: SyllabusBuilder.medicalTitleCase(title),
                    questionCount: counts.total,
                    solvedCount: solvedCount,
                    systemName: currentSystem,
                    isCompleted: done,
                    completedDateText: completedDate
                )
            )
        }

        return results
    }

    // MARK: - Multi-frame merge with consensus voting

    /// Combines extracted QBank entries across video frames/screenshots using sticky system
    /// carry-forward, fuzzy clustering, frequency consensus voting, and scroll-order
    /// preservation with outlier-number repair.
    public static func mergeFrames(_ frames: [[ExtractedQBankEntry]]) -> [ExtractedQBankEntry] {
        struct Observation {
            var entry: ExtractedQBankEntry
            var frameIndex: Int
        }
        struct Cluster {
            var observations: [Observation]
            var keys: [ModuleKey]
            var firstFrame: Int
        }

        // First pass: carry `lastSystem` forward sequentially across frames.
        var normalizedFrames: [[ExtractedQBankEntry]] = []
        var stickySystem: String?
        var minNumberBySystem: [String: Int] = [:]
        for frame in frames {
            var adjusted: [ExtractedQBankEntry] = []
            for (itemIdx, var item) in frame.enumerated() {
                if let sys = item.systemName, !sys.isEmpty, isNoiseSystemName(sys) {
                    item.systemName = nil
                }
                if let sys = item.systemName, !sys.isEmpty {
                    stickySystem = sys
                    if let n = item.number {
                        minNumberBySystem[sys] = min(minNumberBySystem[sys] ?? n, n)
                    }
                } else if let sticky = stickySystem {
                    // A headerless row sitting ABOVE the sticky system's header (boundary frame)
                    // belongs to the previous system, never the sticky one.
                    let headerBelow = frame[(itemIdx + 1)...].contains { $0.systemName == sticky }
                    let precedes = item.number.flatMap { n in minNumberBySystem[sticky].map { n < $0 } } ?? false
                    if !headerBelow, !precedes {
                        item.systemName = sticky
                    }
                }
                adjusted.append(item)
            }
            normalizedFrames.append(adjusted)
        }

        var clusters: [Cluster] = []

        for (frameIdx, frame) in normalizedFrames.enumerated() {
            for item in frame {
                guard isPlausibleModuleTitle(item.title), !isClippedOrDetailFragment(item.title) else { continue }
                let itemKey = ModuleKey(
                    number: item.number,
                    title: item.title,
                    questionCount: item.questionCount,
                    systemName: item.systemName
                )
                guard !itemKey.normKey.isEmpty else { continue }

                if let cIdx = matchingClusterIndex(for: itemKey, in: clusters.map(\.keys)) {
                    clusters[cIdx].observations.append(Observation(entry: item, frameIndex: frameIdx))
                    clusters[cIdx].keys.append(itemKey)
                } else {
                    clusters.append(
                        Cluster(
                            observations: [Observation(entry: item, frameIndex: frameIdx)],
                            keys: [itemKey],
                            firstFrame: frameIdx
                        )
                    )
                }
            }
        }

        var supportByID: [String: Int] = [:]
        var voted: [ExtractedQBankEntry] = clusters.compactMap { cluster in
            let entries = cluster.observations.map(\.entry)
            guard let bestTitle = chooseConsensusTitle(entries.map(\.title)),
                  isPlausibleModuleTitle(bestTitle),
                  !isClippedOrDetailFragment(bestTitle) else { return nil }

            let bestNumber = chooseConsensusInt(entries.compactMap(\.number))
            let bestCount = chooseConsensusInt(entries.map(\.questionCount).filter { $0 > 0 }) ?? (entries.first?.questionCount ?? 20)
            let bestSystem = chooseConsensusString(entries.compactMap(\.systemName))
            let bestSolved = chooseConsensusInt(entries.compactMap(\.solvedCount))
            let isCompleted = entries.contains(where: \.isCompleted)

            var mergedSchema: [String] = []
            var seenSchema = Set<String>()
            for s in entries.flatMap(\.schemaTopics) where seenSchema.insert(SyllabusBuilder.normalise(s)).inserted {
                mergedSchema.append(s)
            }

            let built = ExtractedQBankEntry(
                number: bestNumber,
                title: SyllabusBuilder.medicalTitleCase(bestTitle),
                questionCount: bestCount,
                solvedCount: bestSolved,
                systemName: bestSystem.map(SyllabusBuilder.medicalTitleCase),
                isCompleted: isCompleted,
                schemaTopics: mergedSchema,
                completedDateText: entries.compactMap(\.completedDateText).first
            )
            supportByID[built.id] = entries.count
            return built
        }

        // Propagate nearest system backward/forward inside contiguous scroll blocks if missing.
        var lastKnownSys: String?
        for i in voted.indices {
            if let s = voted[i].systemName, !s.isEmpty {
                lastKnownSys = s
            } else if let lastKnownSys {
                voted[i].systemName = lastKnownSys
            }
        }
        var nextKnownSys: String?
        for i in voted.indices.reversed() {
            if let s = voted[i].systemName, !s.isEmpty {
                nextKnownSys = s
            } else if let nextKnownSys {
                voted[i].systemName = nextKnownSys
            }
        }

        // Repair isolated OCR number outliers (e.g. `05` sitting between `52` and `54`)
        // using scroll-order neighbors, instead of sorting out of scroll order.
        if voted.count >= 3 {
            for i in 1..<(voted.count - 1) {
                guard let cur = voted[i].number,
                      let prev = voted[i - 1].number,
                      let next = voted[i + 1].number else { continue }
                if prev < next && next - prev <= 4 && (cur <= prev || cur >= next) {
                    voted[i].number = (next - prev == 2) ? (prev + 1) : nil
                }
            }
        }

        voted = reconcileNumbering(voted, support: supportByID)
        var systems = voted.map(\.systemName)
        smoothSystemRuns(&systems)
        for i in voted.indices { voted[i].systemName = systems[i] }
        return voted
    }

    /// Module numbers are unique inside one QBank: drop weaker duplicates of the same number and
    /// low-confidence unnumbered rows that cannot fit between their numbered neighbours.
    private static func reconcileNumbering(
        _ entries: [ExtractedQBankEntry],
        support: [String: Int]
    ) -> [ExtractedQBankEntry] {
        func strength(_ e: ExtractedQBankEntry) -> (Int, Int, Int) {
            (support[e.id] ?? 1, e.schemaTopics.count, e.title.count)
        }
        var out = entries
        var removeIdx = Set<Int>()
        var byNumber: [Int: Int] = [:]
        for i in out.indices {
            guard let n = out[i].number else { continue }
            guard let j = byNumber[n] else { byNumber[n] = i; continue }
            let (keep, drop) = strength(out[i]) > strength(out[j]) ? (i, j) : (j, i)
            for t in out[drop].schemaTopics where !out[keep].schemaTopics.contains(t) {
                out[keep].schemaTopics.append(t)
            }
            if (out[keep].systemName ?? "").isEmpty { out[keep].systemName = out[drop].systemName }
            out[keep].isCompleted = out[keep].isCompleted || out[drop].isCompleted
            removeIdx.insert(drop)
            byNumber[n] = keep
        }
        for i in out.indices where out[i].number == nil && (support[out[i].id] ?? 1) <= 2 {
            let prev = out[..<i].reversed().enumerated().first { !removeIdx.contains(i - 1 - $0.offset) && $0.element.number != nil }?.element.number
            let next = out[(i + 1)...].first { $0.number != nil }?.number
            let noRoom = (prev != nil && next != nil && next! - prev! <= 1)
            let others = entries.enumerated().filter { $0.offset != i }.map(\.element)
            let key = SyllabusBuilder.normalizedTitleKey(out[i].title)
            let fragment = key.count >= 4 && others.contains {
                let k = SyllabusBuilder.normalizedTitleKey($0.title)
                return k.count >= key.count + 2 && k.contains(key)
            }
            if noRoom || fragment { removeIdx.insert(i) }
        }
        return out.enumerated().filter { !removeIdx.contains($0.offset) }.map(\.element)
    }

    /// System blocks are contiguous: relabel short runs sandwiched between two runs of the same system.
    public static func smoothSystemRuns(_ systems: inout [String?]) {
        guard systems.count >= 3 else { return }
        var changed = true
        var passes = 0
        while changed, passes < 4 {
            changed = false
            passes += 1
            var i = 0
            while i < systems.count {
                var j = i
                while j + 1 < systems.count, systems[j + 1] == systems[i] { j += 1 }
                let runLen = j - i + 1
                if i > 0, j + 1 < systems.count, runLen <= 3,
                   let a = systems[i - 1], let b = systems[j + 1],
                   a.lowercased() == b.lowercased(), systems[i]?.lowercased() != a.lowercased() {
                    for k in i...j { systems[k] = a }
                    changed = true
                }
                i = j + 1
            }
        }
    }

    // MARK: - Pasted / Exported Text & JSON Lists

    public static let aiFormatPrompt: String = """
Extract every QBank system header, module title, MCQ count, and Schema topic in exact app order using ONLY this Markdown format (no extra commentary):

# System Name

Module Title - 20 MCQs
- Schema Topic 1
- Schema Topic 2

Rules:
- Put each system or unit header on its own line starting with `# ` (for example `# General` or `# Endocrine System`).
- Put each QBank module on its own line as `Module Title - NN MCQs` using the exact question count shown.
- List every Schema topic under its module using `- Topic Name`. Omit the `N/M` fractions.
"""

    private static let bulletPrefixes = ["- ", "* ", "• ", "◦ ", "▪ ", "– ", "— "]

    private static func splitBulletLine(_ trimmed: String) -> String? {
        for prefix in bulletPrefixes where trimmed.hasPrefix(prefix) {
            return String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if trimmed.hasPrefix("-"), trimmed.dropFirst().first?.isLetter == true {
            return String(trimmed.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    private static func stripMarkdownEmphasis(_ text: String) -> String {
        text.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Parses structured Markdown (`# System`, `Module - NN MCQs`, `- Schema Topic`), plain lists,
    /// or JSON directly in order without running fuzzy OCR merging.
    public static func parseTextList(_ text: String) -> [ExtractedQBankEntry] {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else { return [] }
        if trimmedText.hasPrefix("{") || trimmedText.hasPrefix("[") {
            let jsonEntries = parseJSONList(trimmedText)
            if !jsonEntries.isEmpty {
                return jsonEntries
            }
        }

        let rawLines = trimmedText.components(separatedBy: .newlines)
        let hasMCQModuleLines = rawLines.contains { raw in
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, splitBulletLine(t) == nil else { return false }
            return parseMCQCounts(t) != nil
        }

        var results: [ExtractedQBankEntry] = []
        var system: String?
        var lastModuleHadExplicitMCQ = false

        for raw in rawLines {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if line == "---" || line == "***" || line == "===" { continue }

            let isIndented = raw.first == " " || raw.first == "\t"
            let bulletBody = splitBulletLine(line).map(stripMarkdownEmphasis)
            let candidateForHeading = stripMarkdownEmphasis(
                line.trimmingCharacters(in: CharacterSet(charactersIn: "#:").union(.whitespaces))
            )
            let headingLower = candidateForHeading.lowercased()
            if ["schema", "schema topics", "topics", "schema topic"].contains(headingLower),
               parseMCQCounts(line) == nil {
                continue
            }

            let countsInLine = parseMCQCounts(line)
            let looksLikeHeading = bulletBody == nil
                && countsInLine == nil
                && (line.hasPrefix("#")
                    || (line.hasSuffix(":") && line.split(whereSeparator: \.isWhitespace).count <= 6))
            if looksLikeHeading {
                let h = candidateForHeading
                if !h.isEmpty && !isNoiseSystemName(h) {
                    system = SyllabusBuilder.medicalTitleCase(h)
                }
                continue
            }

            if let body = bulletBody {
                let bodyCounts = parseMCQCounts(body)
                if !results.isEmpty,
                   bodyCounts == nil,
                   (isIndented || lastModuleHadExplicitMCQ || hasMCQModuleLines) {
                    let topic = cleanSchemaTopicRow(body)
                    let topicLower = topic.lowercased()
                    if topic.count >= 2,
                       !["schema", "new", "review", "solve", "solve now"].contains(topicLower),
                       !topicLower.contains("completed this module") {
                        let formattedTopic = SyllabusBuilder.medicalTitleCase(topic)
                        let key = SyllabusBuilder.normalise(formattedTopic)
                        if !key.isEmpty && !results[results.count - 1].schemaTopics.contains(where: { SyllabusBuilder.normalise($0) == key }) {
                            results[results.count - 1].schemaTopics.append(formattedTopic)
                        }
                    }
                    continue
                }
            }

            let rawModuleText = stripMarkdownEmphasis(bulletBody ?? line)
                .trimmingCharacters(in: CharacterSet(charactersIn: "#").union(.whitespaces))
            let counts = parseMCQCounts(rawModuleText)
            var cleaned = replaceRegex(Regex.pastedMCQ, in: rawModuleText, with: "")
            cleaned = replaceRegex(Regex.pastedMCQSuffix, in: cleaned, with: "")
                .trimmingCharacters(in: CharacterSet(charactersIn: "-–|·,").union(.whitespacesAndNewlines))

            var parsedNumber: Int?
            if let numMatch = firstCaptures(in: cleaned, regex: Regex.pastedNumber),
               let n = Int(numMatch[0]) {
                parsedNumber = n
                cleaned = numMatch[1].trimmingCharacters(in: .whitespaces)
            }

            let finalTitle = cleanTitle(cleaned)
            guard finalTitle.filter(\.isLetter).count >= 2,
                  !isNoiseTitle(finalTitle),
                  !isClippedOrDetailFragment(finalTitle) else { continue }

            results.append(
                ExtractedQBankEntry(
                    number: parsedNumber,
                    title: SyllabusBuilder.medicalTitleCase(finalTitle),
                    questionCount: counts?.total ?? 20,
                    solvedCount: counts?.solved,
                    systemName: system
                )
            )
            lastModuleHadExplicitMCQ = (counts != nil)
        }

        if !results.isEmpty && results.allSatisfy({ $0.number == nil }) {
            for idx in results.indices {
                results[idx].number = idx + 1
            }
        }
        return results
    }

    private static func parseJSONList(_ text: String) -> [ExtractedQBankEntry] {
        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) else {
            return []
        }

        func intValue(_ raw: Any?) -> Int? {
            if let n = raw as? Int { return n }
            if let n = raw as? NSNumber { return n.intValue }
            if let s = raw as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
            return nil
        }

        func boolValue(_ raw: Any?) -> Bool {
            if let b = raw as? Bool { return b }
            if let n = raw as? NSNumber { return n.boolValue }
            return false
        }

        func topicsArray(_ raw: Any?) -> [String] {
            guard let arr = raw as? [Any] else { return [] }
            var out: [String] = []
            var seen = Set<String>()
            for item in arr {
                guard let s = item as? String else { continue }
                let cleaned = SyllabusBuilder.medicalTitleCase(cleanSchemaTopicRow(s))
                let key = SyllabusBuilder.normalise(cleaned)
                if cleaned.count >= 2 && !key.isEmpty && seen.insert(key).inserted {
                    out.append(cleaned)
                }
            }
            return out
        }

        func parseModuleDict(_ dict: [String: Any], fallbackSystem: String?) -> ExtractedQBankEntry? {
            guard let rawTitle = (dict["title"] as? String) ?? (dict["name"] as? String) else { return nil }
            let title = cleanTitle(rawTitle)
            guard !title.isEmpty, title.filter(\.isLetter).count >= 2 else { return nil }

            let rawSys = (dict["system"] as? String) ?? (dict["systemName"] as? String) ?? fallbackSystem
            let sys = rawSys.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap {
                $0.isEmpty || isNoiseSystemName($0) ? nil : SyllabusBuilder.medicalTitleCase($0)
            }
            let mcqs = intValue(dict["mcqs"] ?? dict["questionCount"] ?? dict["questions"] ?? dict["count"]) ?? 20
            let solved = intValue(dict["solved"] ?? dict["solvedCount"])
            let number = intValue(dict["number"] ?? dict["index"])
            let completed = boolValue(dict["completed"] ?? dict["isCompleted"])
            let rawTopics = dict["schemaTopics"] ?? dict["schema"] ?? dict["topics"] ?? dict["schema_topics"]
            return ExtractedQBankEntry(
                number: number,
                title: SyllabusBuilder.medicalTitleCase(title),
                questionCount: max(1, mcqs),
                solvedCount: solved,
                systemName: sys,
                isCompleted: completed,
                schemaTopics: topicsArray(rawTopics)
            )
        }

        var entries: [ExtractedQBankEntry] = []

        func ingestArray(_ array: [Any], fallbackSystem: String?) {
            for element in array {
                guard let dict = element as? [String: Any] else { continue }
                if let subModules = (dict["modules"] as? [Any]) ?? (dict["qbankModules"] as? [Any]) {
                    let sys = (dict["system"] as? String) ?? (dict["name"] as? String) ?? fallbackSystem
                    ingestArray(subModules, fallbackSystem: sys)
                } else if let mod = parseModuleDict(dict, fallbackSystem: fallbackSystem) {
                    entries.append(mod)
                }
            }
        }

        if let arr = root as? [Any] {
            ingestArray(arr, fallbackSystem: nil)
        } else if let dict = root as? [String: Any] {
            let topSys = (dict["system"] as? String) ?? (dict["systemName"] as? String)
            if let systemsArr = dict["systems"] as? [Any] {
                ingestArray(systemsArr, fallbackSystem: topSys)
            } else if let modArr = (dict["modules"] as? [Any]) ?? (dict["qbankModules"] as? [Any]) {
                ingestArray(modArr, fallbackSystem: topSys)
            } else if let single = parseModuleDict(dict, fallbackSystem: topSys) {
                entries.append(single)
            }
        }

        if !entries.isEmpty && entries.allSatisfy({ $0.number == nil }) {
            for idx in entries.indices {
                entries[idx].number = idx + 1
            }
        }
        return entries
    }

    /// Exports `modules` into the exact structured Markdown format accepted by `parseTextList`.
    public static func exportMarkdown(for modules: [PlanQBankModule]) -> String {
        var lines: [String] = []
        var lastSystemKey: String?
        for mod in modules {
            let rawSys = mod.systemName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let formattedSys = rawSys.isEmpty ? nil : SyllabusBuilder.medicalTitleCase(rawSys)
            let sysKey = formattedSys.map(SyllabusBuilder.normalise)
            if let formattedSys, sysKey != lastSystemKey {
                if !lines.isEmpty { lines.append("") }
                lines.append("# \(formattedSys)")
                lines.append("")
                lastSystemKey = sysKey
            } else if !lines.isEmpty && !(mod.schemaTopics.isEmpty && lines.last?.hasPrefix("- ") != true) {
                lines.append("")
            }

            let title = SyllabusBuilder.medicalTitleCase(mod.title)
            let countText = mod.questionCount > 0 ? " - \(mod.questionCount) MCQs" : ""
            lines.append("\(title)\(countText)")
            for topic in mod.schemaTopics {
                let t = SyllabusBuilder.medicalTitleCase(topic)
                if !t.isEmpty {
                    lines.append("- \(t)")
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Exports `modules` grouped by contiguous system section as pretty-printed JSON.
    public static func exportJSON(for modules: [PlanQBankModule]) -> String {
        var sections: [(system: String, modules: [[String: Any]])] = []
        for mod in modules {
            let rawSys = mod.systemName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let sys = rawSys.isEmpty ? "General" : SyllabusBuilder.medicalTitleCase(rawSys)
            var modDict: [String: Any] = [
                "title": SyllabusBuilder.medicalTitleCase(mod.title),
                "mcqs": mod.questionCount,
                "schemaTopics": mod.schemaTopics.map(SyllabusBuilder.medicalTitleCase),
            ]
            if let num = mod.number {
                modDict["number"] = num
            }
            if let last = sections.last, SyllabusBuilder.normalise(last.system) == SyllabusBuilder.normalise(sys) {
                sections[sections.count - 1].modules.append(modDict)
            } else {
                sections.append((sys, [modDict]))
            }
        }
        let payload: [[String: Any]] = sections.map { ["system": $0.system, "modules": $0.modules] }
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]),
              let json = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return json
    }

    // MARK: - Marrow Schema Screen Extraction

    private static let knownSubjectLabels: Set<String> = [
        "medicine", "internal medicine", "general medicine",
        "surgery", "general surgery",
        "pediatrics", "paediatrics",
        "obstetrics & gynaecology", "obstetrics and gynaecology",
        "obstetrics & gynecology", "obstetrics and gynecology", "obg", "obgyn",
        "orthopaedics", "orthopedics", "ophthalmology", "ent",
        "dermatology", "psychiatry", "radiology", "anaesthesia", "anesthesia",
        "forensic medicine", "forensic medicine & toxicology", "fmt",
        "community medicine", "preventive & social medicine", "preventive and social medicine", "psm",
        "biochemistry", "anatomy", "physiology", "pathology", "pharmacology", "microbiology",
    ]

    /// Extracts module title, completion status, MCQ count, and Schema topics from a Marrow
    /// QBank module detail screenshot or screen-recording frame (see Marrow Schema screen).
    /// Pass `activeModuleTitle` when continuing a long scrolled Schema page inside a video.
    public static func extractSchema(
        from lines: [LectureOCRLine],
        activeModuleTitle: String? = nil,
        knownSubjectName: String? = nil
    ) -> ExtractedQBankSchema? {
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
            .filter { !$0.text.isEmpty && $0.minY >= 0.032 && $0.maxY <= 0.96 }
            .sorted { a, b in
                if abs(a.midY - b.midY) > 0.012 { return a.midY < b.midY }
                return a.minX < b.minX
            }

        guard !cleaned.isEmpty, classifyScreen(from: cleaned) == .schemaDetail else { return nil }

        // Merge horizontal pieces per visual row with a bounded column gap (wider only for trailing `3/5 >` badges).
        var rows: [Row] = []
        for line in cleaned {
            let isFractionBadge = matchesRegex(Regex.schemaFractionOnly, in: line.text)
            let maxGap = isFractionBadge ? 0.55 : 0.14
            if let last = rows.last,
               abs(last.midY - line.midY) < 0.014,
               line.minX >= last.minX - 0.02,
               (line.minX - last.maxX) < maxGap {
                rows[rows.count - 1].text += " " + line.text
                rows[rows.count - 1].minX = min(last.minX, line.minX)
                rows[rows.count - 1].minY = min(last.minY, line.minY)
                rows[rows.count - 1].maxX = max(last.maxX, line.maxX)
                rows[rows.count - 1].maxY = max(last.maxY, line.maxY)
            } else {
                rows.append(Row(text: line.text, minX: line.minX, minY: line.minY, maxX: line.maxX, maxY: line.maxY))
            }
        }

        let schemaHeaderIdx = rows.firstIndex { row in
            let lower = row.text.lowercased()
            return lower == "schema"
                || lower.hasPrefix("schema new")
                || lower.hasPrefix("schema ")
                || lower.contains("schema is a collection")
                || lower.contains("following schema topics")
        }

        if let sIdx = schemaHeaderIdx, rows[sIdx].minX > 0.36 {
            return nil
        }

        let navTitle = rows.first { $0.minY < 0.105 && $0.minX > 0.20 && $0.maxX < 0.85 }?.text

        guard schemaHeaderIdx != nil || activeModuleTitle != nil else {
            return nil
        }

        // Identify MCQ summary row and completion status.
        var questionCount: Int?
        var isCompleted = false
        var subjectName: String?
        var bodyModuleTitle: String?

        for row in rows {
            let lower = row.text.lowercased()
            if lower.contains("completed this module") || lower == "all completed" || lower.hasSuffix(" review") || lower == "review" {
                isCompleted = true
            }
            if let mcq = parseMCQCounts(row.text), questionCount == nil {
                questionCount = mcq.total
            }
        }

        // Look between nav bar and Schema header for subject label + module title
        // without misclassifying multi-word subjects as modules or single-word modules as subjects.
        let summaryLimitY = schemaHeaderIdx.map { rows[$0].minY } ?? 0.50
        let preSchemaRows = rows.filter { $0.minY >= 0.10 && $0.minY < summaryLimitY }
        let knownSubjNorm = knownSubjectName.map(SyllabusBuilder.normalise)
        for r in preSchemaRows {
            let lower = r.text.lowercased()
            if parseMCQCounts(r.text) != nil
                || lower.contains("completed")
                || lower.contains("bookmark")
                || lower == "solve"
                || lower == "solve now"
                || lower == "review"
                || lower.contains("this module covers")
                || isStatusPillText(lower)
                || hasBadgeToken(lower)
                || r.text.count > 90 {
                continue
            }
            let rNorm = SyllabusBuilder.normalise(r.text)
            let isSubjectLabel = (knownSubjNorm != nil && !knownSubjNorm!.isEmpty && rNorm == knownSubjNorm)
                || knownSubjectLabels.contains(lower)
            if isSubjectLabel && subjectName == nil {
                subjectName = SyllabusBuilder.medicalTitleCase(r.text)
            } else if bodyModuleTitle == nil && r.text.filter(\.isLetter).count >= 3 {
                bodyModuleTitle = cleanTitle(r.text)
            }
        }

        // Prefer activeModuleTitle over AssistiveTouch-occluded navTitle on scrolled continuations (`schemaHeaderIdx == nil`).
        let titleCandidates: [String?] = schemaHeaderIdx == nil
            ? [bodyModuleTitle, activeModuleTitle, navTitle]
            : [bodyModuleTitle, navTitle, activeModuleTitle]

        let resolvedTitle = titleCandidates
            .compactMap { $0 }
            .map { cleanTitle($0) }
            .first {
                $0.count >= 3 && !isNoiseTitle($0) && !isClippedOrDetailFragment($0)
                    && $0.lowercased() != "schema" && !isRawClippedTitle($0) && isPredominantlyLatin($0)
                    && isPlausibleModuleTitle($0)
            }
        guard let moduleTitle = resolvedTitle else { return nil }

        // Find where the Schema topic list begins & ends.
        var startIdx = 0
        if let sIdx = schemaHeaderIdx {
            startIdx = sIdx + 1
            while startIdx < rows.count {
                let lower = rows[startIdx].text.lowercased()
                if lower.contains("schema is a collection")
                    || lower.contains("following schema topics")
                    || lower.contains("repeatedly asked")
                    || lower == "new" {
                    startIdx += 1
                    continue
                }
                break
            }
        } else {
            // Continuation frame after scrolling down inside a Schema page: skip nav bar.
            startIdx = rows.firstIndex(where: { $0.minY >= 0.105 }) ?? rows.count
        }

        var topics: [String] = []
        var seen = Set<String>()
        for idx in startIdx..<rows.count {
            let text = rows[idx].text.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = text.lowercased()
            if lower.hasPrefix("you solved") || lower.hasPrefix("you performed") || lower == "start" {
                break
            }
            let cleanedTopic = cleanSchemaTopicRow(text)
            guard cleanedTopic.count >= 3, !isSchemaChrome(cleanedTopic), isPredominantlyLatin(cleanedTopic),
                  !isStatusPillText(cleanedTopic.lowercased()) else { continue }
            let formatted = SyllabusBuilder.medicalTitleCase(cleanedTopic)
            if seen.insert(SyllabusBuilder.normalise(formatted)).inserted {
                topics.append(formatted)
            }
        }

        guard !topics.isEmpty else { return nil }

        return ExtractedQBankSchema(
            moduleTitle: SyllabusBuilder.medicalTitleCase(moduleTitle),
            subjectName: subjectName,
            questionCount: questionCount,
            isCompleted: isCompleted,
            schemaTopics: topics
        )
    }

    public static func mergeSchemas(_ frames: [ExtractedQBankSchema]) -> [ExtractedQBankSchema] {
        var ordered: [ExtractedQBankSchema] = []
        var orderedKeys: [String] = []
        for frame in frames {
            let key = SyllabusBuilder.normalizedTitleKey(frame.moduleTitle)
            guard !key.isEmpty else { continue }
            if let idx = ordered.indices.first(where: {
                orderedKeys[$0] == key || titleSimilarity(ordered[$0].moduleTitle, frame.moduleTitle) >= 0.82
            }) {
                if frame.moduleTitle.count > ordered[idx].moduleTitle.count {
                    ordered[idx].moduleTitle = frame.moduleTitle
                    orderedKeys[idx] = SyllabusBuilder.normalizedTitleKey(frame.moduleTitle)
                }
                if ordered[idx].subjectName == nil { ordered[idx].subjectName = frame.subjectName }
                if ordered[idx].questionCount == nil { ordered[idx].questionCount = frame.questionCount }
                if frame.isCompleted { ordered[idx].isCompleted = true }
                var seen = Set(ordered[idx].schemaTopics.map(SyllabusBuilder.normalise))
                for t in frame.schemaTopics where seen.insert(SyllabusBuilder.normalise(t)).inserted {
                    ordered[idx].schemaTopics.append(t)
                }
            } else {
                ordered.append(frame)
                orderedKeys.append(key)
            }
        }
        return ordered
    }

    private static let genericSchemaSegments: Set<String> = [
        "general", "infections", "infection", "disorders", "disorder", "diseases",
        "disease", "hormones", "hormone", "structure and classification",
        "receptors mechanism of action", "receptors & mechanism of action",
        "clinical features", "clinical features and management", "clinical features & management",
        "clinical features and diagnosis", "clinical features & diagnosis",
        "clinical features, diagnosis and management", "clinical features, diagnosis & management",
        "diagnosis and management", "diagnosis & management",
        "pathophysiology and clinical features", "pathophysiology & clinical features",
        "risk factors and pathophysiology", "risk factors & pathophysiology",
        "epidemiology and clinical features", "epidemiology & clinical features",
        "classification, markers & histopathology", "classification, markers and histopathology",
        "prevention, management & complications", "prevention, management and complications",
        "types, clinical features and management", "complications and their management",
        "complications and management", "complications and treatment",
        "presentation and diagnosis", "risk assessment and prevention",
        "prophylaxis & management", "prophylaxis and management",
        "pathophysiology and classification", "pathophysiology & stages",
        "etiology, clinical features & workup", "extraintestinal manifestations",
        "articular manifestations", "extra articular manifestations",
        "management/dmards", "defining illnesses and opportunistic infections",
        "adverse effects & toxicity", "moa & uses", "moa and uses",
        "their management", "related disorders", "tests of liver function",
        "treatment guidelines", "uses", "toxicity", "deficiency", "miscellaneous",
        "management", "treatment", "diagnosis", "complications",
        "introduction", "overview", "classification", "pathophysiology",
        "etiology", "aetiology", "investigations", "prognosis", "prevention",
        "epidemiology", "histopathology", "markers", "pharmacology",
        "mechanism of action", "side effects", "adverse effects",
        "clinical presentation", "evaluation", "approach", "syndromes", "syndrome",
        "acute", "chronic", "primary", "secondary", "benign", "malignant", "idiopathic",
        "causes", "features", "types", "type", "prophylaxis", "pathology",
    ]

    /// Single overly-broad modifiers or anatomical words that must never be issued alone as Anki queries.
    private static let broadStandaloneTerms: Set<String> = [
        "respiratory", "metabolic", "renal", "cardiac", "cardiovascular", "pulmonary",
        "vascular", "systemic", "clinical", "neurological", "endocrine", "gastrointestinal",
        "hepatic", "hematologic", "hematological", "infectious", "autoimmune", "congenital",
        "acquired", "hereditary", "idiopathic", "inflammatory", "malignant", "benign",
        "upper", "lower", "anterior", "posterior", "central", "peripheral", "left", "right",
        "analysis", "workup", "stages", "stage", "score", "scores", "criteria", "guidelines",
        "drugs", "therapy", "endogenous", "exogenous", "basics", "principles", "staging",
        "presentation", "nutritional", "non-nutritional", "massive", "other", "others",
        "physiological", "movement", "blood",
    ]

    private static let trailingMetaSuffixes: [String] = [
        " analysis", " workup", " evaluation", " overview", " staging",
        " guidelines", " criteria", " score", " scores", " toxicity",
        " deficiency", " management", " complications", " treatment", " diagnosis",
        " disorders", " disorder", " diseases", " disease",
    ]

    /// Splits a Schema topic such as `"Arginine Vasopressin / AVP / Antidiuretic Hormone / ADH"`,
    /// `"Acidosis: Metabolic & Respiratory"`, or `"1. WPW Syndrome, AVRT & AVNRT - Clinical Features & Management"`
    /// into clean Anki search phrases while blocking bare broad words like `"Respiratory"`.
    public static func schemaSearchTerms(from topic: String) -> [String] {
        var terms: [String] = []
        var seen = Set<String>()

        var cleanedTopic = SyllabusBuilder.stripLeadingNumber(topic)
            .trimmingCharacters(in: CharacterSet(charactersIn: "•-–—").union(.whitespacesAndNewlines))
        cleanedTopic = replaceRegex(Regex.schemaFractionSuffix, in: cleanedTopic, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedTopic.isEmpty else { return [] }

        // First split on structural separators (`/`, ` - `, ` – `, ` — `) so full compound
        // boilerplate phrases like "Clinical Features & Management" drop as a unit.
        let structuralParts = cleanedTopic
            .components(separatedBy: "/")
            .flatMap { $0.components(separatedBy: " - ") }
            .flatMap { $0.components(separatedBy: " – ") }
            .flatMap { $0.components(separatedBy: " — ") }

        func addCandidate(_ raw: String, allowDerived: Bool = true) {
            let collapsed = raw
                .split(whereSeparator: \.isWhitespace)
                .joined(separator: " ")
                .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
            let norm = collapsed.lowercased()
            let letterCount = collapsed.filter(\.isLetter).count
            guard collapsed.count >= 3,
                  letterCount >= 3,
                  !genericSchemaSegments.contains(norm),
                  !broadStandaloneTerms.contains(norm) else { return }
            if seen.insert(norm).inserted {
                terms.append(collapsed)
            }
            guard allowDerived else { return }

            for suffix in trailingMetaSuffixes where norm.hasSuffix(suffix) {
                let stem = String(collapsed.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if stem.filter(\.isLetter).count >= 3 {
                    addCandidate(stem, allowDerived: false)
                }
            }
            if norm.hasPrefix("physiological ") {
                let core = String(collapsed.dropFirst("physiological ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if core.filter(\.isLetter).count >= 5 {
                    addCandidate(core, allowDerived: false)
                }
            }
        }

        for rawPart in structuralParts {
            let partNorm = rawPart
                .split(whereSeparator: \.isWhitespace)
                .joined(separator: " ")
                .lowercased()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !partNorm.isEmpty, !genericSchemaSegments.contains(partNorm) else { continue }

            // Extract parenthetical acronyms/synonyms before stripping parens (e.g. `(MALT)`, `(SIADH)`).
            for inner in allCaptures(in: rawPart, regex: Regex.parenthetical) {
                let trimmedInner = inner.trimmingCharacters(in: .whitespacesAndNewlines)
                let letters = trimmedInner.filter(\.isLetter)
                if letters.count >= 3 || (letters.count >= 2 && letters.allSatisfy(\.isUppercase)) {
                    addCandidate(trimmedInner)
                }
            }

            let withoutParens = replaceRegex(Regex.parenthetical, in: rawPart, with: " ")

            // Handle `<Head>: <Mod1> & <Mod2>` patterns (e.g. `"Acidosis: Metabolic & Respiratory"`
            // -> `"Metabolic Acidosis"`, `"Respiratory Acidosis"`, `"Acidosis"`).
            if let colonIdx = withoutParens.firstIndex(of: ":") {
                let head = withoutParens[..<colonIdx]
                    .split(whereSeparator: \.isWhitespace)
                    .joined(separator: " ")
                    .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
                let tail = String(withoutParens[withoutParens.index(after: colonIdx)...])
                addCandidate(head)
                let headWordCount = head.split(whereSeparator: \.isWhitespace).count

                let tailMods = tail
                    .components(separatedBy: ",")
                    .flatMap { $0.components(separatedBy: " & ") }
                    .flatMap { $0.components(separatedBy: " and ") }
                for rawMod in tailMods {
                    let mod = rawMod
                        .split(whereSeparator: \.isWhitespace)
                        .joined(separator: " ")
                        .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
                    let modLower = mod.lowercased()
                    guard !mod.isEmpty, !genericSchemaSegments.contains(modLower) else { continue }
                    let modWords = mod.split(whereSeparator: \.isWhitespace)
                    if !head.isEmpty, headWordCount <= 3, modWords.count <= 2,
                       broadStandaloneTerms.contains(modLower) || modWords.count == 1 {
                        addCandidate("\(mod) \(head)", allowDerived: false)
                    } else {
                        addCandidate(mod)
                    }
                }
                continue
            }

            let subParts = withoutParens
                .components(separatedBy: ",")
                .flatMap { $0.components(separatedBy: " & ") }
                .flatMap { $0.components(separatedBy: " and ") }

            for sub in subParts {
                addCandidate(sub)
            }
        }

        return terms
    }

    /// Groups extracted search terms per Schema topic index so multi-alias topics vote once per chapter.
    public static func schemaTermGroups(from topics: [String]) -> [(topicIndex: Int, terms: [String])] {
        var groups: [(topicIndex: Int, terms: [String])] = []
        for (idx, topic) in topics.enumerated() {
            let terms = schemaSearchTerms(from: topic)
            if !terms.isEmpty {
                groups.append((idx, terms))
            }
        }
        return groups
    }

    private static let systemTitleStopWords: Set<String> = [
        "system", "medicine", "disorders", "disorder", "diseases", "disease",
        "regulation", "general", "conditions", "principles", "basics",
    ]

    /// Computes lexical overlap between a QBank module's title + Schema topics and each
    /// lecture chapter name in `subject`. Single isolated Schema topics cannot clear the
    /// threshold alone; multi-topic agreement + system-title alignment rank the true system highest.
    public static func scoreSchemaAgainstChapterTitles(
        moduleTitle: String,
        schemaTopics: [String],
        in subject: PlanSubject,
        preferredSystemID: String?
    ) -> [String: Double] {
        let titleTokens = meaningfulTokens(moduleTitle).subtracting(["disorder", "disease", "system"])
        let topicTokenSets = schemaTopics.prefix(20)
            .map { meaningfulTokens($0).subtracting(["disorder", "disease", "system"]) }
            .filter { !$0.isEmpty }
        guard !titleTokens.isEmpty || !topicTokenSets.isEmpty else { return [:] }

        let titleNorm = SyllabusBuilder.normalizedTitleKey(moduleTitle)
        var scores: [String: Double] = [:]

        for system in subject.systems {
            let sameSys = (system.id == preferredSystemID)
            let sysTokens = meaningfulTokens(system.name).subtracting(systemTitleStopWords)
            let sysShared = titleTokens.intersection(sysTokens)
            let strongSystemMatch = !sysTokens.isEmpty && (
                sysShared.count >= 2 || (sysShared.count == 1 && sysTokens.count == 1)
            )
            let sysTitleBoost = strongSystemMatch ? 0.45 : 0.0

            for chapter in system.chapters {
                let cTokens = meaningfulTokens(chapter.name).subtracting(["disorder", "disease", "system"])
                guard !cTokens.isEmpty else { continue }

                let titleInter = titleTokens.intersection(cTokens).count
                let titleRecall = titleTokens.isEmpty
                    ? 0.0
                    : Double(titleInter) / Double(max(1, min(titleTokens.count, cTokens.count)))
                let exact = SyllabusBuilder.normalizedTitleKey(chapter.name) == titleNorm ? 0.45 : 0.0

                var topicHits = 0
                for tTokens in topicTokenSets {
                    let inter = tTokens.intersection(cTokens).count
                    guard inter > 0 else { continue }
                    let ratio = Double(inter) / Double(min(tTokens.count, cTokens.count))
                    if inter >= 2 || ratio >= 0.5 {
                        topicHits += 1
                    }
                }
                let topicScore = topicHits == 1 ? 0.28 : min(1.0, Double(topicHits) * 0.28)
                guard titleRecall > 0 || exact > 0 || topicHits > 0 || strongSystemMatch else { continue }

                let sysBonus = sameSys ? 0.18 : 0.0
                let score = titleRecall * 0.85 + exact + topicScore + sysTitleBoost + sysBonus
                if score >= 0.35 {
                    scores[chapter.id] = score
                }
            }
        }
        return scores
    }

    // MARK: - QBank Deduplication & Cleanup

    /// Counts how many duplicate QBank module groups exist within `subject`
    /// (fuzzy title match or identical module number inside the same system).
    public static func duplicateModuleGroupCount(in subject: PlanSubject) -> Int {
        guard subject.qbankModules.count >= 2 else { return 0 }
        let clusters = buildModuleClusters(subject.qbankModules)
        return clusters.filter { $0.count > 1 }.count
    }

    /// Counts suspicious / corrupted OCR rows (e.g. `< 3`-letter titles like `"N"`,
    /// truncated `"- Clinical Features..."`, thumbnail leaks like `"A Pro"`, or `"00 Urine..."`).
    public static func suspiciousModuleCount(in subject: PlanSubject) -> Int {
        subject.qbankModules.filter { mod in
            !isPlausibleModuleTitle(mod.title)
                || isClippedOrDetailFragment(mod.title)
                || mod.title.trimmingCharacters(in: .whitespaces).hasPrefix("-")
                || mod.title.trimmingCharacters(in: .whitespaces).hasPrefix("°")
                || isNoiseSystemName(mod.systemName ?? "")
                || !isPredominantlyLatin(mod.title)
                || isClippedTitleFragment(mod.title)
                || isMidWordFragment(mod, of: subject.qbankModules)
        }.count
    }

    /// Merges duplicate QBank modules cleanly (fuzzy title matching or same `(system, number)`),
    /// removes orphan `< 3`-letter noise rows, applies Medical Title Case, and maps `systemID`s.
    public static func deduplicateModules(
        in subject: PlanSubject,
        progress: inout PlanProgress
    ) -> (subject: PlanSubject, mergedCount: Int) {
        var copy = subject
        let rawModules = copy.qbankModules
        guard !rawModules.isEmpty else { return (copy, 0) }

        var removedNoise = 0
        var valid: [PlanQBankModule] = []
        var rejected: [PlanQBankModule] = []
        for mod in rawModules {
            if isPlausibleModuleTitle(mod.title) && !isClippedOrDetailFragment(mod.title) {
                valid.append(mod)
            } else {
                rejected.append(mod)
            }
        }
        // Left-clipped fragments that still look like words ("Yperte" of "Hypertension").
        let allTitles = valid
        valid.removeAll { mod in
            guard isMidWordFragment(mod, of: allTitles) else { return false }
            rejected.append(mod)
            return true
        }
        // Clipped fragments ("Yperte", "Uillain-") donate their schema to the full module they belong to.
        for frag in rejected {
            removedNoise += 1
            let fragKey = SyllabusBuilder.normalizedTitleKey(frag.title.trimmingCharacters(in: CharacterSet(charactersIn: "-–— /&(")))
            if fragKey.count >= 4, isPredominantlyLatin(frag.title), !frag.schemaTopics.isEmpty,
               let target = valid.indices.first(where: { i in
                   let k = SyllabusBuilder.normalizedTitleKey(valid[i].title)
                   let qOK = frag.questionCount == 0 || valid[i].questionCount == 0 || frag.questionCount == valid[i].questionCount
                   return qOK && k.count >= fragKey.count + 2 && k.contains(fragKey)
               }) {
                var seen = Set(valid[target].schemaTopics.map(SyllabusBuilder.normalise))
                for t in frag.schemaTopics where seen.insert(SyllabusBuilder.normalise(t)).inserted {
                    valid[target].schemaTopics.append(t)
                }
                for l in frag.linkedChapterIDs where !valid[target].linkedChapterIDs.contains(l) {
                    valid[target].linkedChapterIDs.append(l)
                }
            }
            progress[qbankModule: frag.id] = QBankModuleProgress(updatedAt: .distantPast)
        }
        // Strip badge-chrome system names ("Vil Pro") and backfill from the nearest numbered neighbour.
        var clearedSystem = Set<Int>()
        for i in valid.indices where isNoiseSystemName(valid[i].systemName ?? "") {
            valid[i].systemName = nil
            valid[i].systemID = nil
            clearedSystem.insert(i)
        }
        for i in clearedSystem.sorted() {
            let before = (0..<i).reversed().first { !(valid[$0].systemName ?? "").isEmpty }
            if let b = before { valid[i].systemName = valid[b].systemName; valid[i].systemID = valid[b].systemID }
        }

        let clusters = buildModuleClusters(valid)
        var mergedCount = removedNoise
        var cleaned: [PlanQBankModule] = []

        for group in clusters {
            if group.count > 1 { mergedCount += group.count - 1 }
            // Keep the one already completed, or with longest clean non-truncated title.
            let sorted = group.sorted { a, b in
                let doneA = progress[qbankModule: a.id].isDone
                let doneB = progress[qbankModule: b.id].isDone
                if doneA != doneB { return doneA }
                let truncA = a.title.trimmingCharacters(in: .whitespaces).hasPrefix("-")
                let truncB = b.title.trimmingCharacters(in: .whitespaces).hasPrefix("-")
                if truncA != truncB { return !truncA }
                return a.title.count > b.title.count
            }
            var keeper = sorted[0]
            if let bestTitle = chooseConsensusTitle(group.map(\.title)), isPlausibleModuleTitle(bestTitle) {
                keeper.title = SyllabusBuilder.medicalTitleCase(bestTitle)
            } else {
                keeper.title = SyllabusBuilder.medicalTitleCase(keeper.title)
            }

            var keeperProg = progress[qbankModule: keeper.id]
            var links = keeper.linkedChapterIDs
            var seenLinks = Set(links)
            var schema = keeper.schemaTopics
            var seenSchema = Set(schema.map(SyllabusBuilder.normalise))

            for dup in sorted.dropFirst() {
                if keeper.number == nil, let num = dup.number { keeper.number = num }
                if keeper.questionCount == 0, dup.questionCount > 0 { keeper.questionCount = dup.questionCount }
                if (keeper.systemName ?? "").isEmpty || keeper.systemName?.lowercased() == "modules",
                   let sys = dup.systemName, !sys.isEmpty, sys.lowercased() != "modules" {
                    keeper.systemName = sys
                }
                for l in dup.linkedChapterIDs where seenLinks.insert(l).inserted { links.append(l) }
                for s in dup.schemaTopics where seenSchema.insert(SyllabusBuilder.normalise(s)).inserted { schema.append(s) }

                let dp = progress[qbankModule: dup.id]
                if keeperProg.completedAt == nil, let c = dp.completedAt { keeperProg.completedAt = c }
                if keeperProg.result == nil, let r = dp.result { keeperProg.result = r }
                keeperProg.updatedAt = max(keeperProg.updatedAt, dp.updatedAt)
                progress[qbankModule: dup.id] = QBankModuleProgress(updatedAt: .distantPast)
            }

            keeper.linkedChapterIDs = links
            keeper.schemaTopics = schema.map(SyllabusBuilder.medicalTitleCase)
            if let sysName = keeper.systemName {
                keeper.systemName = SyllabusBuilder.medicalTitleCase(sysName)
            }
            if keeper.systemID == nil {
                keeper.systemID = copy.resolvedSystemID(for: keeper)
            }
            progress[qbankModule: keeper.id] = keeperProg
            cleaned.append(keeper)
        }

        var sys = cleaned.map(\.systemName)
        smoothSystemRuns(&sys)
        for i in cleaned.indices where sys[i] != cleaned[i].systemName {
            cleaned[i].systemName = sys[i]
            cleaned[i].systemID = nil
            cleaned[i].systemID = copy.resolvedSystemID(for: cleaned[i])
        }
        // Module numbers are unique: collapse leftovers sharing a number (keep done / richest / longest title).
        var bestForNumber: [Int: Int] = [:]
        var dropIdx = Set<Int>()
        for i in cleaned.indices {
            guard let n = cleaned[i].number else { continue }
            guard let j = bestForNumber[n] else { bestForNumber[n] = i; continue }
            func score(_ m: PlanQBankModule) -> (Int, Int, Int) {
                (progress[qbankModule: m.id].isDone ? 1 : 0, m.schemaTopics.count, m.title.count)
            }
            let (keep, drop) = score(cleaned[i]) > score(cleaned[j]) ? (i, j) : (j, i)
            for t in cleaned[drop].schemaTopics where !cleaned[keep].schemaTopics.contains(t) {
                cleaned[keep].schemaTopics.append(t)
            }
            for l in cleaned[drop].linkedChapterIDs where !cleaned[keep].linkedChapterIDs.contains(l) {
                cleaned[keep].linkedChapterIDs.append(l)
            }
            progress[qbankModule: cleaned[drop].id] = QBankModuleProgress(updatedAt: .distantPast)
            dropIdx.insert(drop)
            bestForNumber[n] = keep
            mergedCount += 1
        }
        if !dropIdx.isEmpty {
            cleaned = cleaned.enumerated().filter { !dropIdx.contains($0.offset) }.map(\.element)
        }

        copy.qbankModules = cleaned
        return (copy, mergedCount)
    }

    private static func buildModuleClusters(_ modules: [PlanQBankModule]) -> [[PlanQBankModule]] {
        let precomputed = modules.map {
            ModuleKey(number: $0.number, title: $0.title, questionCount: $0.questionCount, systemName: $0.systemName)
        }
        var clusters: [[Int]] = []
        var clusterKeys: [[ModuleKey]] = []

        for idx in modules.indices {
            let key = precomputed[idx]
            if let cIdx = matchingClusterIndex(for: key, in: clusterKeys) {
                clusters[cIdx].append(idx)
                clusterKeys[cIdx].append(key)
            } else {
                clusters.append([idx])
                clusterKeys.append([key])
            }
        }
        return clusters.map { indices in indices.map { modules[$0] } }
    }

    // MARK: - Lecture auto-linking

    private static let linkStopWords: Set<String> = [
        "of", "and", "the", "in", "to", "for", "with", "on", "a", "an",
        "part", "video", "qbank", "module", "disorders", "principles", "general",
        "clinical", "features", "management", "overview", "introduction",
    ]

    /// Suggests matching lecture chapters for a QBank module only when there is strong
    /// overlap, prioritizing the mapped system so unrelated modules stay unlinked rather
    /// than linking noisily.
    public static func suggestLectureLinks(
        for entry: ExtractedQBankEntry,
        in subject: PlanSubject,
        limit: Int = 2
    ) -> [String] {
        let qTokens = meaningfulTokens(entry.title)
        guard !qTokens.isEmpty else { return [] }
        let matchedSystemID = SyllabusBuilder.matchSystemID(
            forModuleTitle: entry.title,
            qbankSystemName: entry.systemName,
            in: subject
        )
        let entrySys = entry.systemName.map(SyllabusBuilder.normalise) ?? ""

        var scored: [(id: String, score: Double)] = []
        for system in subject.systems {
            let sysNorm = SyllabusBuilder.normalise(system.name)
            let sameSys = (system.id == matchedSystemID)
                || (!entrySys.isEmpty && (sysNorm.contains(entrySys) || entrySys.contains(sysNorm)))
            for chapter in system.chapters {
                let cTokens = meaningfulTokens(chapter.name)
                guard !cTokens.isEmpty else { continue }
                let inter = qTokens.intersection(cTokens).count
                guard inter > 0 else { continue }
                let dice = (2.0 * Double(inter)) / Double(qTokens.count + cTokens.count)
                let exactBonus = (SyllabusBuilder.normalizedTitleKey(chapter.name) == SyllabusBuilder.normalizedTitleKey(entry.title)) ? 0.35 : 0.0
                let total = dice + exactBonus + (sameSys ? 0.10 : 0.0)
                if total >= 0.60 {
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

    // MARK: - Fuzzy matching & Consensus helpers

    private static func matchingClusterIndex(
        for key: ModuleKey,
        in clusters: [[ModuleKey]]
    ) -> Int? {
        for (idx, group) in clusters.enumerated() {
            for existing in group {
                if keysMatch(existing, key) {
                    return idx
                }
            }
        }
        return nil
    }

    private static func keysMatch(_ a: ModuleKey, _ b: ModuleKey) -> Bool {
        let keyA = a.normKey
        let keyB = b.normKey
        guard !keyA.isEmpty, !keyB.isEmpty else { return false }

        if keyA == keyB { return true }

        // Same module number with compatible count/title (handles split titles & 1-word typos)
        if let nA = a.number, let nB = b.number, nA == nB {
            let countsCompatible = a.questionCount == 0 || b.questionCount == 0 || abs(a.questionCount - b.questionCount) <= 1
            if countsCompatible {
                if diceSimilarity(a, b) >= 0.45 { return true }
                if keyA.count >= 6 && keyB.count >= 6 && (keyA.contains(keyB) || keyB.contains(keyA)) { return true }
            }
        }

        // Clipped prefix of complete title with compatible count (e.g. "General Principles of Enc" vs "...Endocrinology")
        if min(keyA.count, keyB.count) >= 10 && (keyA.hasPrefix(keyB) || keyB.hasPrefix(keyA)) {
            if a.questionCount == 0 || b.questionCount == 0 || abs(a.questionCount - b.questionCount) <= 1 {
                return true
            }
        }

        // High fuzzy title match regardless of missing number
        if diceSimilarity(a, b) >= 0.80 {
            if a.questionCount == 0 || b.questionCount == 0 || abs(a.questionCount - b.questionCount) <= 2 {
                return true
            }
        }

        // Containment of full multi-word title (e.g. missing prefix "Posterior Pituitary - ADH, ")
        if min(keyA.count, keyB.count) >= 12 && (keyA.contains(keyB) || keyB.contains(keyA)) {
            if a.questionCount == b.questionCount || a.questionCount == 0 || b.questionCount == 0 {
                return true
            }
        }
        return false
    }

    private static func makeBigrams(_ key: String) -> ([String: Int], Int) {
        let chars = Array(key)
        guard chars.count >= 2 else { return ([:], 0) }
        var counts: [String: Int] = [:]
        counts.reserveCapacity(chars.count)
        let total = chars.count - 1
        for i in 0..<total {
            let g = String([chars[i], chars[i + 1]])
            counts[g, default: 0] += 1
        }
        return (counts, total)
    }

    private static func diceSimilarity(_ a: ModuleKey, _ b: ModuleKey) -> Double {
        if a.normKey == b.normKey && !a.normKey.isEmpty { return 1.0 }
        let total = a.bigramCount + b.bigramCount
        guard a.bigramCount > 0, b.bigramCount > 0, total > 0 else {
            return a.normKey == b.normKey ? 1.0 : 0.0
        }
        let smaller = a.bigrams.count <= b.bigrams.count ? a.bigrams : b.bigrams
        let larger = a.bigrams.count <= b.bigrams.count ? b.bigrams : a.bigrams
        var overlap = 0
        for (g, ca) in smaller {
            if let cb = larger[g] {
                overlap += min(ca, cb)
            }
        }
        return (2.0 * Double(overlap)) / Double(total)
    }

    /// Character bigram Dice similarity on normalized title keys (`0...1`).
    public static func titleSimilarity(_ a: String, _ b: String) -> Double {
        let ka = SyllabusBuilder.normalizedTitleKey(a)
        let kb = SyllabusBuilder.normalizedTitleKey(b)
        if ka == kb && !ka.isEmpty { return 1.0 }
        guard ka.count >= 2, kb.count >= 2 else { return ka == kb ? 1.0 : 0.0 }
        let (bA, nA) = makeBigrams(ka)
        let (bB, nB) = makeBigrams(kb)
        var overlap = 0
        for (g, ca) in bA {
            if let cb = bB[g] { overlap += min(ca, cb) }
        }
        return (2.0 * Double(overlap)) / Double(nA + nB)
    }

    private static func chooseConsensusTitle(_ titles: [String]) -> String? {
        let cleaned = titles.map { cleanTitle($0) }.filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return nil }
        var freq: [String: Int] = [:]
        var bestByKey: [String: String] = [:]
        for t in cleaned {
            let k = SyllabusBuilder.normalizedTitleKey(t)
            freq[k, default: 0] += 1
            if let cur = bestByKey[k] {
                if !t.hasPrefix("-") && (cur.hasPrefix("-") || t.count > cur.count) {
                    bestByKey[k] = t
                }
            } else {
                bestByKey[k] = t
            }
        }
        let ranked = bestByKey.values.sorted { a, b in
            let ka = SyllabusBuilder.normalizedTitleKey(a)
            let kb = SyllabusBuilder.normalizedTitleKey(b)
            // Inside the same module cluster, a complete multi-line title containing a
            // clipped single-line suffix or prefix should beat the clipped variant.
            if ka != kb, min(ka.count, kb.count) >= 8 {
                if ka.contains(kb) { return true }
                if kb.contains(ka) { return false }
            }
            let fa = freq[ka, default: 1]
            let fb = freq[kb, default: 1]
            if fa != fb { return fa > fb }
            return a.count > b.count
        }
        return ranked.first
    }

    private static func chooseConsensusInt(_ values: [Int]) -> Int? {
        guard !values.isEmpty else { return nil }
        var freq: [Int: Int] = [:]
        for v in values { freq[v, default: 0] += 1 }
        return values.max { a, b in
            let fa = freq[a, default: 0], fb = freq[b, default: 0]
            if fa != fb { return fa < fb }
            return a < b
        }
    }

    private static func chooseConsensusString(_ values: [String]) -> String? {
        let trimmed = values
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !isNoiseSystemName($0) && isPredominantlyLatin($0) }
        guard !trimmed.isEmpty else { return nil }
        var freq: [String: Int] = [:]
        for v in trimmed { freq[v, default: 0] += 1 }
        return trimmed.max { a, b in freq[a, default: 0] < freq[b, default: 0] }
    }

    // MARK: - Internals

    private static func estimateTitleColumnMinX(
        cleaned: [LectureOCRLine],
        metaLines: [LectureOCRLine]
    ) -> Double {
        var candidates: [Double] = []
        for meta in metaLines {
            for line in cleaned {
                let dy = meta.midY - line.midY
                guard dy > 0.006, dy < 0.068,
                      line.maxX > meta.minX,
                      line.text.filter(\.isLetter).count >= 4,
                      !isThumbnailOrFilterChrome(line),
                      parseMCQCounts(line.text) == nil else { continue }
                candidates.append(line.minX)
            }
        }
        if !candidates.isEmpty {
            let sorted = candidates.sorted()
            return sorted[sorted.count / 2]
        }
        if !metaLines.isEmpty {
            let xs = metaLines.map { max(0.18, $0.minX - 0.025) }.sorted()
            return xs[xs.count / 2]
        }
        return 0.27
    }

    private static func isInsideThumbnailStrip(
        _ line: LectureOCRLine,
        titleColumnMinX: Double,
        metaLines: [LectureOCRLine]
    ) -> Bool {
        let lower = line.text.lowercased()
        if lower == "general" || lower.contains("system") || lower.contains("unit") {
            return false
        }
        // Covers the full thumbnail column (x ~ 0.220..0.282 on iPad landscape when titleColumnMinX ~ 0.291)
        let bandHeight = line.text.count <= 12 ? 0.072 : 0.055
        let inCardBand = metaLines.contains { abs($0.midY - line.midY) < bandHeight }
        guard inCardBand else { return false }
        return line.minX < titleColumnMinX - 0.008 && line.maxX < titleColumnMinX + 0.012
    }

    private static func isThumbnailOrFilterChrome(_ line: LectureOCRLine) -> Bool {
        let t = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = t.lowercased()
        if ["pro", "a pro", "free", "new", "attempted", "paus"].contains(lower) { return true }
        if hasBadgeToken(lower) { return true }
        if filterBarWords.contains(lower), line.minY < 0.22 {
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
        meta: [(solved: Int?, total: Int)?],
        titleColumnMinX: Double
    ) -> String? {
        let text = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        guard meta[index] == nil else { return nil }
        guard !isThumbnailNoiseTitle(text), !isClippedOrDetailFragment(text) else { return nil }
        guard isPredominantlyLatin(text), !isNoiseSystemName(text) else { return nil }

        // Allow `"GENERAL"` (or `"General Medicine"`) as a section header even though standalone `"general"` is filtered as a module title.
        let isExplicitGeneralHeader = (lower == "general" || lower == "general medicine")
        if !isExplicitGeneralHeader, isNoiseTitle(text) {
            return nil
        }

        if lower.contains("all paused completed")
            || lower == "all paused completed unattempted free"
            || lower.contains("completed this module")
            || lower.contains("you completed")
            || lower.contains("you solved")
            || lower.contains("this module covers")
            || lower.contains("bookmarks") {
            return nil
        }
        // Filter pill row combined across screen
        if row.minY < 0.20, lower.contains("paused") || lower.contains("unattempted") { return nil }

        // Reject left-edge clipped fragments (e.g. "le System (14)" starting lowercase or sliding off x < 0.03)
        if titleColumnMinX > 0.24 && row.minX < 0.03 { return nil }
        if let firstLetter = text.first(where: \.isLetter), firstLetter.isLowercase {
            return nil
        }

        // If the very next row is close AND inside the title column with MCQs below, this is a card title.
        if index + 1 < rows.count,
           meta[index + 1] != nil,
           (rows[index + 1].midY - row.midY) < 0.055,
           row.minX >= titleColumnMinX - 0.03 {
            return nil
        }

        // Section headers sit left-aligned in the section-header gutter.
        guard row.minX < titleColumnMinX - 0.03 else { return nil }

        let letters = text.filter(\.isLetter)
        guard letters.count >= 2 else { return nil }
        let shortAcronymSystems: Set<String> = ["git", "cvs", "cns", "pns", "ent", "obg", "msk", "fmt", "psm"]
        let isAllCaps = (letters.count >= 4 || shortAcronymSystems.contains(lower)) && letters.allSatisfy(\.isUppercase)
        let wordCount = text.split(whereSeparator: \.isWhitespace).count
        let isStandaloneModuleKeyword = lower.hasPrefix("module ") || (lower.contains("module") && wordCount <= 3)
        let hasSystemKeyword = lower.contains("system") || lower.contains("unit") || isStandaloneModuleKeyword
        if (isExplicitGeneralHeader || isAllCaps || hasSystemKeyword) && text.count <= 60 {
            return SyllabusBuilder.medicalTitleCase(text)
        }
        return nil
    }

    private static func findTitleIndexAbove(
        metaIndex: Int,
        rows: [Row],
        meta: [(solved: Int?, total: Int)?],
        titleColumnMinX: Double,
        minTitleY: Double = 0
    ) -> Int? {
        let metaRow = rows[metaIndex]
        var idx = metaIndex - 1
        while idx >= 0 {
            let candidate = rows[idx]
            if candidate.minY < minTitleY { return nil }
            let gap = metaRow.midY - candidate.midY
            if gap > 0.088 { return nil }
            if gap <= 0.003 {
                idx -= 1
                continue
            }
            if meta[idx] != nil { return nil }
            if candidate.minX < titleColumnMinX - 0.035 && candidate.maxX < metaRow.minX {
                idx -= 1
                continue
            }
            let trimmed = cleanTitle(candidate.text)
            if trimmed.isEmpty || isNoiseTitle(trimmed) || isThumbnailNoiseTitle(trimmed) || isClippedOrDetailFragment(trimmed) {
                idx -= 1
                continue
            }
            return idx
        }
        return nil
    }

    private static func cleanTitle(_ raw: String) -> String {
        var s = replaceRegex(Regex.trailingBadge, in: raw, with: "")
        s = replaceRegex(Regex.leadingGlyphs, in: s, with: "")
        s = replaceRegex(Regex.leadingZeroNoise, in: s, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("- ") || s.hasPrefix("– ") {
            s = String(s.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        }
        return s
    }

    private static func cleanSchemaTopicRow(_ raw: String) -> String {
        var s = replaceRegex(Regex.schemaFractionSuffix, in: raw, with: "")
        s = replaceRegex(Regex.trailingArrow, in: s, with: "")
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isSchemaChrome(_ text: String) -> Bool {
        let lower = text.lowercased()
        if lower == "schema" || lower == "new" || lower == "review" || lower == "solve" || lower == "solve now" {
            return true
        }
        if lower.contains("bookmarks") || lower.contains("all completed") || lower.contains("completed this module") {
            return true
        }
        if parseMCQCounts(text) != nil { return true }
        return text.filter(\.isLetter).count < 3
    }

    private static func isThumbnailNoiseTitle(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ["paus", "stool", "tool", "ample stool", "sample stool", "a pro", "pro", "00"].contains(lower) {
            return true
        }
        return hasBadgeToken(lower)
    }

    private static func isClippedOrDetailFragment(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.contains("bookmarks")
            || lower.contains("completed this module")
            || lower.contains("you completed")
            || lower.contains("this module covers")
            || lower.contains("you solved") {
            return true
        }
        if trimmed.contains(">") || trimmed.contains("›") {
            return true
        }
        if !lower.contains("mcq"), !lower.contains("question"),
           matchesRegex(Regex.internalFraction, in: trimmed) {
            return true
        }
        return false
    }

    public static func isPlausibleModuleTitle(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isNoiseTitle(trimmed), !isThumbnailNoiseTitle(trimmed), !isClippedOrDetailFragment(trimmed) else { return false }
        guard isPredominantlyLatin(trimmed), !isClippedTitleFragment(trimmed) else { return false }
        return trimmed.filter(\.isLetter).count >= 3
    }

    // MARK: - OCR hygiene helpers

    private static let badgeTokens: Set<String> = ["pro", "free", "paus", "pause", "paused", "resume", "pau"]

    /// Short line (≤ 3 words) containing a standalone thumbnail/status badge token (`"Vil Pro"`, `"Pause"`).
    private static func hasBadgeToken(_ lower: String) -> Bool {
        let words = lower.split(whereSeparator: { !$0.isLetter }).map(String.init)
        guard !words.isEmpty, words.count <= 3 else { return false }
        return words.contains { badgeTokens.contains($0) }
    }

    private static func isStatusPillText(_ lower: String) -> Bool {
        let t = lower.trimmingCharacters(in: .whitespacesAndNewlines)
        return ["paused", "pause", "pau", "paus", "resume", "unattempted", "in progress", "pro", "a pro", "free", "new",
            "rating", "rated", "attempted"].contains(t)
    }

    /// `true` for system-header names that are really badge/status chrome (`"Vil Pro"`, `"Pause"`).
    public static func isNoiseSystemName(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty { return false }
        if ["modules", "new", "all", "completed", "unattempted"].contains(lower) { return true }
        return hasBadgeToken(lower)
    }

    /// Raw (pre title-case) title that is a clipped fragment: starts lowercase or ends with a dangling dash.
    private static func isRawClippedTitle(_ raw: String) -> Bool {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = t.first(where: \.isLetter), first.isLowercase { return true }
        return isClippedTitleFragment(t)
    }

    /// `mod`'s title appears inside another module's title starting mid-word (left-clipped OCR) with a compatible count.
    private static func isMidWordFragment(_ mod: PlanQBankModule, of others: [PlanQBankModule]) -> Bool {
        let short = mod.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard short.count >= 4 else { return false }
        for other in others where other.id != mod.id {
            let long = other.title.lowercased()
            guard long.count >= short.count + 2, let range = long.range(of: short) else { continue }
            let startsMidWord = range.lowerBound > long.startIndex
                && long[long.index(before: range.lowerBound)].isLetter
            let countsOK = mod.questionCount == 0 || other.questionCount == 0 || mod.questionCount == other.questionCount
            if startsMidWord, countsOK { return true }
        }
        return false
    }

    /// Titles that end mid-word/connector or are known status words.
    public static func isClippedTitleFragment(_ raw: String) -> Bool {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = t.last else { return true }
        if "-–—/(&,".contains(last) { return true }
        return ["pause", "paused", "pau", "stem"].contains(t.lowercased())
    }

    /// At least 85% of letters are Latin (incl. diacritics) or medical Greek; rejects Cyrillic/CJK hallucinations.
    public static func isPredominantlyLatin(_ text: String) -> Bool {
        var latin = 0
        var total = 0
        for scalar in text.unicodeScalars where scalar.properties.isAlphabetic {
            total += 1
            let v = scalar.value
            if (0x41...0x5A).contains(v) || (0x61...0x7A).contains(v)
                || (0xC0...0x24F).contains(v) || (0x370...0x3FF).contains(v) {
                latin += 1
            }
        }
        guard total > 0 else { return true }
        return Double(latin) / Double(total) >= 0.85
    }

    /// Finds the existing module a (possibly clipped) schema belongs to, or `nil`.
    public static func matchSchemaTargetIndex(for schema: ExtractedQBankSchema, in modules: [PlanQBankModule]) -> Int? {
        let sKey = SyllabusBuilder.normalizedTitleKey(schema.moduleTitle)
        guard !sKey.isEmpty else { return nil }
        func countsCompatible(_ m: PlanQBankModule) -> Bool {
            guard let q = schema.questionCount, q > 0, m.questionCount > 0 else { return true }
            return q == m.questionCount
        }
        var best: (idx: Int, score: Double)?
        for (i, m) in modules.enumerated() {
            let mKey = SyllabusBuilder.normalizedTitleKey(m.title)
            guard !mKey.isEmpty else { continue }
            var score = titleSimilarity(m.title, schema.moduleTitle)
            if score < 0.78 {
                let (short, long) = sKey.count <= mKey.count ? (sKey, mKey) : (mKey, sKey)
                if short.count >= 5, long.contains(short), countsCompatible(m) {
                    score = max(score, 0.80 + Double(short.count) / Double(long.count) * 0.1)
                } else if !schema.schemaTopics.isEmpty, !m.schemaTopics.isEmpty, countsCompatible(m),
                          schema.questionCount != nil {
                    let a = Set(schema.schemaTopics.map(SyllabusBuilder.normalise))
                    let b = Set(m.schemaTopics.map(SyllabusBuilder.normalise))
                    let overlap = Double(a.intersection(b).count) / Double(min(a.count, b.count))
                    if overlap >= 0.6 { score = max(score, 0.79) }
                }
            }
            if score >= 0.78, score > (best?.score ?? 0) { best = (i, score) }
        }
        return best?.idx
    }

    private static func isNoiseTitle(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty { return true }
        if ["pro", "a pro", "free", "new", "modules", "general"].contains(lower) { return true }
        if ["all", "paused", "completed", "unattempted"].contains(lower) { return true }
        if lower.hasPrefix("completed on") { return true }
        if lower.contains("mcqs") || lower.contains("questions") { return true }
        if matchesRegex(Regex.clockTime, in: lower) { return true }
        return false
    }

    private static func firstCaptures(in text: String, regex: NSRegularExpression?) -> [String]? {
        guard let regex else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range) else { return nil }
        return (1..<match.numberOfRanges).compactMap { idx in
            let r = match.range(at: idx)
            guard r.location != NSNotFound, let swiftRange = Range(r, in: text) else { return nil }
            return String(text[swiftRange])
        }
    }

    private static func allCaptures(in text: String, regex: NSRegularExpression?) -> [String] {
        guard let regex else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard match.numberOfRanges > 1 else { return nil }
            let r = match.range(at: 1)
            guard r.location != NSNotFound, let swiftRange = Range(r, in: text) else { return nil }
            return String(text[swiftRange])
        }
    }

    private static func matchesRegex(_ regex: NSRegularExpression?, in text: String) -> Bool {
        guard let regex else { return false }
        let range = NSRange(text.startIndex..., in: text)
        return regex.firstMatch(in: text, range: range) != nil
    }

    private static func replaceRegex(_ regex: NSRegularExpression?, in text: String, with replacement: String) -> String {
        guard let regex else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: replacement)
    }
}
