//
//  TaskTextParser.swift
//  AppCore
//
//  Reads a task typed in plain words, Todoist-style:
//  "Medicine GIT 01 video today 8am to 10am", "diarrhoea qbank tomorrow 6pm
//  for 1.5h", "Anatomy flashcards 5/12 at 7". Finds the subject (and its
//  tag), system, chapter, kind, day, start time and duration, and what is
//  left over becomes the title.
//

public import Foundation

public struct TaskTextParse: Equatable, Sendable {
    public enum Part: String, Sendable {
        case subject, system, chapter, kind, date, time, duration
    }

    /// A recognised stretch of the text, as character offsets.
    public struct Highlight: Equatable, Sendable {
        public var start: Int
        public var end: Int
        public var part: Part
    }

    public var tagID: String?
    public var subjectID: String?
    public var systemID: String?
    /// Matching chapters. One means the chapter is settled; more means the
    /// text fits several (chapter numbers restart in every system).
    public var chapterIDs: [String] = []
    public var kind: PlanItemKind?
    public var day: Date?
    public var startMinutes: Int?
    public var durationMinutes: Int?
    /// The words nothing else claimed, in the user's spelling.
    public var leftover: String = ""
    public var highlights: [Highlight] = []
    public var wantsNextFreeSlot: Bool = false

    public init() {}

    public var chapterID: String? { chapterIDs.count == 1 ? chapterIDs[0] : nil }
    public var isEmpty: Bool { highlights.isEmpty }
}

public enum TaskTextParser {
    public static func parse(
        _ text: String,
        syllabus: PlanSyllabus,
        tags: SubjectTagList,
        defaultSubjectID: String? = nil,
        defaultSystemID: String? = nil,
        defaultKind: PlanItemKind? = nil,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> TaskTextParse {
        var p = Parsing(text: text, now: now, calendar: calendar)
        p.times()
        p.freeSlot()
        p.durations()
        p.dates()
        p.kinds()
        p.subject(tags: tags, syllabus: syllabus)
        p.system(syllabus: syllabus, tags: tags, fallbackSubjectID: defaultSubjectID)
        p.chapter(
            syllabus: syllabus,
            tags: tags,
            fallbackSubjectID: defaultSubjectID,
            fallbackSystemID: defaultSystemID,
            fallbackKind: defaultKind
        )
        return p.result()
    }

    /// Short names typed for systems, mapped to a fragment of the real name.
    static let systemAliases: [String: String] = [
        "git": "gastro", "gi": "gastro", "gut": "gastro",
        "cvs": "cardio", "cardiac": "cardio", "heart": "cardio",
        "resp": "pulmo", "rs": "pulmo", "respiratory": "pulmo", "lung": "pulmo", "lungs": "pulmo", "pulm": "pulmo",
        "renal": "nephro", "kidney": "nephro",
        "cns": "neuro", "neuro": "neuro",
        "endo": "endocrin",
        "haem": "hemat", "heme": "hemat", "hem": "hemat", "haemat": "hemat", "blood": "hemat",
        "rheum": "rheumat",
        "id": "infect",
        "liver": "hepat", "hepato": "hepat",
        "abg": "acid",
        "obs": "obstet", "gyn": "gyn", "gynae": "gyn",
    ]

    static let stopwords: Set<String> = [
        "the", "and", "of", "for", "from", "to", "on", "at", "in", "do", "study", "studying",
        "watch", "revise", "read", "plan", "a", "an", "with", "my", "chapter", "ch", "chap", "till", "until",
    ]
}

// MARK: - Parsing state

private struct Token {
    var text: String
    var start: Int
    var end: Int
    /// Lowercased, outer punctuation trimmed.
    var word: String
}

private struct Parsing {
    let text: String
    let now: Date
    let calendar: Calendar
    var tokens: [Token] = []
    var claimed: [TaskTextParse.Part?] = []
    var out = TaskTextParse()

