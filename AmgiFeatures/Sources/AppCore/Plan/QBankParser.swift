//
//  QBankParser.swift
//  AppCore
//
//  Turns text recognised from QBank answer-screen screenshots into
//  questions, and questions into flashcard HTML. Pure logic: the screen
//  reading itself (Vision, image cropping) lives in PlanFeature.
//
//  Layout handled (Marrow review screen):
//    N. Question stem …            ← question start
//    [image]                       ← question image (image-based questions)
//    ✗ A. Option [31%]             ← red mark: the option you chose
//      B. Option [11%]
//    ✓ D. Option [44%]             ← green: the correct answer
//    44% of the people got this right
//    © Marrow QBank … MCQID MB6588 / email      (dropped)
//    explanation paragraphs, bullets, images
//    #ImageBased #recentNEET
//    Report error   Share MCQ                    (dropped)
//    MCQ ID: MB6588
//    Reference / book, page …
//

public import Foundation

// MARK: - Input

public struct ScanLine: Sendable, Equatable {
    public var text: String
    /// Drawn in green (Marrow's correct answer).
    public var isGreen: Bool
    /// Has a red mark next to it (the option you picked, when wrong).
    public var hasRedMark: Bool
    /// Position within its screenshot, in points from the top.
    public var top: Double
    public var height: Double

    public init(text: String, isGreen: Bool = false, hasRedMark: Bool = false, top: Double = 0, height: Double = 20) {
        self.text = text
        self.isGreen = isGreen
        self.hasRedMark = hasRedMark
        self.top = top
        self.height = height
    }
}

public enum ScanBlock: Sendable, Equatable {
    case line(ScanLine)
    /// A picture cropped from the screenshot, saved under `file`.
    case image(file: String, touchesTop: Bool, touchesBottom: Bool)
    /// Where one screenshot ends and the next begins.
    case pageBreak(overlapped: Bool)
}

// MARK: - Output

public enum ExplanationPart: Sendable, Equatable {
    case paragraph(String)
    case bullet(String)
    case image(String)
}

public enum QBankCardStyle: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Question (and image) on the front, answer on the back.
    case recall
    /// Question with all four options on the front.
    case mcq

    public var id: String { rawValue }
    public var title: String { self == .recall ? "Recall" : "MCQ" }
}

public struct ParsedQuestion: Sendable, Equatable, Identifiable {
    public var id = UUID()
    public var number: Int?
    public var stem: String = ""
    public var questionImages: [String] = []
    public var options: [String] = []
    public var correctIndex: Int?
    public var chosenIndex: Int?
    public var percentRight: Int?
    public var explanation: [ExplanationPart] = []
    public var hashtags: [String] = []
    public var mcqID: String?
    public var reference: String?
    /// Built from screenshots that didn't overlap: the join may be wrong.
    public var uncertainJoin = false

    public init() {}

    public var correctAnswer: String? {
        correctIndex.flatMap { options.indices.contains($0) ? options[$0] : nil }
    }

    public var isImageQuestion: Bool {
        if !questionImages.isEmpty { return true }
        if hashtags.contains(where: { $0.lowercased() == "imagebased" }) { return true }
        let s = stem.lowercased()
        return ["x-ray", "xray", "ecg", "ct scan", "mri", "image", "given below", "shown below", "photograph", "radiograph"].contains { s.contains($0) }
    }

    /// "Except" / "incorrectly matched" questions only make sense next to
    /// their options, so they default to the MCQ style.
    public var needsOptions: Bool {
        let s = stem.lowercased()
        let patterns = ["except", "not true", "incorrect", "false", "wrongly", "not seen", "least likely",
                        "not a feature", "not associated", "all of the following", "not used", "not a cause", "not correct", "odd one"]
        return patterns.contains { s.contains($0) }
    }

    public var suggestedStyle: QBankCardStyle { needsOptions ? .mcq : .recall }

    public var isUsable: Bool { !stem.isEmpty || !questionImages.isEmpty }

    /// Every image file the question refers to.
    public var allImages: [String] {
        questionImages + explanation.compactMap { part -> String? in
            if case .image(let file) = part { return file }
            return nil
        }
    }

    /// Plain text of the explanation, for search and condensing.
    public var explanationText: String {
        explanation.compactMap { part -> String? in
            switch part {
            case .paragraph(let t): return t
            case .bullet(let t): return "• " + t
            case .image: return nil
            }
        }.joined(separator: "\n")
    }
}

