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

    /// Turns `05_Heart_failure` into `05 Heart Failure` using uniform medical title case.
    public static func displayName(_ raw: String) -> String {
        let spaced = raw.replacingOccurrences(of: "_", with: " ")
        return spaced
            .components(separatedBy: "::")
            .map { medicalTitleCase($0.trimmingCharacters(in: .whitespaces)) }
            .joined(separator: " › ")
    }

    private static let minorTitleWords: Set<String> = [
        "a", "an", "and", "as", "at", "by", "for", "from", "in", "into",
        "nor", "of", "off", "on", "or", "per", "the", "to", "via", "vs", "vs.", "with",
    ]

    private static let letterPrefixWordsForSingleA: Set<String> = [
        "vitamin", "hepatitis", "type", "group", "class", "grade", "stage",
        "factor", "hemophilia", "haemophilia", "part", "section", "complement", "subclass",
    ]

    private static let specialMedicalTokens: [String: String] = [
        "siadh": "SIADH", "adh": "ADH", "avp": "AVP", "gpcr": "GPCR", "gpcrs": "GPCRs",
        "git": "GIT", "gi": "GI", "cvs": "CVS", "cns": "CNS", "pns": "PNS", "ans": "ANS",
        "ent": "ENT", "obg": "OBG", "obgyn": "OBGYN", "msk": "MSK", "fmt": "FMT", "psm": "PSM",
        "ckd": "CKD", "aki": "AKI", "esrd": "ESRD", "rrt": "RRT", "copd": "COPD",
        "ibd": "IBD", "ibs": "IBS", "gerd": "GERD", "pud": "PUD", "hiv": "HIV", "aids": "AIDS",
        "tb": "TB", "sle": "SLE", "ra": "RA", "oa": "OA", "ecg": "ECG", "ekg": "EKG",
        "eeg": "EEG", "emg": "EMG", "ct": "CT", "mri": "MRI", "usg": "USG", "pet": "PET",
        "dka": "DKA", "hhs": "HHS", "men": "MEN", "dic": "DIC", "itp": "ITP", "ttp": "TTP",
        "hus": "HUS", "aml": "AML", "cll": "CLL", "cml": "CML", "nhl": "NHL", "hl": "HL",
        "mi": "MI", "hf": "HF", "svt": "SVT", "vt": "VT", "vf": "VF", "af": "AF",
        "htn": "HTN", "dm": "DM", "mody": "MODY", "pcos": "PCOS", "cah": "CAH",
        "bph": "BPH", "uti": "UTI", "rta": "RTA", "gn": "GN", "fsgs": "FSGS", "mcd": "MCD",
        "mpgn": "MPGN", "rpgn": "RPGN", "anca": "ANCA", "gbm": "GBM", "ace": "ACE", "arb": "ARB",
        "nsaid": "NSAID", "nsaids": "NSAIDs", "ssri": "SSRI", "ssris": "SSRIs", "snri": "SNRI",
        "tca": "TCA", "maoi": "MAOI", "csf": "CSF", "icp": "ICP", "cva": "CVA", "tia": "TIA",
        "ms": "MS", "als": "ALS", "gbs": "GBS", "mg": "MG", "ards": "ARDS", "dvt": "DVT",
        "vte": "VTE", "pe": "PE", "pah": "PAH", "ild": "ILD", "ipf": "IPF", "abpa": "ABPA",
        "osa": "OSA", "hbv": "HBV", "hcv": "HCV", "hav": "HAV", "hev": "HEV", "hdv": "HDV",
        "nafld": "NAFLD", "masld": "MASLD", "nash": "NASH", "pbc": "PBC", "psc": "PSC",
        "hcc": "HCC", "crc": "CRC", "fap": "FAP", "hnpcc": "HNPCC", "gist": "GIST",
        "sbo": "SBO", "lbo": "LBO", "cbd": "CBD", "ercp": "ERCP", "mrcp": "MRCP",
        "t3": "T3", "t4": "T4", "tsh": "TSH", "trh": "TRH", "acth": "ACTH", "crh": "CRH",
        "fsh": "FSH", "lh": "LH", "gnrh": "GnRH", "gh": "GH", "ghrh": "GHRH",
        "igf": "IGF", "igf-1": "IGF-1", "igf1": "IGF1", "pth": "PTH", "pthrp": "PTHrP",
        "vip": "VIP", "cck": "CCK", "gip": "GIP", "glp": "GLP", "glp-1": "GLP-1",
        "anp": "ANP", "bnp": "BNP", "dna": "DNA", "rna": "RNA", "atp": "ATP", "adp": "ADP",
        "camp": "cAMP", "cgmp": "cGMP", "abg": "ABG", "cbc": "CBC", "lft": "LFT",
        "rft": "RFT", "kft": "KFT", "esr": "ESR", "crp": "CRP", "ana": "ANA", "hla": "HLA",
        "mhc": "MHC", "rbc": "RBC", "rbcs": "RBCs", "wbc": "WBC", "wbcs": "WBCs",
        "mcv": "MCV", "mch": "MCH", "mchc": "MCHC", "inr": "INR", "aptt": "APTT", "vwf": "vWF",
        "pyq": "PYQ", "pyqs": "PYQs", "mcq": "MCQ", "mcqs": "MCQs", "who": "WHO",
        "icu": "ICU", "cpr": "CPR", "atls": "ATLS", "acls": "ACLS", "bls": "BLS",
        "t1dm": "T1DM", "t2dm": "T2DM", "ph": "pH", "mrna": "mRNA", "trna": "tRNA", "rrna": "rRNA",
        "iga": "IgA", "igd": "IgD", "ige": "IgE", "igg": "IgG", "igm": "IgM",
        "hba1c": "HbA1c", "egfr": "eGFR", "fev1": "FEV1", "fvc": "FVC", "dlco": "DLCO",
        "b1": "B1", "b2": "B2", "b3": "B3", "b5": "B5", "b6": "B6", "b9": "B9", "b12": "B12",
        "cd4": "CD4", "cd8": "CD8", "il-1": "IL-1", "il-6": "IL-6", "tnf": "TNF",
        "covid": "COVID", "wpw": "WPW", "avrt": "AVRT", "avnrt": "AVNRT",
        "mat": "MAT", "psvt": "PSVT", "gcs": "GCS", "aps": "APS", "cap": "CAP",
        "mrsa": "MRSA", "cmv": "CMV", "ebv": "EBV", "malt": "MALT", "hcm": "HCM",
        "pad": "PAD", "sglt2": "SGLT2", "meld": "MELD", "pft": "PFT", "pfts": "PFTs",
        "lmwh": "LMWH", "ufh": "UFH", "prbc": "PRBC", "ffp": "FFP", "umn": "UMN",
        "lmn": "LMN", "sah": "SAH", "osas": "OSAS",
        "ii": "II", "iii": "III", "iv": "IV", "vi": "VI", "vii": "VII", "viii": "VIII", "ix": "IX",
        "xi": "XI", "xii": "XII",
    ]

    /// Formats syllabus, system, lecture, and QBank names uniformly as
    /// `"Diseases of Renal System"`, keeping mid-title articles/prepositions
    /// lowercase and preserving medical acronyms & Roman numerals.
    public static func medicalTitleCase(_ raw: String) -> String {
        let tokens = raw
            .replacingOccurrences(of: "_", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        guard !tokens.isEmpty else { return "" }

        let letterTokenIndices = tokens.indices.filter { tokens[$0].contains(where: \.isLetter) }
        let firstLetterIdx = letterTokenIndices.first
        let lastLetterIdx = letterTokenIndices.last

        var out: [String] = []
        for idx in tokens.indices {
            let tok = tokens[idx]
            let prevToken = idx > 0 ? tokens[idx - 1] : ""
            let prevLettersLower = prevToken.filter(\.isLetter).lowercased()
            let afterBreak = idx == firstLetterIdx
                || prevToken.hasSuffix(":")
                || prevToken.hasSuffix("-")
                || prevToken.hasSuffix("–")
                || prevToken.hasSuffix("—")
                || prevToken.hasSuffix("/")
                || prevToken == "&"
                || prevToken == "-"
                || prevToken == "–"
                || prevToken == "—"
                || prevToken == "/"
                || prevToken == "("
            let isFirst = (idx == firstLetterIdx)
            let isLast = (idx == lastLetterIdx)
            out.append(formatTitleToken(
                tok,
                isFirst: isFirst,
                isLast: isLast,
                afterBreak: afterBreak,
                prevWordLower: prevLettersLower
            ))
        }
        return out.joined(separator: " ")
    }

    private static func formatTitleToken(
        _ token: String,
        isFirst: Bool,
        isLast: Bool,
        afterBreak: Bool,
        prevWordLower: String
    ) -> String {
        guard token.contains(where: \.isLetter) else { return token }

        // Separate leading and trailing non-alphanumeric punctuation (preserving digits & letters inside core)
        var start = token.startIndex
        while start < token.endIndex, !token[start].isLetter, !token[start].isNumber {
            start = token.index(after: start)
        }
        var end = token.endIndex
        while end > start {
            let prev = token.index(before: end)
            if token[prev].isLetter || token[prev].isNumber { break }
            end = prev
        }
        let leading = String(token[..<start])
        let core = String(token[start..<end])
        let trailing = String(token[end...])
        guard !core.isEmpty else { return token }

        let forcedBreak = afterBreak || leading.contains("(") || leading.contains("/") || leading.contains("\"")
        let formattedCore = formatTitleCore(
            core,
            isFirst: isFirst,
            isLast: isLast,
            afterBreak: forcedBreak,
            prevWordLower: prevWordLower
        )
        return leading + formattedCore + trailing
    }

    private static func formatTitleCore(
        _ core: String,
        isFirst: Bool,
        isLast: Bool,
        afterBreak: Bool,
        prevWordLower: String
    ) -> String {
        let lower = core.lowercased()
        if core == "ALL" {
            return "ALL"
        }
        if let special = specialMedicalTokens[lower] {
            return special
        }

        // Preserve apostrophes cleanly: "Sheehan's" or "Crohn's" or "SIADH's"
        if let aposIdx = core.firstIndex(where: { $0 == "'" || $0 == "’" }) {
            let base = String(core[..<aposIdx])
            let suffix = String(core[aposIdx...]).lowercased()
            let formattedBase = formatTitleCore(
                base,
                isFirst: isFirst,
                isLast: true,
                afterBreak: afterBreak,
                prevWordLower: prevWordLower
            )
            return formattedBase + suffix
        }

        // Compound tokens with "/" or "-" (e.g. "HIV/AIDS", "Anti-Diuretic", "Vitamins A/D")
        if core.contains("/") {
            let parts = core.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            return parts.enumerated().map { idx, part in
                part.isEmpty ? "" : formatTitleCore(
                    part,
                    isFirst: true,
                    isLast: true,
                    afterBreak: true,
                    prevWordLower: idx == 0 ? prevWordLower : ""
                )
            }.joined(separator: "/")
        }
        if core.contains("-") {
            let parts = core.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            return parts.enumerated().map { idx, part in
                part.isEmpty ? "" : formatTitleCore(
                    part,
                    isFirst: idx == 0 ? isFirst : true,
                    isLast: true,
                    afterBreak: idx > 0 || afterBreak,
                    prevWordLower: idx == 0 ? prevWordLower : ""
                )
            }.joined(separator: "-")
        }

        // Handle "Vitamin A", "Hepatitis B", etc.
        if lower == "a", letterPrefixWordsForSingleA.contains(prevWordLower) {
            return "A"
        }

        if minorTitleWords.contains(lower) && !isFirst && !isLast && !afterBreak {
            return lower
        }

        // Preserve intentional internal CamelCase/mixed-case (e.g. McArdle, DeQuervain, HbA1c)
        let letters = core.filter(\.isLetter)
        let hasUpper = letters.contains(where: \.isUppercase)
        let hasLower = letters.contains(where: \.isLowercase)
        if hasUpper && hasLower && core.dropFirst().contains(where: \.isUppercase) {
            return core
        }

        // Standard capitalized word (uppercase first letter, lowercase rest)
        var chars = Array(core.lowercased())
        if let firstLetterIdx = chars.firstIndex(where: \.isLetter) {
            chars[firstLetterIdx] = Character(String(chars[firstLetterIdx]).uppercased())
        }
        return String(chars)
    }

    /// Normalizes capitalization across every system, chapter, and QBank module in a subject
    /// while preserving all IDs, linked tags, linked chapter IDs, and progress keys.
    public static func normalizeCapitalization(in subject: PlanSubject) -> PlanSubject {
        var copy = subject
        copy.name = medicalTitleCase(copy.name)
        for sIdx in copy.systems.indices {
            copy.systems[sIdx].name = medicalTitleCase(copy.systems[sIdx].name)
            for cIdx in copy.systems[sIdx].chapters.indices {
                copy.systems[sIdx].chapters[cIdx].name = medicalTitleCase(copy.systems[sIdx].chapters[cIdx].name)
            }
        }
        for qIdx in copy.qbankModules.indices {
            copy.qbankModules[qIdx].title = medicalTitleCase(copy.qbankModules[qIdx].title)
            if let sysName = copy.qbankModules[qIdx].systemName {
                copy.qbankModules[qIdx].systemName = medicalTitleCase(sysName)
            }
            copy.qbankModules[qIdx].schemaTopics = copy.qbankModules[qIdx].schemaTopics.map(medicalTitleCase)
        }
        return copy
    }

    public static func normalizeCapitalization(in syllabus: PlanSyllabus) -> PlanSyllabus {
        PlanSyllabus(subjects: syllabus.subjects.map(normalizeCapitalization(in:)))
    }

    private static let systemSynonymGroups: [[String]] = [
        ["endocrine", "endocrinology", "endocrinesystem"],
        ["renal", "renalsystem", "nephrology", "kidney", "kidneys", "urinary", "urinarysystem"],
        ["cardio", "cardiology", "cardiovascular", "cardiovascularsystem", "cvs", "heart"],
        ["git", "gi", "gastro", "gastrointestinal", "gastrointestinaltract", "gastroenterology", "hepatology", "hepatobiliary", "liver", "digestive", "digestivesystem"],
        ["respiratory", "respiratorysystem", "pulmonary", "pulmonology", "chest", "lung", "lungs"],
        ["neuro", "neurology", "cns", "nervous", "nervoussystem", "centralnervoussystem", "brain"],
        ["hematology", "haematology", "heme", "hematologysystem", "blood", "blooddisorders"],
        ["rheumatology", "immunology", "connectivetissue", "autoimmune", "musculoskeletal", "msk"],
        ["infectious", "infections", "infection", "infectiousdiseases", "infectiousdisease", "microbiology", "covid", "covid19", "coronavirus", "sarscov2"],
        ["acidbase", "acidbaseregulation", "acidbasedisorders", "fluidelectrolyte", "fluidandelectrolytes", "electrolytes"],
        ["general", "generalmedicine", "clinicalexamination", "basics", "miscellaneous"],
        ["emergency", "emergencymedicine", "criticalcare", "toxicology"],
        ["oncology", "neoplasia", "cancer"],
        ["dermatology", "skin"],
        ["psychiatry", "behavioral", "mentalhealth"],
        ["obstetrics", "gynecology", "gynaecology", "obg", "obgyn"],
    ]

    /// True when `name` is missing or a broad catch-all QBank bucket (like `"General"` or
    /// `"Miscellaneous"`) that can hold modules belonging to more specific Lecture systems.
    public static func isBroadQBankSystemName(_ name: String?) -> Bool {
        guard let name else { return true }
        let norm = normalise(name)
        if norm.isEmpty { return true }
        return ["general", "generalmedicine", "misc", "miscellaneous", "other", "others", "modules", "unassigned"].contains(norm)
    }

    private static let systemMatchStopWords: Set<String> = [
        "system", "disorders", "disorder", "diseases", "disease", "medicine", "regulation",
        "general", "clinical", "syndromes", "syndrome", "principles", "basics", "other",
        "others", "and", "of", "the", "in", "conditions", "related",
    ]

    /// Resolves a module's Lecture `PlanSystem.id` using `qbankSystemName` when specific, or
    /// falling back to the module title when the QBank section is missing or broad (`"General"`).
    public static func matchSystemID(
        forModuleTitle title: String,
        qbankSystemName: String?,
        in subject: PlanSubject
    ) -> String? {
        guard !subject.systems.isEmpty else { return nil }
        if !isBroadQBankSystemName(qbankSystemName),
           let direct = matchSystemID(forQBankSystemName: qbankSystemName, in: subject) {
            return direct
        }

        let titleNorm = normalise(title)
        if !titleNorm.isEmpty {
            // 1. Direct normalized containment (e.g. "Acid Base Regulation" inside title)
            for sys in subject.systems {
                let sCore = normalise(sys.name).replacingOccurrences(of: "system", with: "")
                if sCore.count >= 4, titleNorm.contains(sCore) {
                    return sys.id
                }
            }

            // 2. Synonym group match between module title and lecture system name
            let titleGroups = systemSynonymGroups.filter { group in
                group.contains { term in
                    titleNorm == term || (term.count >= 5 && titleNorm.contains(term))
                }
            }
            for group in titleGroups {
                for sys in subject.systems {
                    let sNorm = normalise(sys.name)
                    let sCore = sNorm.replacingOccurrences(of: "system", with: "")
                    if group.contains(where: { term in
                        sNorm == term || sCore == term || (term.count >= 5 && sNorm.contains(term))
                    }) {
                        return sys.id
                    }
                }
            }

            // 3. Meaningful token overlap (e.g. "Acid-Base Disorders" <-> "Acid Base Regulation")
            let titleTokens = Set(
                title.lowercased()
                    .components(separatedBy: CharacterSet.alphanumerics.inverted)
                    .filter { $0.count >= 3 && !systemMatchStopWords.contains($0) }
            )
            if !titleTokens.isEmpty {
                var bestMatch: (id: String, score: Int)?
                for sys in subject.systems {
                    let sysTokens = Set(
                        sys.name.lowercased()
                            .components(separatedBy: CharacterSet.alphanumerics.inverted)
                            .filter { $0.count >= 3 && !systemMatchStopWords.contains($0) }
                    )
                    guard !sysTokens.isEmpty else { continue }
                    let shared = titleTokens.intersection(sysTokens)
                    let qualifies = shared.count >= 2
                        || (shared.count == 1 && sysTokens.count == 1 && (shared.first?.count ?? 0) >= 5)
                    if qualifies {
                        let score = shared.count * 10 - sysTokens.count
                        if score > (bestMatch?.score ?? Int.min) {
                            bestMatch = (sys.id, score)
                        }
                    }
                }
                if let bestMatch {
                    return bestMatch.id
                }
            }
        }

        return matchSystemID(forQBankSystemName: qbankSystemName, in: subject)
    }

    /// Maps a QBank section header (e.g. `"Endocrine System"`, `"Renal System"`, `"CVS"`)
    /// to the matching `PlanSystem.id` inside `subject`.
    public static func matchSystemID(forQBankSystemName qbankSystem: String?, in subject: PlanSubject) -> String? {
        guard let qbankSystem, !subject.systems.isEmpty else { return nil }
        let qNorm = normalise(qbankSystem)
        guard !qNorm.isEmpty else { return nil }

        // 1. Exact or stripped "system" match
        let qCore = qNorm.replacingOccurrences(of: "system", with: "")
        for sys in subject.systems {
            let sNorm = normalise(sys.name)
            let sCore = sNorm.replacingOccurrences(of: "system", with: "")
            if sNorm == qNorm || (!qCore.isEmpty && sCore == qCore) {
                return sys.id
            }
        }

        // 2. Substring match
        for sys in subject.systems {
            let sNorm = normalise(sys.name)
            if sNorm.count >= 3, qNorm.count >= 3, (sNorm.contains(qNorm) || qNorm.contains(sNorm)) {
                return sys.id
            }
        }

        // 3. Synonym group match
        let matchingGroups = systemSynonymGroups.filter { group in
            group.contains { term in
                qNorm == term || qCore == term || (term.count >= 4 && qNorm.contains(term))
            }
        }
        for group in matchingGroups {
            for sys in subject.systems {
                let sNorm = normalise(sys.name)
                let sCore = sNorm.replacingOccurrences(of: "system", with: "")
                if group.contains(where: { term in
                    sNorm == term || sCore == term || (term.count >= 4 && sNorm.contains(term))
                }) {
                    return sys.id
                }
            }
        }

        return nil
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
        let subjectName = medicalTitleCase(name)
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
            current!.chapters.append(PlanChapter(id: "\(current!.id)::\(index)", name: medicalTitleCase(line)))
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
        medicalTitleCase(line)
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
        var idx = s.startIndex
        while idx < s.endIndex, s[idx].isWhitespace { idx = s.index(after: idx) }
        let digitStart = idx
        while idx < s.endIndex, s[idx].isASCII, s[idx].isNumber { idx = s.index(after: idx) }
        guard idx > digitStart else { return s.trimmingCharacters(in: .whitespacesAndNewlines) }

        var afterSpace1 = idx
        while afterSpace1 < s.endIndex, s[afterSpace1].isWhitespace {
            afterSpace1 = s.index(after: afterSpace1)
        }
        let sawSpace1 = afterSpace1 > idx

        var afterPunct = afterSpace1
        while afterPunct < s.endIndex, "-_.:)".contains(s[afterPunct]) {
            afterPunct = s.index(after: afterPunct)
        }
        let sawPunct = afterPunct > afterSpace1

        var afterSpace2 = afterPunct
        while afterSpace2 < s.endIndex, s[afterSpace2].isWhitespace {
            afterSpace2 = s.index(after: afterSpace2)
        }
        let sawSpace2 = afterSpace2 > afterPunct

        if (sawPunct && sawSpace2) || (!sawPunct && sawSpace1) {
            return String(s[afterSpace2...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if sawPunct && !sawSpace2 && sawSpace1 {
            return String(s[afterSpace1...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Canonical key for matching chapter titles regardless of leading chapter numbers.
    public static func normalizedTitleKey(_ s: String) -> String {
        let spaced = s.replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "::", with: " ")
        return normalise(stripLeadingNumber(spaced))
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
