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
    /// Set `cropScrollingEdges = true` for screen-recording frames so half-clipped bottom/top
    /// rows are skipped cleanly and captured intact on adjacent frames.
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

        // Locate all metadata ("MCQs") lines first so we can anchor each card's
        // true text column and isolate both the left number gutter and thumbnails.
        let metaLines = cleaned.filter { parseMCQCounts($0.text) != nil }
        let titleColumnMinX = estimateTitleColumnMinX(cleaned: cleaned, metaLines: metaLines)

        // Split out left-gutter step/module number badges (e.g. "3", "4", ... on Marrow timeline)
        // sitting strictly left of thumbnails and titles.
        var gutterNumbers: [GutterNumber] = []
        var nonGutterLines: [LectureOCRLine] = []

        for line in cleaned {
            if let num = Int(line.text), (1...500).contains(num),
               line.maxX <= titleColumnMinX - 0.035, line.minX < 0.25 {
                let hasCardTextToRight = cleaned.contains { other in
                    other.minX >= line.maxX + 0.03 && abs(other.midY - line.midY) < 0.065
                }
                if hasCardTextToRight {
                    gutterNumbers.append(GutterNumber(value: num, midX: (line.minX + line.maxX) * 0.5, midY: line.midY))
                    continue
                }
            }
            nonGutterLines.append(line)
        }

        // Remove nav chrome, filter pills, and text trapped inside card thumbnail photos.
        let filteredLines = nonGutterLines.filter { line in
            if isThumbnailOrFilterChrome(line) { return false }
            if isInsideThumbnailStrip(line, titleColumnMinX: titleColumnMinX, metaLines: metaLines) {
                return false
            }
            return true
        }

        // Merge horizontal boxes on the same line inside the main column.
        var rows: [Row] = []
        for line in filteredLines {
            if let last = rows.last, abs(last.midY - line.midY) < 0.013, line.minX >= last.minX - 0.02 {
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

            guard let counts = meta[i] else { continue }
            guard let titleIndex = findTitleIndexAbove(
                metaIndex: i,
                rows: rows,
                meta: meta,
                titleColumnMinX: titleColumnMinX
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
                if gap > 0.004, gap < 0.056, verticalEdgeGap < 0.028, aligned,
                   meta[titleIndex - 1] == nil,
                   !isNoiseTitle(prev.text),
                   parseSectionHeader(prev, index: titleIndex - 1, rows: rows, meta: meta, titleColumnMinX: titleColumnMinX) == nil {
                    let prevClean = cleanTitle(prev.text)
                    if !prevClean.isEmpty && !isThumbnailNoiseTitle(prevClean) {
                        title = prevClean + " " + title
                    }
                }
            }

            title = cleanTitle(title)
            guard isPlausibleModuleTitle(title) else { continue }

            // Attach the closest left-gutter module number aligned with this card.
            let cardMidY = (rows[titleIndex].midY + row.midY) * 0.5
            let matchedNum = gutterNumbers
                .filter { $0.midX < rows[titleIndex].minX && abs($0.midY - cardMidY) < 0.06 }
                .min { abs($0.midY - cardMidY) < abs($1.midY - cardMidY) }?
                .value

            let lowerMeta = row.text.lowercased()
            let done = lowerMeta.contains("completed")
                || (counts.solved != nil && counts.solved == counts.total)

            results.append(
                ExtractedQBankEntry(
                    number: matchedNum,
                    title: SyllabusBuilder.medicalTitleCase(title),
                    questionCount: counts.total,
                    solvedCount: counts.solved,
                    systemName: currentSystem,
                    isCompleted: done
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
            var firstFrame: Int
        }

        // First pass: carry `lastSystem` forward sequentially across frames.
        var normalizedFrames: [[ExtractedQBankEntry]] = []
        var stickySystem: String?
        for frame in frames {
            var adjusted: [ExtractedQBankEntry] = []
            for var item in frame {
                if let sys = item.systemName, !sys.isEmpty {
                    stickySystem = sys
                } else if let stickySystem {
                    item.systemName = stickySystem
                }
                adjusted.append(item)
            }
            normalizedFrames.append(adjusted)
        }

        var clusters: [Cluster] = []

        for (frameIdx, frame) in normalizedFrames.enumerated() {
            for item in frame {
                let itemKey = SyllabusBuilder.normalizedTitleKey(item.title)
                guard !itemKey.isEmpty, isPlausibleModuleTitle(item.title) else { continue }

                if let cIdx = matchingClusterIndex(for: item, in: clusters.map { $0.observations.map(\.entry) }) {
                    clusters[cIdx].observations.append(Observation(entry: item, frameIndex: frameIdx))
                } else {
                    clusters.append(Cluster(observations: [Observation(entry: item, frameIndex: frameIdx)], firstFrame: frameIdx))
                }
            }
        }

        var voted: [ExtractedQBankEntry] = clusters.compactMap { cluster in
            let entries = cluster.observations.map(\.entry)
            guard let bestTitle = chooseConsensusTitle(entries.map(\.title)),
                  isPlausibleModuleTitle(bestTitle) else { return nil }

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

            return ExtractedQBankEntry(
                number: bestNumber,
                title: SyllabusBuilder.medicalTitleCase(bestTitle),
                questionCount: bestCount,
                solvedCount: bestSolved,
                systemName: bestSystem.map(SyllabusBuilder.medicalTitleCase),
                isCompleted: isCompleted,
                schemaTopics: mergedSchema,
                completedDateText: entries.compactMap(\.completedDateText).first
            )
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

        return voted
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
                if !h.isEmpty { system = SyllabusBuilder.medicalTitleCase(h) }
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
            guard isPlausibleModuleTitle(finalTitle) else { continue }
            results.append(
                ExtractedQBankEntry(
                    number: parsedNumber,
                    title: SyllabusBuilder.medicalTitleCase(finalTitle),
                    questionCount: counts?.total ?? 20,
                    solvedCount: counts?.solved,
                    systemName: system
                )
            )
        }
        return mergeFrames([results])
    }

    // MARK: - Marrow Schema Screen Extraction

    /// Extracts module title, completion status, MCQ count, and Schema topics from a Marrow
    /// QBank module detail screenshot or screen-recording frame (see Marrow Schema screen).
    /// Pass `activeModuleTitle` when continuing a long scrolled Schema page inside a video.
    public static func extractSchema(
        from lines: [LectureOCRLine],
        activeModuleTitle: String? = nil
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

        guard !cleaned.isEmpty else { return nil }

        // Merge horizontal pieces per visual row.
        var rows: [Row] = []
        for line in cleaned {
            if let last = rows.last, abs(last.midY - line.midY) < 0.014, line.minX - last.maxX < 0.45 {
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

        // If no Schema cue is visible, only accept as continuation frame when not a list page.
        let hasFilterBar = rows.contains { $0.text.lowercased().contains("unattempted") || $0.text.lowercased().contains("paused") }
        let navTitle = rows.first { $0.minY < 0.105 && $0.minX > 0.20 && $0.maxX < 0.85 }?.text

        guard schemaHeaderIdx != nil || (!hasFilterBar && activeModuleTitle != nil && navTitle != nil) else {
            return nil
        }

        // Identify MCQ summary row, completion status, subject name, and module title.
        var questionCount: Int?
        var isCompleted = false
        var subjectName: String?
        var bodyModuleTitle: String?
        var headerBoundaryIdx = schemaHeaderIdx ?? -1

        for (i, row) in rows.enumerated() {
            let lower = row.text.lowercased()
            if lower.contains("you completed this module") || lower == "all completed" || lower.hasSuffix(" review") || lower == "review" {
                isCompleted = true
            }
            if let mcq = parseMCQCounts(row.text), questionCount == nil {
                questionCount = mcq.total
            }
            if row.minY >= 0.10 && row.minY < 0.30 && headerBoundaryIdx == -1 && row.text.contains("Schema") {
                headerBoundaryIdx = i
            }
        }

        // Look between nav bar and MCQ summary for subject + module title.
        let summaryLimitY = schemaHeaderIdx.map { rows[$0].minY } ?? 0.50
        let preSchemaRows = rows.filter { $0.minY >= 0.10 && $0.minY < summaryLimitY }
        for r in preSchemaRows {
            let lower = r.text.lowercased()
            if parseMCQCounts(r.text) != nil
                || lower.contains("completed")
                || lower.contains("bookmark")
                || lower == "solve"
                || lower == "solve now"
                || lower == "review" {
                continue
            }
            if r.text.split(separator: " ").count == 1 && subjectName == nil && r.text.count <= 20 {
                subjectName = SyllabusBuilder.medicalTitleCase(r.text)
            } else if bodyModuleTitle == nil && r.text.count >= 4 {
                bodyModuleTitle = cleanTitle(r.text)
            }
        }

        let resolvedTitle = [bodyModuleTitle, navTitle, activeModuleTitle]
            .compactMap { $0 }
            .map { cleanTitle($0) }
            .first { $0.count >= 3 && !isNoiseTitle($0) && $0.lowercased() != "schema" }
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
            guard cleanedTopic.count >= 3, !isSchemaChrome(cleanedTopic) else { continue }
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
        for frame in frames {
            let key = SyllabusBuilder.normalizedTitleKey(frame.moduleTitle)
            guard !key.isEmpty else { continue }
            if let idx = ordered.firstIndex(where: { titleSimilarity($0.moduleTitle, frame.moduleTitle) >= 0.82 }) {
                if frame.moduleTitle.count > ordered[idx].moduleTitle.count {
                    ordered[idx].moduleTitle = frame.moduleTitle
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
            }
        }
        return ordered
    }

    private static let genericSchemaSegments: Set<String> = [
        "general", "infections", "infection", "disorders", "disorder", "diseases",
        "disease", "hormones", "hormone", "structure and classification",
        "receptors mechanism of action", "receptors & mechanism of action",
        "clinical features", "management", "treatment", "diagnosis", "complications",
        "introduction", "overview", "classification",
    ]

    /// Splits a Schema topic such as `"Arginine Vasopressin / AVP / Antidiuretic Hormone / ADH"`
    /// or `"Infections - Vibrio cholerae / Cholera"` into clean Anki search phrases.
    public static func schemaSearchTerms(from topic: String) -> [String] {
        var terms: [String] = []
        var seen = Set<String>()

        let majorParts = topic
            .components(separatedBy: "/")
            .flatMap { $0.components(separatedBy: " - ") }
            .flatMap { $0.components(separatedBy: " – ") }

        for rawPart in majorParts {
            let cleaned = rawPart
                .replacingOccurrences(of: #"\([^)]*\)"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let norm = cleaned.lowercased()
            guard cleaned.count >= 3,
                  !genericSchemaSegments.contains(norm),
                  cleaned.filter(\.isLetter).count >= 3
            else { continue }
            if seen.insert(norm).inserted {
                terms.append(cleaned)
            }
        }
        return terms
    }

    // MARK: - QBank Deduplication & Cleanup

    /// Counts how many duplicate QBank module groups exist within `subject`
    /// (fuzzy title match or identical module number inside the same system).
    public static func duplicateModuleGroupCount(in subject: PlanSubject) -> Int {
        guard !subject.qbankModules.isEmpty else { return 0 }
        let clusters = buildModuleClusters(subject.qbankModules)
        return clusters.filter { $0.count > 1 }.count
    }

    /// Counts suspicious / corrupted OCR rows (e.g. `< 3`-letter titles like `"N"`,
    /// truncated `"- Clinical Features..."`, thumbnail leaks like `"A Pro"`, or `"00 Urine..."`).
    public static func suspiciousModuleCount(in subject: PlanSubject) -> Int {
        subject.qbankModules.filter { mod in
            !isPlausibleModuleTitle(mod.title)
                || mod.title.trimmingCharacters(in: .whitespaces).hasPrefix("-")
                || mod.title.trimmingCharacters(in: .whitespaces).hasPrefix("°")
                || isNoiseTitle(mod.systemName ?? "")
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
        for mod in rawModules {
            if isPlausibleModuleTitle(mod.title) {
                valid.append(mod)
            } else {
                removedNoise += 1
                progress[qbankModule: mod.id] = QBankModuleProgress(updatedAt: .distantPast)
            }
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

        copy.qbankModules = cleaned
        return (copy, mergedCount)
    }

    private static func buildModuleClusters(_ modules: [PlanQBankModule]) -> [[PlanQBankModule]] {
        var clusters: [[PlanQBankModule]] = []
        for mod in modules {
            let entry = ExtractedQBankEntry(
                number: mod.number,
                title: mod.title,
                questionCount: mod.questionCount,
                systemName: mod.systemName
            )
            let heads = clusters.map { group in
                group.map {
                    ExtractedQBankEntry(
                        number: $0.number,
                        title: $0.title,
                        questionCount: $0.questionCount,
                        systemName: $0.systemName
                    )
                }
            }
            if let idx = matchingClusterIndex(for: entry, in: heads) {
                clusters[idx].append(mod)
            } else {
                clusters.append([mod])
            }
        }
        return clusters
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
        let matchedSystemID = SyllabusBuilder.matchSystemID(forQBankSystemName: entry.systemName, in: subject)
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
        for entry: ExtractedQBankEntry,
        in clusters: [[ExtractedQBankEntry]]
    ) -> Int? {
        for (idx, group) in clusters.enumerated() {
            for existing in group {
                if entriesMatch(existing, entry) {
                    return idx
                }
            }
        }
        return nil
    }

    private static func entriesMatch(_ a: ExtractedQBankEntry, _ b: ExtractedQBankEntry) -> Bool {
        let keyA = SyllabusBuilder.normalizedTitleKey(a.title)
        let keyB = SyllabusBuilder.normalizedTitleKey(b.title)
        guard !keyA.isEmpty, !keyB.isEmpty else { return false }

        if keyA == keyB { return true }

        // Same module number with compatible count/title (handles split titles & 1-word typos)
        if let nA = a.number, let nB = b.number, nA == nB {
            let countsCompatible = a.questionCount == 0 || b.questionCount == 0 || abs(a.questionCount - b.questionCount) <= 1
            if countsCompatible {
                if titleSimilarity(a.title, b.title) >= 0.45 { return true }
                if keyA.count >= 6 && keyB.count >= 6 && (keyA.contains(keyB) || keyB.contains(keyA)) { return true }
            }
        }

        // High fuzzy title match regardless of missing number
        let sim = titleSimilarity(a.title, b.title)
        if sim >= 0.80 {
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

    /// Character bigram Dice similarity on normalized title keys (`0...1`).
    public static func titleSimilarity(_ a: String, _ b: String) -> Double {
        let ka = SyllabusBuilder.normalizedTitleKey(a)
        let kb = SyllabusBuilder.normalizedTitleKey(b)
        if ka == kb && !ka.isEmpty { return 1.0 }
        guard ka.count >= 2, kb.count >= 2 else { return ka == kb ? 1.0 : 0.0 }
        let bigramsA = characterBigrams(ka)
        let bigramsB = characterBigrams(kb)
        var countsB: [String: Int] = [:]
        for g in bigramsB { countsB[g, default: 0] += 1 }
        var overlap = 0
        for g in bigramsA {
            if let c = countsB[g], c > 0 {
                overlap += 1
                countsB[g] = c - 1
            }
        }
        return (2.0 * Double(overlap)) / Double(bigramsA.count + bigramsB.count)
    }

    private static func characterBigrams(_ s: String) -> [String] {
        let chars = Array(s)
        guard chars.count >= 2 else { return [] }
        return (0..<(chars.count - 1)).map { String([chars[$0], chars[$0 + 1]]) }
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
            // clipped single-line suffix (e.g. missing line 1) should beat the suffix.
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
        let trimmed = values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && !isNoiseTitle($0) }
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
        if lower.contains("system") || lower.contains("unit") || lower.contains("module") {
            return false
        }
        // Strictly inside thumbnail column (to the left of titles/meta) on a card's band
        let inCardBand = metaLines.contains { abs($0.midY - line.midY) < 0.052 }
        guard inCardBand else { return false }
        return line.minX < titleColumnMinX - 0.028 && line.maxX < titleColumnMinX + 0.005
    }

    private static func isThumbnailOrFilterChrome(_ line: LectureOCRLine) -> Bool {
        let t = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = t.lowercased()
        if ["pro", "a pro", "free", "new", "attempted"].contains(lower) { return true }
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
        meta: [(solved: Int?, total: Int)?],
        titleColumnMinX: Double
    ) -> String? {
        let text = row.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        guard meta[index] == nil else { return nil }
        guard !isNoiseTitle(text), !isThumbnailNoiseTitle(text) else { return nil }
        if lower.contains("all paused completed") || lower == "all paused completed unattempted free" {
            return nil
        }
        // Filter pill row combined across screen
        if row.minY < 0.20, lower.contains("paused") || lower.contains("unattempted") { return nil }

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
        let hasSystemKeyword = lower.contains("system") || lower.contains("unit") || lower.contains("module")
        if (isAllCaps || hasSystemKeyword) && text.count <= 60 {
            return SyllabusBuilder.medicalTitleCase(text)
        }
        return nil
    }

    private static func findTitleIndexAbove(
        metaIndex: Int,
        rows: [Row],
        meta: [(solved: Int?, total: Int)?],
        titleColumnMinX: Double
    ) -> Int? {
        let metaRow = rows[metaIndex]
        var idx = metaIndex - 1
        while idx >= 0 {
            let candidate = rows[idx]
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
            if trimmed.isEmpty || isNoiseTitle(trimmed) || isThumbnailNoiseTitle(trimmed) {
                idx -= 1
                continue
            }
            return idx
        }
        return nil
    }

    private static func cleanTitle(_ raw: String) -> String {
        var s = raw
            .replacingOccurrences(of: #"(?i)\b(a\s+pro|pro|free)\b\s*$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"^\s*[°•·★☆|]+\s*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"^\s*(?:0{1,2}|[0°]\s*0)\s+(?=[A-Za-z])"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("- ") || s.hasPrefix("– ") {
            s = String(s.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        }
        return s
    }

    private static func cleanSchemaTopicRow(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: #"\s+\d{1,2}\s*/\s*\d{1,2}\s*[>›]?\s*$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s*[>›]\s*$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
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
        if ["stool", "tool", "ample stool", "sample stool", "a pro", "pro", "00"].contains(lower) {
            return true
        }
        return false
    }

    public static func isPlausibleModuleTitle(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isNoiseTitle(trimmed), !isThumbnailNoiseTitle(trimmed) else { return false }
        return trimmed.filter(\.isLetter).count >= 3
    }

    private static func isNoiseTitle(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty { return true }
        if ["pro", "a pro", "free", "new", "modules", "general"].contains(lower) { return true }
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