    init(text: String, now: Date, calendar: Calendar) {
        self.text = text
        self.now = now
        self.calendar = calendar
        var offset = 0
        var current = ""
        var start = 0
        for ch in text {
            if ch.isWhitespace {
                if !current.isEmpty { tokens.append(Self.token(current, start: start)) }
                current = ""
            } else {
                if current.isEmpty { start = offset }
                current.append(ch)
            }
            offset += 1
        }
        if !current.isEmpty { tokens.append(Self.token(current, start: start)) }
        claimed = Array(repeating: nil, count: tokens.count)
    }

    static func token(_ s: String, start: Int) -> Token {
        let word = s.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ",;!?()\"'"))
        let trimmed = word.hasSuffix(".") && !word.hasSuffix("m.") ? String(word.dropLast()) : word
        return Token(text: s, start: start, end: start + s.count, word: trimmed)
    }

    func free(_ i: Int) -> Bool { i >= 0 && i < tokens.count && claimed[i] == nil }
    func word(_ i: Int) -> String? { i >= 0 && i < tokens.count ? tokens[i].word : nil }

    mutating func claim(_ range: ClosedRange<Int>, _ part: TaskTextParse.Part) {
        for i in range where i >= 0 && i < tokens.count { claimed[i] = part }
    }

    /// Claims a connector word ("on", "at", "from", "for") just before `i`.
    mutating func claimConnector(before i: Int, _ words: Set<String>, _ part: TaskTextParse.Part) {
        if free(i - 1), let w = word(i - 1), words.contains(w) { claim((i - 1)...(i - 1), part) }
    }

    // MARK: Times

    /// "8", "8am", "8:30", "8.30pm", "20:00". `bare` allows a plain number.
    func clock(_ s: String, bare: Bool) -> (minutes: Int, meridiem: String?)? {
        let pattern = #"^(\d{1,2})(?:[:.](\d{2}))?\s*(am|pm|a\.m\.|p\.m\.|a\.m|p\.m)?$"#
        guard let m = s.range(of: pattern, options: .regularExpression), m == s.startIndex..<s.endIndex else { return nil }
        let ns = s as NSString
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        func group(_ i: Int) -> String? {
            let r = match.range(at: i)
            return r.location == NSNotFound ? nil : ns.substring(with: r)
        }
        guard let hour = group(1).flatMap(Int.init) else { return nil }
        let minute = group(2).flatMap(Int.init) ?? 0
        let meridiem = group(3).map { $0.hasPrefix("p") ? "pm" : "am" }
        if meridiem == nil, group(2) == nil, !bare { return nil }
        guard minute < 60 else { return nil }
        if let meridiem {
            guard (1...12).contains(hour) else { return nil }
            let h = hour % 12 + (meridiem == "pm" ? 12 : 0)
            return (h * 60 + minute, meridiem)
        }
        guard hour < 24 else { return nil }
        return (hour * 60 + minute, nil)
    }

    /// A clock with no am/pm: 7–11 is morning, 12–6 afternoon/evening.
    static func guessDaytime(_ minutes: Int) -> Int {
        let hour = minutes / 60
        if hour >= 13 || hour == 0 { return minutes }
        if hour == 12 { return minutes }
        return hour <= 6 ? minutes + 12 * 60 : minutes
    }

    /// Reads a clock at token `i`, folding a following "am"/"pm" token in.
    func clockAt(_ i: Int, bare: Bool) -> (minutes: Int, meridiem: String?, count: Int)? {
        guard free(i), let w = word(i) else { return nil }
        if free(i + 1), let next = word(i + 1), ["am", "pm", "a.m.", "p.m.", "a.m", "p.m"].contains(next),
           let c = clock(w + next, bare: true) {
            return (c.minutes, c.meridiem, 2)
        }
        if let c = clock(w, bare: bare) { return (c.minutes, c.meridiem, 1) }
        return nil
    }

    mutating func setRange(start: (minutes: Int, meridiem: String?), end: (minutes: Int, meridiem: String?)) {
        var s = start.minutes, e = end.minutes
        if start.meridiem == nil {
            if let em = end.meridiem {
                // "8-10am": the start takes the end's half of the day, unless
                // that would put it after the end ("11-1pm" is 11am to 1pm).
                let shifted = (s % (12 * 60)) + (em == "pm" ? 12 * 60 : 0)
                s = shifted <= e ? shifted : shifted - 12 * 60
                if s < 0 { s += 12 * 60 }
            } else if s < 13 * 60 {
                s = Self.guessDaytime(s)
            }
        }
        if end.meridiem == nil, e < 13 * 60 {
            // Bare end: the first time after the start.
            while e <= s, e + 12 * 60 < 36 * 60 { e += 12 * 60 }
        }
        if e <= s { e += 24 * 60 }
        out.startMinutes = s
        out.durationMinutes = e - s
    }

    mutating func times() {
        var i = 0
        while i < tokens.count {
            defer { i += 1 }
            guard free(i), let w = word(i) else { continue }
            // One token range: "8-10am", "8am–10am", "8:00-10:30".
            let pieces = w.components(separatedBy: CharacterSet(charactersIn: "-–"))
            if pieces.count == 2, let a = clock(pieces[0], bare: true), let b = clock(pieces[1], bare: true),
               pieces[0].first?.isNumber == true {
                setRange(start: a, end: b)
                claim(i...i, .time)
                claimConnector(before: i, ["from", "at", "@"], .time)
                continue
            }
            let afterConnector = ["at", "from", "@", "by"].contains(word(i - 1) ?? "")
            guard let start = clockAt(i, bare: afterConnector) else { continue }
            // A range across tokens: "8am to 10am", "8 - 10", "from 8 till 10".
            let j = i + start.count
            if let link = word(j), ["to", "till", "until", "-", "–", "upto"].contains(link), free(j),
               let end = clockAt(j + 1, bare: true) {
                setRange(start: (start.minutes, start.meridiem), end: (end.minutes, end.meridiem))
                claim(i...(j + end.count), .time)
                claimConnector(before: i, ["from", "at", "@"], .time)
                i = j + end.count
                continue
            }
            // A bare number only counts as a time after "at"/"from".
            if start.meridiem == nil, !w.contains(":"), !w.contains("."), !afterConnector { continue }
            out.startMinutes = start.meridiem == nil ? Self.guessDaytime(start.minutes) : start.minutes
            claim(i...(i + start.count - 1), .time)
            claimConnector(before: i, ["at", "from", "@", "by"], .time)
            i += start.count - 1
        }
    }

    mutating func freeSlot() {
        let threeWordPhrases: [[String]] = [
            ["next", "free", "time"],
            ["next", "free", "slot"],
            ["next", "available", "slot"],
            ["next", "available", "time"],
            ["next", "open", "slot"],
            ["next", "open", "time"],
            ["in", "free", "time"],
            ["in", "free", "slot"],
            ["at", "free", "time"],
            ["at", "free", "slot"],
        ]
        for phrase in threeWordPhrases {
            for i in tokens.indices where free(i) && free(i + 1) && free(i + 2) {
                if word(i) == phrase[0], word(i + 1) == phrase[1], word(i + 2) == phrase[2] {
                    out.wantsNextFreeSlot = true
                    claim(i...(i + 2), .time)
                    claimConnector(before: i, ["at", "in", "during", "for", "on"], .time)
                    return
                }
            }
        }
        let twoWordPhrases: [[String]] = [
            ["free", "time"],
            ["free", "slot"],
            ["available", "slot"],
            ["available", "time"],
            ["open", "slot"],
            ["whenever", "free"],
            ["when", "free"],
        ]
        for phrase in twoWordPhrases {
            for i in tokens.indices where free(i) && free(i + 1) {
                if word(i) == phrase[0], word(i + 1) == phrase[1] {
                    out.wantsNextFreeSlot = true
                    claim(i...(i + 1), .time)
                    claimConnector(before: i, ["at", "in", "during", "for", "on"], .time)
                    return
                }
            }
        }
    }

    // MARK: Durations

    /// "2h", "1.5hrs", "90m", "45min", "1h30", "1h30m".
    func duration(_ s: String) -> Int? {
        let compact = #"^(\d+)h(?:rs?|ours?)?(\d{1,2})(?:m|min|mins)?$"#
        if s.range(of: compact, options: .regularExpression) != nil {
            let nums = s.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
            if nums.count == 2 { return nums[0] * 60 + nums[1] }
        }
        let unit = #"^(\d+(?:\.\d+)?)(h|hr|hrs|hour|hours|m|min|mins|minute|minutes)$"#
        guard s.range(of: unit, options: .regularExpression) != nil else { return nil }
        let number = Double(s.prefix { $0.isNumber || $0 == "." }) ?? 0
        let isHours = s.drop { $0.isNumber || $0 == "." }.hasPrefix("h")
        let minutes = Int((isHours ? number * 60 : number).rounded())
        return minutes > 0 && minutes <= 24 * 60 ? minutes : nil
    }

    mutating func durations() {
        var i = 0
        while i < tokens.count {
            defer { i += 1 }
            guard free(i), let w = word(i) else { continue }
            if let d = duration(w) {
                out.durationMinutes = d
                claim(i...i, .duration)
                claimConnector(before: i, ["for"], .duration)
                continue
            }
            // "2 hours", "90 min", "1.5 hrs".
            if Double(w) != nil, free(i + 1), let next = word(i + 1), let d = duration(w + next) {
                out.durationMinutes = d
                claim(i...(i + 1), .duration)
                claimConnector(before: i, ["for"], .duration)
                i += 1
            }
        }
    }

    // MARK: Dates

    var today: Date { calendar.startOfDay(for: now) }

    func addDays(_ n: Int) -> Date? { calendar.date(byAdding: .day, value: n, to: today) }

    static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    static let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]

    func weekday(_ w: String) -> Int? {
        if let i = Self.weekdays.firstIndex(of: w) { return i + 1 }
        if let i = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"].firstIndex(of: w) { return i + 1 }
        switch w {
        case "tues": return 3
        case "weds": return 4
        case "thur", "thurs": return 5
        default: return nil
        }
    }

    func month(_ w: String) -> Int? {
        guard w.count >= 3 else { return nil }
        if w == "sept" { return 9 }
        return Self.months.firstIndex { $0 == w || $0.prefix(3) == w }.map { $0 + 1 }
    }

    func dayNumber(_ w: String) -> Int? {
        let digits = w.replacingOccurrences(of: #"(st|nd|rd|th)$"#, with: "", options: .regularExpression)
        guard let n = Int(digits), (1...31).contains(n) else { return nil }
        return n
    }

    /// The next date with this day and month (this year, else next year).
    func date(day: Int, month: Int, year: Int?) -> Date? {
        var comps = DateComponents()
        comps.day = day
        comps.month = month
        comps.year = year ?? calendar.component(.year, from: today)
        guard var date = calendar.date(from: comps), calendar.component(.day, from: date) == day else { return nil }
        if year == nil, date < today, let next = calendar.date(byAdding: .year, value: 1, to: date) { date = next }
        return date
    }

    mutating func setDay(_ date: Date?, _ range: ClosedRange<Int>) {
        guard let date else { return }
        out.day = calendar.startOfDay(for: date)
        claim(range, .date)
        claimConnector(before: range.lowerBound, ["on", "by"], .date)
    }

    mutating func dates() {
        var i = 0
        while i < tokens.count {
            defer { i += 1 }
            guard free(i), let w = word(i) else { continue }
            switch w {
            case "today", "tod", "tonight", "tdy":
                setDay(today, i...i); continue
            case "tomorrow", "tmrw", "tmr", "tomo", "tmw":
                setDay(addDays(1), i...i); continue
            case "yesterday":
                setDay(addDays(-1), i...i); continue
            case "day" where word(i + 1) == "after" && word(i + 2) == "tomorrow":
                setDay(addDays(2), i...(i + 2)); i += 2; continue
            default: break
            }
            // "in 3 days", "in 2 weeks".
            if w == "in", let n = word(i + 1).flatMap(Int.init), let unit = word(i + 2), free(i + 1), free(i + 2) {
                if unit.hasPrefix("day") { setDay(addDays(n), i...(i + 2)); i += 2; continue }
                if unit.hasPrefix("week") { setDay(addDays(7 * n), i...(i + 2)); i += 2; continue }
            }
            // "next week", "next monday", "this friday".
            if w == "next" || w == "this", let next = word(i + 1), free(i + 1) {
                if w == "next", next == "week" { setDay(addDays(7), i...(i + 1)); i += 1; continue }
                if let wd = weekday(next) {
                    setDay(nextWeekday(wd, skipThisWeek: w == "next"), i...(i + 1)); i += 1; continue
                }
            }
            if let wd = weekday(w) {
                setDay(nextWeekday(wd, skipThisWeek: false), i...i); continue
            }
            // "3/12", "03/12/2026", "3-12-26", "3.12.2026" — day first.
            if let numeric = numericDate(w) {
                setDay(numeric, i...i); continue
            }
            // "3 dec", "3rd december 2026".
            if let d = dayNumber(w), let m = word(i + 1).flatMap(month), free(i + 1) {
                var end = i + 1
                var year: Int?
                if let y = word(i + 2).flatMap(Int.init), y >= 2000, y < 2100, free(i + 2) { year = y; end = i + 2 }
                setDay(date(day: d, month: m, year: year), i...end); i = end; continue
            }
            // "dec 3", "december 3rd 2026".
            if let m = month(w), let d = word(i + 1).flatMap(dayNumber), free(i + 1) {
                var end = i + 1
                var year: Int?
                if let y = word(i + 2).flatMap(Int.init), y >= 2000, y < 2100, free(i + 2) { year = y; end = i + 2 }
                setDay(date(day: d, month: m, year: year), i...end); i = end; continue
            }
        }
    }

    func nextWeekday(_ weekday: Int, skipThisWeek: Bool) -> Date? {
        let current = calendar.component(.weekday, from: today)
        var delta = (weekday - current + 7) % 7
        if skipThisWeek, delta == 0 { delta = 7 }
        return addDays(delta)
    }

    func numericDate(_ w: String) -> Date? {
        let parts = w.components(separatedBy: CharacterSet(charactersIn: "/-."))
        guard parts.count == 2 || parts.count == 3, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }),
              let d = Int(parts[0]), let m = Int(parts[1]), (1...31).contains(d), (1...12).contains(m) else { return nil }
        // "8.30" is a time, not a date: dotted dates need a year.
        if parts.count == 2, w.contains(".") { return nil }
        var year: Int?
        if parts.count == 3, let y = Int(parts[2]) { year = y < 100 ? 2000 + y : y }
        return date(day: d, month: m, year: year)
    }

    // MARK: Kind

    mutating func kinds() {
        // Multi-word phrases first so "question bank" doesn't claim "question"
        // and leave "bank" as the task title.
        let phrases: [([String], PlanItemKind)] = [
            (["question", "bank"], .qbank),
            (["question", "banks"], .qbank),
            (["q", "bank"], .qbank),
            (["q", "banks"], .qbank),
            (["flash", "cards"], .flashcards),
            (["flash", "card"], .flashcards),
            (["video", "lecture"], .video),
            (["video", "lectures"], .video),
        ]
        for (phrase, kind) in phrases {
            for i in tokens.indices where free(i) && free(i + 1) && tokens[i].word == phrase[0] && word(i + 1) == phrase[1] {
                out.kind = kind
                claim(i...(i + 1), .kind)
                return
            }
        }
        let map: [String: PlanItemKind] = [
            "video": .video, "videos": .video, "vid": .video, "vids": .video, "lecture": .video, "lectures": .video, "lec": .video,
            "qbank": .qbank, "qbanks": .qbank, "qb": .qbank, "questions": .qbank, "question": .qbank, "mcq": .qbank, "mcqs": .qbank, "q-bank": .qbank,
            "flashcards": .flashcards, "flashcard": .flashcards, "cards": .flashcards, "card": .flashcards, "anki": .flashcards, "fc": .flashcards,
        ]
        for i in tokens.indices where free(i) {
            if let kind = map[tokens[i].word] {
                out.kind = kind
                claim(i...i, .kind)
                return
            }
        }
    }

    // MARK: Subject

    func spans(maxLength: Int) -> [ClosedRange<Int>] {
        var result: [ClosedRange<Int>] = []
        for length in stride(from: maxLength, through: 1, by: -1) {
            for start in tokens.indices {
                let end = start + length - 1
                guard end < tokens.count, (start...end).allSatisfy({ free($0) }) else { continue }
                result.append(start...end)
            }
        }
        return result
    }

    func key(_ range: ClosedRange<Int>) -> String {
        SubjectTagList.normalise(range.map { tokens[$0].word }.joined(separator: " "))
    }

    mutating func subject(tags: SubjectTagList, syllabus: PlanSyllabus) {
        for range in spans(maxLength: 4) {
            let k = key(range)
            guard !k.isEmpty, !k.allSatisfy(\.isNumber) else { continue }
            if let tag = tags.tags.first(where: { $0.keys.contains(k) }) {
                out.tagID = tag.id
                out.subjectID = syllabus.subjects.first { tags.tag(forSubjectName: $0.name)?.id == tag.id }?.id
                claim(range, .subject)
                return
            }
            if let subject = syllabus.subjects.first(where: { SubjectTagList.normalise($0.name) == k }) {
                out.subjectID = subject.id
                out.tagID = tags.tag(forSubjectName: subject.name)?.id
                claim(range, .subject)
                return
            }
        }
    }

    // MARK: System

    static func systemKey(_ name: String) -> String {
        String(SubjectTagList.normalise(name).drop { $0.isNumber })
    }

    func systemMatches(_ system: PlanSystem, _ k: String, raw: String) -> Bool {
        let name = Self.systemKey(system.name)
        let rawName = String(system.name.lowercased().filter(\.isLetter))
        guard !name.isEmpty, k.count >= 2 else { return false }
        if name == k { return true }
        if let alias = TaskTextParser.systemAliases[k] ?? TaskTextParser.systemAliases[raw],
           rawName.contains(alias) || name.contains(SubjectTagList.normalise(alias)) { return true }
        return k.count >= 4 && (name.hasPrefix(k) || rawName.hasPrefix(raw))
    }

    mutating func system(syllabus: PlanSyllabus, tags: SubjectTagList, fallbackSubjectID: String? = nil) {
        let effectiveSubjectID = out.subjectID ?? fallbackSubjectID
        let scope = effectiveSubjectID.flatMap { id in syllabus.subjects.filter { $0.id == id } } ?? syllabus.subjects
        for range in spans(maxLength: 3) {
            let k = key(range)
            let raw = String(range.map { tokens[$0].word }.joined().filter(\.isLetter))
            guard !k.isEmpty, !TaskTextParser.stopwords.contains(k),
                  range.allSatisfy({ tokens[$0].word.contains { $0.isLetter } }) else { continue }
            var found: [(PlanSubject, PlanSystem)] = []
            for subject in scope {
                for system in subject.systems where systemMatches(system, k, raw: raw) && Self.systemKey(system.name) != Self.systemKey(subject.name) {
                    found.append((subject, system))
                }
            }
            guard let first = found.first else { continue }
            // Without a subject, a system name only counts when it is unique.
            if effectiveSubjectID == nil, Set(found.map(\.0.id)).count > 1 { continue }
            out.systemID = first.1.id
            if out.subjectID == nil {
                out.subjectID = first.0.id
                out.tagID = out.tagID ?? tags.tag(forSubjectName: first.0.name)?.id
            }
            claim(range, .system)
            return
        }
    }

    // MARK: Chapter

    /// "05 Heart failure" → 5; a name without a number takes its position.
    static func chapterNumber(_ chapter: PlanChapter, index: Int) -> Int {
        Int(chapter.name.prefix { $0.isNumber }) ?? index + 1
    }

    mutating func chapter(
        syllabus: PlanSyllabus,
        tags: SubjectTagList,
        fallbackSubjectID: String? = nil,
        fallbackSystemID: String? = nil,
        fallbackKind: PlanItemKind? = nil
    ) {
        let effectiveSubjectID = out.subjectID ?? fallbackSubjectID
        let effectiveSystemID: String?
        if let explicitSystem = out.systemID {
            effectiveSystemID = explicitSystem
        } else if let fallbackSystemID,
                  let host = syllabus.subjects.first(where: { $0.systems.contains { $0.id == fallbackSystemID } }),
                  effectiveSubjectID == nil || effectiveSubjectID == host.id {
            effectiveSystemID = fallbackSystemID
        } else {
            effectiveSystemID = nil
        }

        var scope: [(PlanSubject, PlanSystem)] = []
        for subject in syllabus.subjects where effectiveSubjectID == nil || subject.id == effectiveSubjectID {
            for system in subject.systems where effectiveSystemID == nil || system.id == effectiveSystemID {
                scope.append((subject, system))
            }
        }
        let narrowed = effectiveSubjectID != nil || effectiveSystemID != nil
        let effectiveKind = out.kind ?? fallbackKind

        // By number: "Medicine GIT 01".
        if narrowed, let i = tokens.indices.first(where: { free($0) && tokens[$0].word.count <= 3 && Int(tokens[$0].word) != nil }),
           let n = Int(tokens[i].word) {
            var ids: [String] = []
            for (_, system) in scope {
                for (index, chapter) in system.chapters.enumerated() where Self.chapterNumber(chapter, index: index) == n {
                    ids.append(chapter.id)
                }
            }
            if !ids.isEmpty {
                out.chapterIDs = ids
                claim(i...i, .chapter)
                settle(syllabus: syllabus, tags: tags)
                return
            }
        }

        // By words: "infectious diarrhoea". Across the whole syllabus only
        // when the text says what kind of task it is.
        guard narrowed || effectiveKind != nil else { return }
        let candidates = tokens.indices.filter { i in
            free(i) && tokens[i].word.count >= 3 && !TaskTextParser.stopwords.contains(tokens[i].word)
                && tokens[i].word.contains { $0.isLetter }
        }
        guard !candidates.isEmpty else { return }
        var best: (score: Int, fit: Double, ids: [String], used: Set<Int>) = (0, 0, [], [])
        for (_, system) in scope {
            for chapter in system.chapters {
                let nameKey = SubjectTagList.normalise(String(chapter.name.drop { $0.isNumber || $0 == " " || $0 == "_" }))
                let nameWords = max(1, chapter.name.split { $0 == " " || $0 == "_" }.filter { $0.contains { $0.isLetter } }.count)
                let used = Set(candidates.filter { nameKey.contains(SubjectTagList.normalise(tokens[$0].word)) })
                guard !used.isEmpty else { continue }
                let fit = Double(used.count) / Double(nameWords)
                if used.count > best.score || (used.count == best.score && fit > best.fit) {
                    best = (used.count, fit, [chapter.id], used)
                } else if used.count == best.score, fit == best.fit {
                    best.ids.append(chapter.id)
                    best.used.formUnion(used)
                }
            }
        }
        guard best.score > 0 else { return }
        out.chapterIDs = best.ids
        for i in best.used { claim(i...i, .chapter) }
        settle(syllabus: syllabus, tags: tags)
    }

    /// With one chapter left, its subject and system follow.
    mutating func settle(syllabus: PlanSyllabus, tags: SubjectTagList) {
        guard let id = out.chapterID, let location = syllabus.location(of: id) else { return }
        out.subjectID = location.subject.id
        out.systemID = location.system.id
        out.tagID = out.tagID ?? tags.tag(forSubjectName: location.subject.name)?.id
    }

    // MARK: Result

    func result() -> TaskTextParse {
        var out = self.out
        out.leftover = tokens.indices.filter { claimed[$0] == nil }.map { tokens[$0].text }.joined(separator: " ")
        // Merge neighbouring tokens of the same part into one highlight.
        var highlights: [TaskTextParse.Highlight] = []
        for (i, token) in tokens.enumerated() {
            guard let part = claimed[i] else { continue }
            if var last = highlights.last, last.part == part, i > 0, claimed[i - 1] == part {
                last.end = token.end
                highlights[highlights.count - 1] = last
            } else {
                highlights.append(TaskTextParse.Highlight(start: token.start, end: token.end, part: part))
            }
        }
        out.highlights = highlights
        return out
    }
}

