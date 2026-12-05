//
//  QBankImportModel.swift
//  PlanFeature
//
//  Screenshots in, flashcards out: reads screenshots, splits them into
//  questions, suggests a chapter for each, and adds the cards.
//

import AnkiClients
import AnkiKit
import AppCore
import AppShared
import Dependencies
import Foundation
import Observation
import OSLog
#if canImport(FoundationModels)
import FoundationModels
#endif

struct ImportChapterTarget: Equatable {
    var chapterID: String?
    var subjectName: String = ""
    var systemName: String = ""
    var chapterName: String = ""

    var isEmpty: Bool {
        chapterID == nil
            && subjectName.trimmingCharacters(in: .whitespaces).isEmpty
            && systemName.trimmingCharacters(in: .whitespaces).isEmpty
            && chapterName.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var displayLabel: String? {
        let parts = [subjectName, systemName, chapterName]
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " › ")
    }
}

struct ImportItem: Identifiable {
    var id: UUID { question.id }
    var question: ParsedQuestion
    var chapterID: String?
    var customSubject: String = ""
    var customSystem: String = ""
    var customChapter: String = ""
    var style: QBankCardStyle
    var reverse: Bool
    var include = true
    /// The correct answer already appears in cards from your notes.
    var maybeInNotes = false
    /// This MCQ ID was imported before.
    var duplicate = false

    var target: ImportChapterTarget {
        get {
            ImportChapterTarget(
                chapterID: chapterID,
                subjectName: customSubject,
                systemName: customSystem,
                chapterName: customChapter
            )
        }
        set {
            chapterID = newValue.chapterID
            customSubject = newValue.subjectName
            customSystem = newValue.systemName
            customChapter = newValue.chapterName
        }
    }
}

/// Device-local preferences for importing.
struct QBankImportSettings: Codable, Equatable {
    var reverseImageCards = false
    var condense = false

    private static let key = "vitals.qbank.settings"

    static func load() -> QBankImportSettings {
        guard let data = AppGroup.defaults.data(forKey: key),
              let value = try? JSONDecoder().decode(QBankImportSettings.self, from: data) else { return QBankImportSettings() }
        return value
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) { AppGroup.defaults.set(data, forKey: Self.key) }
    }
}

@Observable
@MainActor
final class QBankImportModel {
    enum Phase: Equatable {
        case start
        case reading(done: Int, total: Int)
        case review
        case adding(done: Int, total: Int)
        case finished(added: Int)
    }

    var phase = Phase.start
    var items: [ImportItem] = []
    var defaultTarget = ImportChapterTarget()
    var settings = QBankImportSettings.load() { didSet { settings.save() } }
    var errorMessage: String?
    var newScreenshotCount: Int?

    /// Picture data by file name, until the cards are saved.
    @ObservationIgnored private var images: [String: Data] = [:]
    @ObservationIgnored private var newestScreenshot: Date?
    @ObservationIgnored @Dependency(\.planDataClient) private var client
    @ObservationIgnored @Dependency(\.mediaClient) private var media
    @ObservationIgnored @Dependency(\.collectionStore) private var store

    let plan: PlanModel

    init(plan: PlanModel) {
        self.plan = plan
    }

