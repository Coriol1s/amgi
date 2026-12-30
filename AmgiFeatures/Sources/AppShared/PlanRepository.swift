//
//  PlanRepository.swift
//  AppShared
//
//  Loads and saves the study plan in the Anki collection config, keeps the
//  syllabus in step with the collection's tags, and writes the Plan widget
//  snapshot. Shared by the Plan tab, the deep-link handler and the intents.
//

public import AppCore
import AnkiClients
import AnkiKit
import Dependencies
public import Foundation
import OSLog
import WidgetKit

public enum PlanRepository {
    private static var log: Logger { Log.plan }

    private static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    private static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }

    private static func read<T: Decodable>(_ type: T.Type, key: String) async throws -> T? {
        @Dependency(\.planDataClient) var client
        guard let data = try await client.load(key) else { return nil }
        do {
            return try decoder().decode(T.self, from: data)
        } catch {
            log.error("Couldn't decode \(key): \(error)")
            return nil
        }
    }

    private static func write<T: Encodable>(_ value: T, key: String) async throws {
        @Dependency(\.planDataClient) var client
        try await client.save(key, try encoder().encode(value))
    }

    // MARK: - Load

    public static func load() async throws -> PlanState {
        let settings = try await read(PlanSettings.self, key: PlanKeys.settings) ?? PlanSettings()
        let syllabus = try await read(PlanSyllabus.self, key: PlanKeys.syllabus) ?? PlanSyllabus()
        let progress = try await read(PlanProgress.self, key: PlanKeys.progress(round: settings.currentRound)) ?? PlanProgress()
        let videoDurations = try await read([String: Int].self, key: PlanKeys.videoDurations) ?? [:]
        return PlanState(settings: settings, syllabus: syllabus, progress: progress, videoDurations: videoDurations)
    }

    public static func currentRound() async throws -> Int {
        try await read(PlanSettings.self, key: PlanKeys.settings)?.currentRound ?? 1
    }

    /// Progress of an earlier round, for history and stats.
    public static func progress(round: Int) async throws -> PlanProgress {
        try await read(PlanProgress.self, key: PlanKeys.progress(round: round)) ?? PlanProgress()
    }

    // MARK: - Save

    public static func saveSettings(_ settings: PlanSettings) async throws {
        try await write(settings, key: PlanKeys.settings)
    }

    public static func saveVideoDurations(_ durations: [String: Int]) async throws {
        try await write(durations, key: PlanKeys.videoDurations)
    }

    /// Loads synced reminder settings, mirroring them into local defaults so
    /// notifications stay aligned across devices.
    public static func loadReminderSettings() async -> PlanReminderSettings {
        if let synced = try? await read(PlanReminderSettings.self, key: PlanKeys.reminders) {
            if synced != PlanReminderSettings.load() {
                synced.save()
            }
            return synced
        }
        return PlanReminderSettings.load()
    }

    public static func saveReminderSettings(_ settings: PlanReminderSettings) async {
        settings.save()
        do {
            try await write(settings, key: PlanKeys.reminders)
        } catch {
            log.error("Couldn't save synced reminder settings: \(error)")
        }
    }

    /// Loads synced Subject Rings settings, mirroring them into the app group
    /// and reloading the Subject Rings widget when they changed on another device.
    public static func loadRingSettings() async -> PlanRingSettings {
        if let synced = try? await read(PlanRingSettings.self, key: PlanKeys.ringSettings) {
            if synced != PlanRingSettings.load() {
                synced.save()
                WidgetCenter.shared.reloadTimelines(ofKind: "VitalsSubjectRingsWidget")
            }
            return synced
        }
        return PlanRingSettings.load()
    }

    public static func saveRingSettings(_ settings: PlanRingSettings) async {
        settings.save()
        WidgetCenter.shared.reloadTimelines(ofKind: "VitalsSubjectRingsWidget")
        do {
            try await write(settings, key: PlanKeys.ringSettings)
        } catch {
            log.error("Couldn't save synced ring settings: \(error)")
        }
    }

    public static func saveSyllabus(_ syllabus: PlanSyllabus) async throws {
        try await write(syllabus, key: PlanKeys.syllabus)
    }

    /// Applies `change` to the stored progress (re-read first, so an edit
    /// never overwrites newer data from sync) and returns the result.
    @discardableResult
    public static func updateProgress(_ change: @Sendable (inout PlanProgress) -> Void) async throws -> PlanProgress {
        try await PlanWriteGate.run {
            let round = try await currentRound()
            let before = try await self.progress(round: round)
            var progress = before
            change(&progress)
            try await saveProgress(progress, replacing: before, round: round)
            return progress
        }
    }

    private static func saveProgress(_ progress: PlanProgress, replacing before: PlanProgress, round: Int) async throws {
        try await write(progress, key: PlanKeys.progress(round: round))
        LivePlanStore.recordChange(from: liveIDs(before, round: round), to: liveIDs(progress, round: round))
    }

    private static func liveIDs(_ progress: PlanProgress, round: Int) -> Set<String> {
        Set(progress.chapters.keys.map { LiveKind.chapterID($0, round: round) }
            + progress.qbankModules.keys.map { LiveKind.qbankID($0, round: round) })
    }

    /// Saves chapter and QBank progress from another device.
    static func applyLive(_ items: [LiveItem], round: Int) async throws {
        try await PlanWriteGate.run {
            var progress = try await self.progress(round: round)
            for item in items {
                switch LiveKind(id: item.id) {
                case .chapter(_, let id):
                    if let mine = progress.chapters[id], LiveCoding.seconds(mine.updatedAt) > item.u { continue }
                    if item.v == nil {
                        progress.chapters[id] = nil
                    } else if let theirs = LiveCoding.decode(ChapterProgress.self, item.v) {
                        progress.chapters[id] = theirs
                    }
                case .qbank(_, let id):
                    if let mine = progress.qbankModules[id], LiveCoding.seconds(mine.updatedAt) > item.u { continue }
                    if item.v == nil {
                        progress.qbankModules[id] = nil
                    } else if let theirs = LiveCoding.decode(QBankModuleProgress.self, item.v) {
                        progress.qbankModules[id] = theirs
                    }
                default:
                    continue
                }
            }
            try await write(progress, key: PlanKeys.progress(round: round))
        }
    }

    @discardableResult
    public static func setDone(_ kind: PlanItemKind, chapterID: String, done: Bool, result: QBankResult? = nil) async throws -> PlanProgress {
        try await updateProgress { progress in
            var p = progress[chapterID]
            p.set(kind, done: done)
            if kind == .qbank, done { p.qbankResult = result }
            progress[chapterID] = p
        }
    }

    @discardableResult
    public static func markRevised(chapterID: String, at date: Date = Date()) async throws -> PlanProgress {
        try await updateProgress { progress in
            var p = progress[chapterID]
            p.markRevised(at: date)
            progress[chapterID] = p
        }
    }

    @discardableResult
    public static func setQBankModuleDone(
        moduleID: String,
        done: Bool,
        result: QBankResult? = nil,
        linkedChapterIDs: [String] = []
    ) async throws -> PlanProgress {
        let now = Date()
        return try await updateProgress { progress in
            progress[qbankModule: moduleID] = QBankModuleProgress(
                completedAt: done ? now : nil,
                result: done ? result : nil,
                updatedAt: now
            )
        }
    }

    public static func allCollectionTags() async -> [String] {
        @Dependency(\.planDataClient) var client
        return (try? await client.allTags()) ?? []
    }

    /// Matches a batch of QBank modules (using their Schema topics and titles) to the best
    /// 1...3 lecture chapters in `subject` via a single inverted `NoteID -> [chapterID]` index
    /// over `searchNoteIDsBatch` (zero `getNote` calls) plus lexical lecture-title scoring.
    public static func matchQBankSchemasToChapters(
        modules: [PlanQBankModule],
        in subject: PlanSubject,
        onProgress: (@MainActor @Sendable (Double) -> Void)? = nil
    ) async -> [String: [String]] {
        guard !modules.isEmpty, !subject.chapters.isEmpty else {
            await onProgress?(1.0)
            return [:]
        }
        @Dependency(\.planDataClient) var client

        var chaptersWithQuery: [(id: String, systemID: String, query: String, tagsLower: [String])] = []
        var chaptersByTagExact: [String: [String]] = [:]
        var chapterSystemByID: [String: String] = [:]

        for sys in subject.systems {
            for ch in sys.chapters {
                chapterSystemByID[ch.id] = sys.id
                let lowerTags = ch.allTags.map { $0.lowercased() }
                for tagLower in lowerTags {
                    chaptersByTagExact[tagLower, default: []].append(ch.id)
                }
                if let query = ch.cardQuery {
                    chaptersWithQuery.append((ch.id, sys.id, query, lowerTags))
                }
            }
        }

        let subjectScope = subject.cardQuery.map { "\($0) " } ?? ""

        // Phase 1: Build NoteID -> [chapterID] map once across all chapters with card queries.
        var noteToChapters: [NoteID: [String]] = [:]
        var usedBatchIndex = false

        if !chaptersWithQuery.isEmpty {
            usedBatchIndex = true
            var offset = 0
            while offset < chaptersWithQuery.count {
                let end = min(chaptersWithQuery.count, offset + 60)
                let slice = Array(chaptersWithQuery[offset..<end])
                do {
                    let batchResult = try await client.searchNoteIDsBatch(slice.map(\.query))
                    guard batchResult.count == slice.count else {
                        usedBatchIndex = false
                        break
                    }
                    for (localIdx, noteIDs) in batchResult.enumerated() {
                        let cid = slice[localIdx].id
                        for nid in noteIDs {
                            noteToChapters[nid, default: []].append(cid)
                        }
                    }
                } catch {
                    usedBatchIndex = false
                    break
                }
                offset = end
            }
        }
        await onProgress?(0.25)

        // Phase 2: Collect per-module term groups and deduplicate Anki queries across all modules.
        struct PreparedTerm {
            var topicIdx: Int
            var query: String
        }
        var moduleTermsByID: [String: [PreparedTerm]] = [:]
        var uniqueQueries: [String] = []
        var seenQueries = Set<String>()

        func sanitizeTerm(_ raw: String) -> String {
            String(raw.map { "\"*_:\\()".contains($0) ? " " : $0 })
                .split(whereSeparator: \.isWhitespace)
                .joined(separator: " ")
        }

        for mod in modules {
            var prepared: [PreparedTerm] = []
            var seenModTerms = Set<String>()
            let groups = QBankIndexExtractor.schemaTermGroups(from: mod.schemaTopics)

            for group in groups.prefix(20) {
                for rawTerm in group.terms {
                    let escaped = sanitizeTerm(rawTerm)
                    guard escaped.count >= 3 else { continue }
                    let lower = escaped.lowercased()
                    guard seenModTerms.insert(lower).inserted else { continue }
                    let query = "\(subjectScope)\"\(escaped)\""
                    prepared.append(PreparedTerm(topicIdx: group.topicIndex, query: query))
                    if seenQueries.insert(query).inserted {
                        uniqueQueries.append(query)
                    }
                    if prepared.count >= 34 { break }
                }
                if prepared.count >= 34 { break }
            }

            var seenTitleTerms = Set<String>()
            for rawTerm in QBankIndexExtractor.schemaSearchTerms(from: mod.title) {
                let escaped = sanitizeTerm(rawTerm)
                guard escaped.count >= 3 else { continue }
                let lower = escaped.lowercased()
                guard seenTitleTerms.insert(lower).inserted else { continue }
                let query = "\(subjectScope)\"\(escaped)\""
                prepared.append(PreparedTerm(topicIdx: -1, query: query))
                if seenQueries.insert(query).inserted {
                    uniqueQueries.append(query)
                }
            }
            moduleTermsByID[mod.id] = prepared
        }

        var termToNoteIDs: [String: [NoteID]] = [:]
        var termToChapterHits: [String: [String: Int]] = [:]

        if !uniqueQueries.isEmpty && !chaptersWithQuery.isEmpty {
            if usedBatchIndex {
                var offset = 0
                while offset < uniqueQueries.count {
                    let end = min(uniqueQueries.count, offset + 50)
                    let slice = Array(uniqueQueries[offset..<end])
                    if let results = try? await client.searchNoteIDsBatch(slice), results.count == slice.count {
                        for (i, ids) in results.enumerated() {
                            termToNoteIDs[slice[i]] = ids
                        }
                    } else {
                        usedBatchIndex = false
                        break
                    }
                    offset = end
                    let frac = 0.25 + 0.65 * (Double(end) / Double(uniqueQueries.count))
                    await onProgress?(frac)
                }
            }

            if !usedBatchIndex {
                for (i, query) in uniqueQueries.enumerated() {
                    let tagLines = (try? await client.noteTags(query, 80)) ?? []
                    var counts: [String: Int] = [:]
                    for line in tagLines {
                        var noteChapters = Set<String>()
                        for raw in line.split(whereSeparator: \.isWhitespace) {
                            let tagLower = String(raw).lowercased()
                            if let exact = chaptersByTagExact[tagLower] {
                                noteChapters.formUnion(exact)
                            } else {
                                for ch in chaptersWithQuery where ch.tagsLower.contains(where: { tagLower.hasPrefix($0 + "::") }) {
                                    noteChapters.insert(ch.id)
                                }
                            }
                        }
                        for cid in noteChapters {
                            counts[cid, default: 0] += 1
                        }
                    }
                    termToChapterHits[query] = counts
                    if i % 8 == 0 || i + 1 == uniqueQueries.count {
                        let frac = 0.25 + 0.65 * (Double(i + 1) / Double(uniqueQueries.count))
                        await onProgress?(frac)
                    }
                }
            }
        }

        // Phase 3: Normalized per-topic voting, strict system gating, and up to 4 linked lectures.
        let totalChapters = max(1, subject.chapters.count)
        var results: [String: [String]] = [:]

        struct MatchCandidate {
            let id: String
            let systemID: String?
            let baseScore: Double
            let distinctTopics: Int
            let hasAnki: Bool
            let hasTitleAnki: Bool
        }

        for mod in modules {
            let explicitSystemID = subject.resolvedSystemID(for: mod)
            let titleMatchedSystemID = SyllabusBuilder.matchSystemID(
                forModuleTitle: mod.title,
                qbankSystemName: nil,
                in: subject
            )
            let hasStrictSystem = explicitSystemID != nil
                && (!SyllabusBuilder.isBroadQBankSystemName(mod.systemName) || titleMatchedSystemID != nil)
            let prepared = moduleTermsByID[mod.id] ?? []

            var topicBestScores: [Int: [String: Double]] = [:]
            for item in prepared {
                let hitsByChapter: [String: Int]
                if let directHits = termToChapterHits[item.query] {
                    hitsByChapter = directHits
                } else if let noteIDs = termToNoteIDs[item.query], !noteIDs.isEmpty {
                    var counts: [String: Int] = [:]
                    for nid in noteIDs {
                        if let cids = noteToChapters[nid] {
                            for cid in cids { counts[cid, default: 0] += 1 }
                        }
                    }
                    hitsByChapter = counts
                } else {
                    continue
                }

                let df = hitsByChapter.count
                guard df > 0 else { continue }
                if totalChapters >= 12 && df > (totalChapters * 45) / 100 {
                    continue
                }

                let idf = log2(1.0 + Double(totalChapters) / Double(1 + df))
                var topicScores = topicBestScores[item.topicIdx] ?? [:]
                for (cid, count) in hitsByChapter {
                    let score = log2(1.0 + Double(count)) * idf
                    if score > (topicScores[cid] ?? 0) {
                        topicScores[cid] = score
                    }
                }
                topicBestScores[item.topicIdx] = topicScores
            }

            var ankiScores: [String: Double] = [:]
            var distinctTopics: [String: Int] = [:]
            var titleMatchedChapters = Set<String>()

            for (topicIdx, perChapter) in topicBestScores {
                guard let peak = perChapter.values.max(), peak > 0 else { continue }
                let strength = min(1.0, peak / 4.0)
                let topicWeight = (topicIdx == -1) ? (1.8 * strength) : strength
                for (cid, raw) in perChapter where raw >= peak * 0.25 {
                    ankiScores[cid, default: 0] += topicWeight * (raw / peak)
                    if topicIdx >= 0, raw >= peak * 0.35 {
                        distinctTopics[cid, default: 0] += 1
                    } else if topicIdx == -1, raw >= peak * 0.35 {
                        titleMatchedChapters.insert(cid)
                    }
                }
            }

            let titleScores = QBankIndexExtractor.scoreSchemaAgainstChapterTitles(
                moduleTitle: mod.title,
                schemaTopics: mod.schemaTopics,
                in: subject,
                preferredSystemID: explicitSystemID
            )

            let allCandidateIDs = Set(ankiScores.keys).union(titleScores.keys)
            guard !allCandidateIDs.isEmpty else {
                results[mod.id] = []
                continue
            }

            let candidates: [MatchCandidate] = allCandidateIDs.map { cid in
                let a = ankiScores[cid] ?? 0
                let t = titleScores[cid] ?? 0
                let topicCount = distinctTopics[cid] ?? 0
                let baseScore = a + t * 1.15 + Double(max(0, topicCount - 1)) * 0.35
                return MatchCandidate(
                    id: cid,
                    systemID: chapterSystemByID[cid],
                    baseScore: baseScore,
                    distinctTopics: topicCount,
                    hasAnki: a > 0,
                    hasTitleAnki: titleMatchedChapters.contains(cid)
                )
            }

            var inferredSystemID: String?
            if explicitSystemID == nil {
                var totalScore = 0.0
                var scoreBySystem: [String: Double] = [:]
                var maxTopicsBySystem: [String: Int] = [:]
                var titleHitSystems = Set<String>()
                for c in candidates {
                    totalScore += c.baseScore
                    guard let sysID = c.systemID else { continue }
                    scoreBySystem[sysID, default: 0] += c.baseScore
                    maxTopicsBySystem[sysID] = max(maxTopicsBySystem[sysID] ?? 0, c.distinctTopics)
                    if c.hasTitleAnki { titleHitSystems.insert(sysID) }
                }
                if totalScore > 0,
                   let topSys = scoreBySystem.max(by: { $0.value < $1.value }),
                   topSys.value >= totalScore * 0.45,
                   (maxTopicsBySystem[topSys.key] ?? 0) >= 2 || titleHitSystems.contains(topSys.key) {
                    inferredSystemID = topSys.key
                }
            }

            let primarySystemID = explicitSystemID ?? inferredSystemID
            var gated: [(id: String, score: Double, hasAnki: Bool)] = []
            if let primarySystemID {
                let inSystem = candidates.filter { $0.systemID == primarySystemID }
                let bestInSystem = inSystem.map(\.baseScore).max() ?? 0
                if bestInSystem >= 0.85 {
                    for c in inSystem {
                        gated.append((c.id, c.baseScore * 1.50, c.hasAnki))
                    }
                    // Strict cross-system gating: drop all out-of-system candidates when a specific
                    // system is known, and require >= 3 distinct matching topics on unmapped # General modules.
                    if !hasStrictSystem {
                        for c in candidates where c.systemID != primarySystemID {
                            if c.distinctTopics >= 3 && c.baseScore >= bestInSystem * 0.85 && c.baseScore >= 2.2 {
                                gated.append((c.id, c.baseScore, c.hasAnki))
                            }
                        }
                    }
                } else {
                    gated = candidates.map { ($0.id, $0.baseScore, $0.hasAnki) }
                }
            } else {
                gated = candidates.map { ($0.id, $0.baseScore, $0.hasAnki) }
            }

            let ranked = gated.sorted { a, b in
                if a.score != b.score { return a.score > b.score }
                return a.id < b.id
            }

            let topScore = ranked.first?.score ?? 0
            let anyAnki = ranked.contains(where: \.hasAnki)
            let floor = anyAnki ? max(1.15, topScore * 0.38) : max(0.60, topScore * 0.55)
            results[mod.id] = ranked
                .filter { $0.score >= floor }
                .prefix(4)
                .map(\.id)
        }

        await onProgress?(1.0)
        return results
    }

    /// Queries the local Anki collection (`searchNoteIDsBatch` / `noteTags`) for each Schema topic
    /// extracted from a single Marrow QBank module and returns the top 1...4 lecture chapters.
    public static func matchQBankSchemaToChapters(
        schemaTopics: [String],
        in subject: PlanSubject,
        preferredSystemID: String?,
        moduleTitle: String = "",
        systemName: String? = nil
    ) async -> [String] {
        guard !schemaTopics.isEmpty || !moduleTitle.isEmpty else { return [] }
        let synthetic = PlanQBankModule(
            id: "schema-probe",
            title: moduleTitle,
            systemName: systemName,
            systemID: preferredSystemID,
            schemaTopics: schemaTopics
        )
        let matched = await matchQBankSchemasToChapters(modules: [synthetic], in: subject)
        return matched[synthetic.id] ?? []
    }

    public static func saveSyllabusAndProgress(
        _ syllabus: PlanSyllabus,
        progress: PlanProgress,
        videoDurations: [String: Int]
    ) async throws {
        try await PlanWriteGate.run {
            try await write(syllabus, key: PlanKeys.syllabus)
            let round = try await currentRound()
            let before = try await self.progress(round: round)
            try await saveProgress(progress, replacing: before, round: round)
            try await write(videoDurations, key: PlanKeys.videoDurations)
        }
    }

    // MARK: - Subject tags

    /// The subject tags and their colours; built-ins fill any gaps.
    public static func loadSubjectTags() async -> SubjectTagList {
        let stored = (try? await read(SubjectTagList.self, key: PlanKeys.subjectTags)) ?? nil
        return (stored ?? SubjectTagList()).withMissingDefaults()
    }

    public static func saveSubjectTags(_ tags: SubjectTagList) async throws {
        try await write(tags, key: PlanKeys.subjectTags)
    }

    // MARK: - Syllabus from tags

    /// Rebuilds tag-backed subjects from the collection's tags and saves the
    /// syllabus when it changed. Manual subjects are kept as they are.
    @discardableResult
    public static func refreshSyllabusFromTags(_ current: PlanSyllabus) async throws -> PlanSyllabus {
        @Dependency(\.planDataClient) var client
        @Dependency(\.deckClient) var deckClient
        let tags = try await client.allTags()
        let deckNames = (try? await deckClient.fetchAll().map(\.name)) ?? []
        let rebuilt = SyllabusBuilder.subjects(fromTags: tags, deckNames: deckNames)
        let merged = SyllabusBuilder.merge(existing: current, rebuiltFromTags: rebuilt)
        if merged != current {
            try await saveSyllabus(merged)
        }
        return merged
    }

    // MARK: - Cards

    /// Cards seen / total / due for a chapter's linked tags.
    public struct CardCounts: Sendable, Equatable {
        public var total: Int
        public var seen: Int
        public var due: Int
        public var fraction: Double { total > 0 ? Double(seen) / Double(total) : 0 }
    }

    public static func cardCounts(forTagQuery tagQuery: String) async -> CardCounts? {
        @Dependency(\.planDataClient) var client
        do {
            let total = try await client.countCards(tagQuery)
            guard total > 0 else { return CardCounts(total: 0, seen: 0, due: 0) }
            let seen = try await client.countCards("\(tagQuery) -is:new")
            let due = try await client.countCards("\(tagQuery) is:due")
            return CardCounts(total: total, seen: seen, due: due)
        } catch {
            log.error("Card counts failed for \(tagQuery): \(error)")
            return nil
        }
    }

    public static func tagQuery(for chapter: PlanChapter) -> String? {
        chapter.cardQuery
    }

    // MARK: - Widgets

    /// Writes the Plan widget snapshot and reloads widget timelines.
    ///
    /// Callers that don't have the task list, subject tags or card counts to
    /// hand leave them nil; the previous snapshot's values carry over, with
    /// done states and chapter counts brought up to date from `state`.
    public static func writeWidgetSnapshot(
        _ state: PlanState,
        cardsDue: Int? = nil,
        tasks: PlanTaskList? = nil,
        tags: SubjectTagList? = nil,
        cards: [String: PlanWidgetCards]? = nil
    ) {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
        let now = Date()
        let previous = PlanWidgetSnapshotStore.read()
        let tally = PlanMath.tally(state.syllabus.allChapters, progress: state.progress)
        let today = PlanMath.today(state.progress)
        let due = cardsDue ?? WidgetSnapshotStore.read(deckId: 0)?.totalDue ?? 0
        let reviewDays = reviewActiveDays()
        var upcoming: [PlanNextItem] = []
        outer: for subject in state.syllabus.subjects {
            for system in subject.systems {
                for chapter in system.chapters where state.progress[chapter.id].video == nil {
                    upcoming.append(PlanNextItem(chapterID: chapter.id, chapterName: chapter.name, systemName: system.name, subjectName: subject.name, kind: .video))
                    if upcoming.count >= 4 { break outer }
                }
            }
        }

        // Tasks: rebuild from the list when given, else refresh the old ones.
        let widgetTasks: [PlanWidgetTask]?
        if let tasks {
            widgetTasks = PlanWidgetBuilder.tasks(tasks, state: state, tags: tags ?? SubjectTagList(), now: now)
        } else {
            widgetTasks = previous?.tasks?.map { task in
                var t = task
                if let chapterID = t.chapterID, let kind = t.kind {
                    t.done = state.progress[chapterID].isDone(kind)
                }
                return t
            }
        }
        let todayTasks = widgetTasks?.forDay(now)

        // Subjects: chapter counts from `state`; colours and card counts from
        // the arguments, else from the last snapshot.
        let previousSubjects = previous?.subjects ?? []
        let previousColors = Dictionary(previousSubjects.compactMap { s in s.colorHex.map { (s.id, $0) } }, uniquingKeysWith: { a, _ in a })
        let previousCards = Dictionary(previousSubjects.compactMap { s in s.cards.map { (s.id, $0) } }, uniquingKeysWith: { a, _ in a })
        let subjects = PlanWidgetBuilder.subjects(state, tags: tags, cards: cards ?? previousCards, previousColors: previousColors)

        let snapshot = PlanWidgetSnapshot(
            examName: state.settings.examName,
            examDate: state.settings.examDate,
            syllabusFraction: tally.fraction,
            streak: PlanMath.streak(activeDays: PlanMath.activeDays(state.progress).union(reviewDays)),
            next: PlanMath.next(in: state, preferring: .video),
            videosToday: today.videos,
            qbanksToday: today.qbanks,
            videoGoal: state.settings.dailyVideoGoal,
            qbankGoal: state.settings.dailyQBankGoal,
            cardsDue: due,
            upcoming: upcoming,
            tasksDone: todayTasks?.filter(\.done).count,
            tasksTotal: todayTasks?.count,
            tasks: widgetTasks,
            subjects: subjects,
            pace: PlanWidgetBuilder.pace(state, now: now)
        )
        do {
            try PlanWidgetSnapshotStore.write(snapshot)
            WidgetCenter.shared.reloadAllTimelines()
        } catch {
            log.error("Plan widget snapshot not written: \(error)")
        }
    }

    /// Flashcard counts for every tag-backed subject. Subjects without cards
    /// are left out, so the widget draws no flashcard ring for them.
    public static func widgetCardCounts(_ syllabus: PlanSyllabus) async -> [String: PlanWidgetCards] {
        @Dependency(\.planDataClient) var client
        var result: [String: PlanWidgetCards] = [:]
        for subject in syllabus.subjects {
            guard let query = subject.cardQuery else { continue }
            do {
                let total = try await client.countCards(query)
                guard total > 0 else { continue }
                let seen = try await client.countCards("\(query) -is:new")
                let review = try await client.countCards("\(query) is:review")
                result[subject.id] = PlanWidgetCards(total: total, seen: seen, review: review)
            } catch {
                log.error("Widget card counts failed for \(subject.name): \(error)")
            }
        }
        return result
    }

    /// Reloads everything the Vitals widgets show — plan, tasks, subject
    /// colours and flashcard counts — and writes the snapshot. Called when
    /// the app comes forward and after reviews and syncs.
    public static func refreshWidgets() async {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
        await applyPendingMarks()
        guard let state = try? await load() else { return }
        let tasks = try? await PlanTaskRepository.load()
        let tags = await loadSubjectTags()
        let cards = await widgetCardCounts(state.syllabus)
        writeWidgetSnapshot(state, tasks: tasks, tags: tags, cards: cards)
    }

    /// Days with card reviews in the last week, from the deck widget snapshot.
    public static func reviewActiveDays(calendar: Calendar = .current, now: Date = Date()) -> Set<Date> {
        guard let snapshot = WidgetSnapshotStore.read(deckId: 0) else { return [] }
        var days = Set<Date>()
        let base = calendar.startOfDay(for: snapshot.snapshotDate)
        for (index, count) in snapshot.lastSevenDays.enumerated() where count > 0 {
            if let day = calendar.date(byAdding: .day, value: index - 6, to: base) {
                days.insert(day)
            }
        }
        return days
    }

    // MARK: - Intents and deep links

    /// Marks the next item of `kind` in syllabus order. Returns what was marked.
    public static func markNext(_ kind: PlanItemKind) async throws -> PlanNextItem? {
        var state = try await load()
        guard let next = PlanMath.next(in: state, preferring: kind) else { return nil }
        state.progress = try await setDone(kind, chapterID: next.chapterID, done: true)
        writeWidgetSnapshot(state)
        return next
    }

    /// Saves marks made from widgets or the Live Activity while the app
    /// wasn't running. Coalesces concurrent callers and retains marks on
    /// error so a locked-device or cancelled read cannot drop them.
    @discardableResult
    public static func applyPendingMarks() async -> Bool {
        await PendingMarksDrain.shared.run()
    }

    fileprivate static func performPendingMarksDrain() async -> Bool {
        let taskTicks = await applyPendingTaskTicks()
        let marks = PlanPendingMarks.load()
        guard !marks.isEmpty else { return taskTicks }
        do {
            try await updateProgress { progress in
                for mark in marks {
                    var p = progress[mark.chapterID]
                    if !p.isDone(mark.kind) { p.set(mark.kind, done: true, at: mark.date) }
                    if mark.kind == .qbank, p.video == nil { p.set(.video, done: true, at: mark.date) }
                    progress[mark.chapterID] = p
                }
            }
            PlanPendingMarks.remove(marks)
            return true
        } catch {
            log.error("Pending widget marks not saved: \(error)")
            return taskTicks
        }
    }

    /// Saves custom tasks ticked from the Tasks widget or Live Activity.
    private static func applyPendingTaskTicks() async -> Bool {
        let ticks = PlanPendingTasks.load()
        guard !ticks.isEmpty else { return false }
        var settled: [PlanPendingTaskDone] = []
        for tick in ticks {
            do {
                _ = try await PlanTaskRepository.setCustomDone(id: tick.taskID, done: true)
                settled.append(tick)
            } catch {
                log.error("Widget task tick not saved: \(error)")
            }
        }
        if !settled.isEmpty {
            PlanPendingTasks.remove(settled)
        }
        return !settled.isEmpty
    }

    /// Marks a specific chapter item, from a widget or notification link.
    public static func mark(chapterID: String, kind: PlanItemKind) async throws {
        var state = try await load()
        if kind == .qbank, state.progress[chapterID].video == nil {
            _ = try await setDone(.video, chapterID: chapterID, done: true)
        }
        state.progress = try await setDone(kind, chapterID: chapterID, done: true)
        writeWidgetSnapshot(state)
    }
}

private actor PendingMarksDrain {
    static let shared = PendingMarksDrain()
    private var inFlight: Task<Bool, Never>?

    func run() async -> Bool {
        if let existing = inFlight {
            return await existing.value
        }
        let task = Task { await PlanRepository.performPendingMarksDrain() }
        inFlight = task
        let result = await task.value
        inFlight = nil
        return result
    }
}