public extension PlanSyllabus {
    /// Resolves a unique chapter (and inferred kind, when present) from a
    /// task's title and optional subject/system/tag context. Returns nil when
    /// nothing matches or when more than one chapter matches.
    func resolveChapter(
        title: String,
        subjectID: String? = nil,
        systemID: String? = nil,
        tagID: String? = nil,
        kind: PlanItemKind? = nil,
        tags: SubjectTagList = SubjectTagList()
    ) -> (chapterID: String, kind: PlanItemKind?)? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !subjects.isEmpty else { return nil }

        let resolvedSubjectID = subjectID ?? tagID.flatMap { id in
            subjects.first { tags.tag(forSubjectName: $0.name)?.id == id }?.id
        }

        // 1. Exact chapter name or `PlanTask.chapterTitle(chapter.name, kind:)`
        //    within the narrowed scope (or whole syllabus if unique).
        var inferredKind = kind
        var candidateTitle = trimmed
        for k in PlanItemKind.allCases {
            let suffix = " — \(k.title)"
            if candidateTitle.lowercased().hasSuffix(suffix.lowercased()) {
                candidateTitle = String(candidateTitle.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
                inferredKind = inferredKind ?? k
                break
            }
        }
        let targetKey = SubjectTagList.normalise(candidateTitle)
        let strippedTargetKey = SubjectTagList.normalise(String(candidateTitle.drop { $0.isNumber || $0 == " " || $0 == "_" }))
        if !targetKey.isEmpty {
            var exactMatches: [PlanChapter] = []
            for subject in subjects where resolvedSubjectID == nil || subject.id == resolvedSubjectID {
                for system in subject.systems where systemID == nil || system.id == systemID {
                    for chapter in system.chapters {
                        let fullKey = SubjectTagList.normalise(chapter.name)
                        let bareKey = SubjectTagList.normalise(String(chapter.name.drop { $0.isNumber || $0 == " " || $0 == "_" }))
                        if fullKey == targetKey || (!strippedTargetKey.isEmpty && bareKey == strippedTargetKey) {
                            exactMatches.append(chapter)
                        }
                    }
                }
            }
            if exactMatches.count == 1 {
                return (exactMatches[0].id, inferredKind ?? .video)
            }
        }

        // 2. Natural-language parse: only when the task already has syllabus
        //    context (a kind, subject, system or subject tag) or the title
        //    itself names one, so plain custom tasks stay custom tasks.
        let parsed = TaskTextParser.parse(
            trimmed,
            syllabus: self,
            tags: tags,
            defaultSubjectID: resolvedSubjectID,
            defaultSystemID: systemID,
            defaultKind: inferredKind
        )
        let hasContext = inferredKind != nil || resolvedSubjectID != nil || systemID != nil
            || parsed.kind != nil || parsed.subjectID != nil || parsed.systemID != nil
        guard hasContext, let matchedID = parsed.chapterID else { return nil }
        return (matchedID, inferredKind ?? parsed.kind ?? .video)
    }
}