    static var canCondense: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26, *) {
            if case .available = SystemLanguageModel.default.availability { return true }
        }
        #endif
        return false
    }

    func imageData(_ file: String) -> Data? { images[file] }

    // MARK: Reading

    func countNewScreenshots() async {
        guard await ScreenshotLibrary.requestAccess() else {
            newScreenshotCount = nil
            return
        }
        newScreenshotCount = ScreenshotLibrary.newScreenshots(since: ScreenshotLibrary.lastImport).count
    }

    func readNewScreenshots() async {
        guard await ScreenshotLibrary.requestAccess() else {
            errorMessage = "Allow photo access in Settings › Vitals to read new screenshots."
            return
        }
        let assets = ScreenshotLibrary.newScreenshots(since: ScreenshotLibrary.lastImport)
        guard !assets.isEmpty else {
            errorMessage = "No new screenshots since your last import."
            return
        }
        newestScreenshot = assets.compactMap(\.creationDate).max()
        var datas: [Data] = []
        for asset in assets {
            if let data = await ScreenshotLibrary.data(for: asset) { datas.append(data) }
        }
        await read(datas)
    }

    /// Screenshots in the order they were taken.
    func read(_ datas: [Data]) async {
        guard !datas.isEmpty else { return }
        errorMessage = nil
        phase = .reading(done: 0, total: datas.count)
        var pages: [[ScanBlock]] = []
        for (i, data) in datas.enumerated() {
            do {
                let page = try await QuestionScanner.scan(data)
                pages.append(page.blocks)
                images.merge(page.images) { a, _ in a }
            } catch {
                Log.plan.error("Scan failed: \(error)")
            }
            phase = .reading(done: i + 1, total: datas.count)
        }
        let questions = QBankParser.parse(QBankParser.stitch(pages))
        var newItems: [ImportItem] = []
        for q in questions {
            var item = ImportItem(
                question: q,
                chapterID: nil,
                style: q.suggestedStyle,
                reverse: settings.reverseImageCards && q.isImageQuestion
            )
            await suggest(&item)
            if !defaultTarget.isEmpty {
                item.target = defaultTarget
            } else if let id = item.chapterID, let loc = plan.state.syllabus.location(of: id) {
                item.customSubject = loc.subject.name
                item.customSystem = loc.system.name
                item.customChapter = loc.chapter.name
            }
            newItems.append(item)
        }
        items.append(contentsOf: newItems)
        if defaultTarget.isEmpty, let first = newItems.first {
            defaultTarget = first.target
        }
        phase = .review
        if questions.isEmpty {
            errorMessage = "No questions found. Screenshots need the question number and the A–D options in view."
        }
    }

    /// Fills in a suggested chapter, the "maybe in your notes" warning and
    /// the duplicate check.
    private func suggest(_ item: inout ImportItem) async {
        let q = item.question
        if let id = q.mcqID {
            let existing = (try? await client.countCards("\"tag:QBank_extra::id::\(id)\"")) ?? 0
            item.duplicate = existing > 0
            if item.duplicate { item.include = false }
        }
        let chapterTags = Set(plan.state.syllabus.allChapters.compactMap(\.tag))
        var votes: [String: Int] = [:]
        if let answer = QBankCardBuilder.searchTerms(for: q).first {
            let term = Self.searchSafe(answer)
            if !term.isEmpty, let tagLists = try? await client.noteTags("\"\(term)\" -tag:QBank_extra", 25) {
                for list in tagLists {
                    for tag in list.split(separator: " ").map(String.init) where chapterTags.contains(tag) {
                        votes[tag, default: 0] += 1
                    }
                }
                // A distinctive word from the question as well as the answer
                // suggests the fact is already in your cards.
                if let keyword = Self.keyword(in: q.stem) {
                    let both = (try? await client.countCards("\"\(term)\" \"\(Self.searchSafe(keyword))\" -tag:QBank_extra")) ?? 0
                    item.maybeInNotes = both > 0
                }
            }
        }
        if let best = votes.max(by: { $0.value < $1.value })?.key,
           let chapter = plan.state.syllabus.allChapters.first(where: { $0.tag == best }) {
            item.chapterID = chapter.id
        } else {
            item.chapterID = lastChapterID ?? plan.nextVideo?.chapterID
        }
    }

    private var lastChapterID: String? {
        get { AppGroup.defaults.string(forKey: "vitals.qbank.lastChapter") }
        set { AppGroup.defaults.set(newValue, forKey: "vitals.qbank.lastChapter") }
    }

    static func searchSafe(_ s: String) -> String {
        String(s.map { "\"*_:\\()".contains($0) ? " " : $0 })
            .trimmingCharacters(in: .whitespaces)
    }

    private static let stopwords: Set<String> = [
        "following", "identify", "diagnosis", "true", "false", "except", "regarding", "patient", "presents",
        "which", "about", "given", "below", "image", "shown", "these", "those", "there", "their", "correct",
        "incorrect", "matched", "statement", "statements", "feature", "features", "associated", "likely",
    ]

    static func keyword(in stem: String) -> String? {
        stem.split(whereSeparator: { !$0.isLetter && $0 != "-" })
            .map(String.init)
            .filter { $0.count >= 7 && !stopwords.contains($0.lowercased()) }
            .max(by: { $0.count < $1.count })
    }

    // MARK: Editing

    func setChapterForAll(_ chapterID: String?) {
        var target = ImportChapterTarget(chapterID: chapterID)
        if let chapterID, let loc = plan.state.syllabus.location(of: chapterID) {
            target.subjectName = loc.subject.name
            target.systemName = loc.system.name
            target.chapterName = loc.chapter.name
        }
        applyTargetToAll(target)
    }

    func applyTargetToAll(_ target: ImportChapterTarget) {
        defaultTarget = target
        for i in items.indices where items[i].include {
            items[i].target = target
        }
    }

    func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
    }

    func addTyped(_ item: ImportItem) {
        items.append(item)
        phase = .review
    }

    func storeImage(_ data: Data) -> String {
        let file = "vitals-qb-\(UUID().uuidString.prefix(12)).jpg"
        images[file] = data
        return file
    }

    var includedCount: Int { items.filter(\.include).count }

    // MARK: Adding

    func addAll() async {
        let chosen = items.filter(\.include)
        guard !chosen.isEmpty else { return }
        phase = .adding(done: 0, total: chosen.count)
        var added = 0
        for (i, item) in chosen.enumerated() {
            do {
                try await add(item)
                added += 1
            } catch {
                Log.plan.error("Adding question failed: \(error)")
                errorMessage = error.localizedDescription
            }
            phase = .adding(done: i + 1, total: chosen.count)
        }
        if let last = chosen.last?.chapterID { lastChapterID = last }
        ScreenshotLibrary.lastImport = max(newestScreenshot ?? Date(), ScreenshotLibrary.lastImport ?? .distantPast)
        store.invalidateAll()
        items.removeAll { $0.include }
        phase = .finished(added: added)
    }

    private func add(_ item: ImportItem) async throws {
        let q = item.question
        for file in q.allImages {
            if let data = images[file] { try await media.save(data, file) }
        }
        var condensed: String?
        if settings.condense, q.explanationText.count > 280 {
            condensed = await Self.condense(q)
        }
        let location = item.chapterID.flatMap { plan.state.syllabus.location(of: $0) }
        let deck: String
        let chapterTag: String?
        if let location {
            deck = "Vitals QBank extras::\(location.subject.name)::\(location.system.name)"
            chapterTag = location.chapter.tag ?? location.chapter.id
        } else {
            func cleanDeckPart(_ s: String) -> String {
                s.replacingOccurrences(of: "::", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            }
            func cleanTagPart(_ s: String) -> String {
                s.trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "::", with: "_")
                    .split(whereSeparator: { $0.isWhitespace })
                    .joined(separator: "_")
            }
            let subj = cleanDeckPart(item.customSubject)
            let sys = cleanDeckPart(item.customSystem)
            let chap = cleanDeckPart(item.customChapter)
            let deckParts = ["Vitals QBank extras", subj, sys].filter { !$0.isEmpty }
            deck = deckParts.joined(separator: "::")
            let tagParts = [subj, sys, chap].map(cleanTagPart).filter { !$0.isEmpty }
            chapterTag = tagParts.isEmpty ? nil : tagParts.joined(separator: "::")
        }
        let tags = QBankCardBuilder.tags(for: q, chapterTag: chapterTag)
        let cards = QBankCardBuilder.cards(for: q, options: QBankCardOptions(style: item.style, reverseImageCard: item.reverse, condensed: condensed))
        for card in cards {
            try await client.addBasicNote(card.front, card.back, tags, deck)
        }
    }

    static func condense(_ q: ParsedQuestion) async -> String? {
        #if canImport(FoundationModels)
        if #available(iOS 26, *) {
            guard case .available = SystemLanguageModel.default.availability else { return nil }
            let session = LanguageModelSession(instructions: "You condense medical exam explanations into 2 to 4 short bullet points a student can revise from. Keep every fact, drug, sign and number exactly as written. Do not add anything.")
            let prompt = "Question: \(q.stem)\nCorrect answer: \(q.correctAnswer ?? "")\nExplanation:\n\(q.explanationText)"
            return try? await session.respond(to: prompt).content
        }
        #endif
        return nil
    }
}