// MARK: - Parser

public enum QBankParser {
    static func normalise(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Joins screenshots in order, dropping lines repeated where one scrolled
    /// screenshot overlaps the next. Marks the break as overlapped or not.
    public static func stitch(_ pages: [[ScanBlock]]) -> [ScanBlock] {
        var result: [ScanBlock] = []
        for page in pages {
            guard !result.isEmpty else {
                result = page
                continue
            }
            let tail = result.suffix(40).compactMap { block -> String? in
                if case .line(let l) = block { return normalise(l.text) }
                return nil
            }.filter { !$0.isEmpty }
            let pageLines = page.enumerated().compactMap { index, block -> (Int, String)? in
                if case .line(let l) = block {
                    let n = normalise(l.text)
                    return n.isEmpty ? nil : (index, n)
                }
                return nil
            }
            // Find the longest run at the start of `page` that repeats the
            // end of what we have.
            var skipThrough = -1
            var bestRun = 0
            if let first = pageLines.first {
                for start in tail.indices where tail[start] == first.1 {
                    var run = 0
                    while start + run < tail.count, run < pageLines.count, tail[start + run] == pageLines[run].1 {
                        run += 1
                    }
                    // A real overlap runs to the end of the tail.
                    if start + run == tail.count, run > bestRun {
                        bestRun = run
                        skipThrough = pageLines[run - 1].0
                    }
                }
            }
            let overlapped = bestRun >= 1 && (bestRun >= 2 || pageLines.count == 1)
            result.append(.pageBreak(overlapped: overlapped))
            if overlapped {
                var rest = Array(page[(skipThrough + 1)...])
                // A picture cut at the bottom of one screenshot and continued at
                // the top of the next is kept once: the later, fuller piece.
                if case .image(_, _, true)? = lastNonBreak(result),
                   case .image(_, true, _)? = rest.first {
                    removeLastImage(&result)
                } else if case .image(_, true, _)? = rest.first, case .image? = lastNonBreak(result) {
                    rest.removeFirst()
                }
                result.append(contentsOf: rest)
            } else {
                result.append(contentsOf: page)
            }
        }
        return result
    }

    private static func lastNonBreak(_ blocks: [ScanBlock]) -> ScanBlock? {
        blocks.last { block in
            if case .pageBreak = block { return false }
            return true
        }
    }

    private static func removeLastImage(_ blocks: inout [ScanBlock]) {
        if let i = blocks.lastIndex(where: { block in
            if case .image = block { return true }
            return false
        }) {
            blocks.remove(at: i)
        }
    }

    // Line patterns.
    nonisolated(unsafe) private static let questionStart = try! NSRegularExpression(pattern: #"^\s*(\d{1,3})\s*[.)]\s+(\S.*)$"#)
    nonisolated(unsafe) private static let option = try! NSRegularExpression(pattern: #"^[^A-Za-z0-9]{0,4}([A-Da-d])\s*[.)]\s*(\S.*)$"#)
    nonisolated(unsafe) private static let percentSuffix = try! NSRegularExpression(pattern: #"\s*[\[\(\{]?\s*\d{1,3}\s*%\s*[\]\)\}]?\s*$"#)
    nonisolated(unsafe) private static let peopleRight = try! NSRegularExpression(pattern: #"(\d{1,3})\s*%\s*of\s*the\s*people"#, options: .caseInsensitive)
    nonisolated(unsafe) private static let mcqID = try! NSRegularExpression(pattern: #"MCQ\s*ID[:\s]*([A-Z]{1,3}\d{3,})"#, options: .caseInsensitive)
    nonisolated(unsafe) private static let statusTime = try! NSRegularExpression(pattern: #"^\d{1,2}:\d{2}\s*(am|pm)?\b"#, options: .caseInsensitive)
    nonisolated(unsafe) private static let tabs = try! NSRegularExpression(pattern: #"^(\d+\s*-\s*\d+\s*){2,}$"#)

    private static func match(_ re: NSRegularExpression, _ s: String) -> [String]? {
        let range = NSRange(s.startIndex..., in: s)
        guard let m = re.firstMatch(in: s, range: range) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            Range(m.range(at: i), in: s).map { String(s[$0]) } ?? ""
        }
    }

    static func stripPercent(_ s: String) -> String {
        let range = NSRange(s.startIndex..., in: s)
        return percentSuffix.stringByReplacingMatches(in: s, range: range, withTemplate: "")
            .trimmingCharacters(in: .whitespaces)
    }

    /// Lines that are app chrome, watermarks or links, never content.
    public static func isNoise(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespaces)
        let l = s.lowercased()
        if s.isEmpty { return true }
        if l.contains("@") && !l.contains(" ") { return true }
        if l.contains("@") && l.contains(".com") { return true }
        if s.hasPrefix("©") || l.contains("marrow qbank") || l.contains("mcqid") { return true }
        if l.contains("image attribution") || l.contains("report error") || l.contains("share mcq") { return true }
        if l == "review" || l == "reference" || l == "references" { return false }
        if match(statusTime, s) != nil && s.count < 16 { return true }
        if match(tabs, s) != nil { return true }
        return false
    }

    private static func isOption(_ s: String) -> (index: Int, text: String)? {
        guard let m = match(option, s) else { return nil }
        let letter = m[1].uppercased()
        guard let index = ["A", "B", "C", "D"].firstIndex(of: letter) else { return nil }
        let text = stripPercent(m[2])
        return text.isEmpty ? nil : (index, text)
    }

    /// Whether an "N." line at `index` starts a question: options must follow
    /// before the explanation begins.
    private static func startsQuestion(_ blocks: [ScanBlock], at index: Int) -> Bool {
        var seen = 0
        for block in blocks[(index + 1)...] {
            guard case .line(let l) = block else { continue }
            if isOption(l.text) != nil { return true }
            if match(peopleRight, l.text) != nil { return false }
            seen += 1
            if seen > 8 { return false }
        }
        return false
    }

    private enum Phase { case seeking, stem, options, explanation, footer, reference }

    public static func parse(_ blocks: [ScanBlock]) -> [ParsedQuestion] {
        var questions: [ParsedQuestion] = []
        var current: ParsedQuestion?
        var phase = Phase.seeking
        var lastLine: ScanLine?
        var pendingBreakUncertain = false

        func finish() {
            if var q = current, q.isUsable {
                q.stem = q.stem.replacingOccurrences(of: #"[_\s]{3,}$"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces)
                questions.append(q)
            }
            current = nil
        }

        func addExplanationText(_ line: ScanLine) {
            var text = line.text.trimmingCharacters(in: .whitespaces)
            let bulletMarks: Set<Character> = ["•", "·", "▪", "◦", "●", "-", "–", "*"]
            if let first = text.first, bulletMarks.contains(first) {
                text = String(text.dropFirst()).trimmingCharacters(in: .whitespaces)
                current?.explanation.append(.bullet(text))
                return
            }
            let gap = lastLine.map { line.top - ($0.top + $0.height) } ?? 999
            let continues = lastLine != nil && gap >= 0 && gap < line.height * 0.9
            if continues, let last = current?.explanation.last {
                switch last {
                case .paragraph(let p):
                    let index = (current?.explanation.count ?? 1) - 1
                    current?.explanation[index] = .paragraph(join(p, text))
                    return
                case .bullet(let b):
                    let index = (current?.explanation.count ?? 1) - 1
                    current?.explanation[index] = .bullet(join(b, text))
                    return
                case .image:
                    break
                }
            }
            current?.explanation.append(.paragraph(text))
        }

        for (index, block) in blocks.enumerated() {
            switch block {
            case .pageBreak(let overlapped):
                if !overlapped { pendingBreakUncertain = true }
                lastLine = nil
                continue

            case .image(let file, _, _):
                guard current != nil else { continue }
                switch phase {
                case .stem: current?.questionImages.append(file)
                case .options, .explanation: current?.explanation.append(.image(file)); phase = .explanation
                default: break
                }
                lastLine = nil
                continue

            case .line(let line):
                let text = line.text.trimmingCharacters(in: .whitespaces)
                // The watermark ("© Marrow QBank … MCQID MB6588") carries the ID.
                if text.contains("©") || text.lowercased().contains("marrow qbank") {
                    if let id = text.range(of: #"MB\d{3,}"#, options: .regularExpression), current?.mcqID == nil {
                        current?.mcqID = String(text[id])
                    }
                    lastLine = nil
                    continue
                }
                // The footer ("MCQ ID: MB6588") ends the question's body.
                if let m = match(mcqID, text) {
                    if current?.mcqID == nil { current?.mcqID = m[1].uppercased() }
                    if phase != .seeking { phase = .footer }
                    lastLine = line
                    continue
                }
                if let m = match(peopleRight, text) {
                    current?.percentRight = Int(m[1])
                    phase = .explanation
                    lastLine = nil
                    continue
                }
                if text.lowercased().contains("mcqid") || text.contains("©") {
                    if let id = text.range(of: #"MB\d{3,}"#, options: .regularExpression) {
                        if current?.mcqID == nil { current?.mcqID = String(text[id]) }
                    }
                    lastLine = nil
                    continue
                }
                if isNoise(text) { continue }

                // A new question.
                if let m = match(questionStart, text), isOption(text) == nil,
                   phase != .stem, startsQuestion(blocks, at: index) {
                    finish()
                    var q = ParsedQuestion()
                    q.number = Int(m[1])
                    q.stem = m[2]
                    if pendingBreakUncertain { pendingBreakUncertain = false }
                    current = q
                    phase = .stem
                    lastLine = line
                    continue
                }
                guard current != nil else { lastLine = line; continue }
                if pendingBreakUncertain, phase != .seeking {
                    current?.uncertainJoin = true
                    pendingBreakUncertain = false
                }

                if phase == .stem || phase == .options, let opt = isOption(text) {
                    while current!.options.count < opt.index { current!.options.append("") }
                    if current!.options.count == opt.index { current!.options.append(opt.text) }
                    else { current!.options[opt.index] = opt.text }
                    if line.isGreen { current?.correctIndex = opt.index }
                    if line.hasRedMark, !line.isGreen { current?.chosenIndex = opt.index }
                    phase = .options
                    lastLine = line
                    continue
                }

                switch phase {
                case .stem:
                    let stem = current?.stem ?? ""
                    current?.stem = join(stem, text)
                case .options:
                    // A wrapped option continues the last one.
                    if let lastIndex = current?.options.indices.last {
                        let previous = current?.options[lastIndex] ?? ""
                        current?.options[lastIndex] = stripPercent(join(previous, text))
                        if line.isGreen { current?.correctIndex = lastIndex }
                    }
                case .explanation:
                    if text.hasPrefix("#") {
                        let tags = text.split(separator: " ").filter { $0.hasPrefix("#") }.map { String($0.dropFirst()) }
                        current?.hashtags.append(contentsOf: tags.filter { !$0.isEmpty })
                        phase = .footer
                    } else if text.lowercased() == "reference" || text.lowercased() == "references" {
                        phase = .reference
                    } else {
                        addExplanationText(line)
                    }
                case .footer:
                    if text.lowercased() == "reference" || text.lowercased() == "references" {
                        phase = .reference
                    } else if text.hasPrefix("#") {
                        let tags = text.split(separator: " ").filter { $0.hasPrefix("#") }.map { String($0.dropFirst()) }
                        current?.hashtags.append(contentsOf: tags.filter { !$0.isEmpty })
                    }
                case .reference:
                    let reference = current?.reference ?? ""
                    current?.reference = join(reference, text)
                case .seeking:
                    break
                }
                lastLine = line
            }
        }
        finish()
        return questions
    }

    static func join(_ a: String, _ b: String) -> String {
        if a.isEmpty { return b }
        if a.hasSuffix("-") { return String(a.dropLast()) + b }
        return a + " " + b
    }
}

// MARK: - Cards

public struct QBankCardOptions: Sendable, Equatable {
    public var style: QBankCardStyle
    public var reverseImageCard: Bool
    /// A shortened explanation to show above the full one, if any.
    public var condensed: String?

    public init(style: QBankCardStyle, reverseImageCard: Bool = false, condensed: String? = nil) {
        self.style = style
        self.reverseImageCard = reverseImageCard
        self.condensed = condensed
    }
}

public enum QBankCardBuilder {
    static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    static let letters = ["A", "B", "C", "D"]

    private static func img(_ file: String) -> String {
        #"<div style="margin:8px 0"><img src="\#(esc(file))" style="max-width:100%;border-radius:6px"></div>"#
    }

    private static func optionsHTML(_ q: ParsedQuestion, highlight: Bool) -> String {
        let items = q.options.enumerated().map { i, text -> String in
            let letter = letters.indices.contains(i) ? letters[i] : "\(i + 1)"
            if highlight, i == q.correctIndex {
                return #"<div style="padding:4px 8px;margin:3px 0;border-radius:6px;background:rgba(52,168,83,.15);color:#2e7d32;font-weight:600">✓ \#(letter). \#(esc(text))</div>"#
            }
            return #"<div style="padding:4px 8px;margin:3px 0">\#(letter). \#(esc(text))</div>"#
        }
        return items.joined()
    }

    private static func explanationHTML(_ parts: [ExplanationPart]) -> String {
        var html = ""
        var inList = false
        for part in parts {
            if case .bullet = part {} else if inList { html += "</ul>"; inList = false }
            switch part {
            case .paragraph(let t): html += "<p style=\"margin:6px 0\">\(esc(t))</p>"
            case .bullet(let t):
                if !inList { html += "<ul style=\"margin:4px 0;padding-left:20px\">"; inList = true }
                html += "<li>\(esc(t))</li>"
            case .image(let f): html += img(f)
            }
        }
        if inList { html += "</ul>" }
        return html
    }

    /// (front, back) HTML for the main card, plus a reverse card for image
    /// questions when asked for.
    public static func cards(for q: ParsedQuestion, options: QBankCardOptions) -> [(front: String, back: String)] {
        var front = #"<div style="text-align:left">"#
        front += "<div style=\"font-weight:600;margin-bottom:6px\">\(esc(q.stem))</div>"
        front += q.questionImages.map(img).joined()
        if options.style == .mcq { front += optionsHTML(q, highlight: false) }
        front += "</div>"

        var back = #"<div style="text-align:left">"#
        if let answer = q.correctAnswer, let i = q.correctIndex {
            back += #"<div style="font-size:1.15em;font-weight:700;color:#2e7d32;margin:6px 0">✓ \#(letters.indices.contains(i) ? letters[i] + ". " : "")\#(esc(answer))</div>"#
        }
        if let chosen = q.chosenIndex, chosen != q.correctIndex, q.options.indices.contains(chosen) {
            back += #"<div style="color:#c62828;font-size:.9em;margin-bottom:6px">You answered \#(letters[min(chosen, 3)]). \#(esc(q.options[chosen]))</div>"#
        }
        if let condensed = options.condensed, !condensed.isEmpty {
            back += #"<div style="background:rgba(0,109,220,.08);border-radius:8px;padding:8px;margin:8px 0">\#(esc(condensed).replacingOccurrences(of: "\n", with: "<br>"))</div>"#
        }
        back += explanationHTML(q.explanation)
        if let ref = q.reference, !ref.isEmpty {
            back += #"<div style="color:#888;font-size:.8em;margin-top:8px">Source: \#(esc(ref))</div>"#
        }
        back += "</div>"

        var result: [(front: String, back: String)] = [(front, back)]
        if options.reverseImageCard, q.isImageQuestion, !q.questionImages.isEmpty, let answer = q.correctAnswer {
            let rFront = "<div style=\"font-weight:600\">\(esc(answer)) — typical image appearance?</div>"
            var rBack = q.questionImages.map(img).joined()
            if let first = q.explanation.first(where: { if case .paragraph = $0 { true } else { false } }),
               case .paragraph(let text) = first {
                rBack += "<p>\(esc(text))</p>"
            }
            result.append((rFront, rBack))
        }
        return result
    }

    /// Tags for a question's cards.
    public static func tags(for q: ParsedQuestion, chapterTag: String?) -> [String] {
        var tags = ["QBank_extra"]
        if let chapterTag { tags.append(chapterTag) }
        if let id = q.mcqID { tags.append("QBank_extra::id::\(id)") }
        if let p = q.percentRight, p < 40 { tags.append("QBank_extra::hard") }
        for h in q.hashtags {
            let clean = h.filter { $0.isLetter || $0.isNumber || $0 == "_" }
            if !clean.isEmpty { tags.append("QBank_extra::\(clean)") }
        }
        return tags
    }

    /// Words to look for in existing cards when suggesting a chapter.
    public static func searchTerms(for q: ParsedQuestion) -> [String] {
        var terms: [String] = []
        if let answer = q.correctAnswer {
            let cleaned = answer.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            if cleaned.count >= 4 { terms.append(cleaned) }
        }
        return terms
    }
}
