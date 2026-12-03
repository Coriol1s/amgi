//
//  SubjectTags.swift
//  AppCore
//
//  Subject tags for planner tasks: one per MBBS subject, each with a colour
//  the calendar paints its tasks in, and the names the quick-add parser
//  recognises. Stored in the collection config so colours follow sync.
//

public import Foundation

public extension PlanKeys {
    static let subjectTags = "vitals.plan.subjectTags"
}

public struct SubjectTag: Codable, Sendable, Hashable, Identifiable {
    /// Stable id. For the built-in subjects, the canonical name ("Medicine").
    public var id: String
    public var name: String
    /// `#RRGGBB`.
    public var colorHex: String
    /// Other names typed for this subject ("OBGYN", "ortho", "PSM").
    public var aliases: [String]

    public init(id: String, name: String, colorHex: String, aliases: [String] = []) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.aliases = aliases
    }

    /// Every name this tag answers to, normalised.
    public var keys: [String] {
        ([name, id] + aliases).map(SubjectTagList.normalise).filter { !$0.isEmpty }
    }
}

public struct SubjectTagList: Codable, Sendable, Equatable {
    public var tags: [SubjectTag]

    public init(tags: [SubjectTag] = SubjectTagList.defaults) {
        self.tags = tags
    }

    /// The 19 MBBS subjects, in the usual first-to-final-year order.
    public static let defaults: [SubjectTag] = [
        SubjectTag(id: "Anatomy", name: "Anatomy", colorHex: "#E57373", aliases: ["anat"]),
        SubjectTag(id: "Physiology", name: "Physiology", colorHex: "#F06292", aliases: ["physio", "phys"]),
        SubjectTag(id: "Biochemistry", name: "Biochemistry", colorHex: "#BA68C8", aliases: ["biochem", "bioc"]),
        SubjectTag(id: "Pathology", name: "Pathology", colorHex: "#9575CD", aliases: ["patho", "path"]),
        SubjectTag(id: "Pharmacology", name: "Pharmacology", colorHex: "#7986CB", aliases: ["pharma", "pharmac"]),
        SubjectTag(id: "Microbiology", name: "Microbiology", colorHex: "#64B5F6", aliases: ["micro", "mbio"]),
        SubjectTag(id: "Forensic Medicine", name: "Forensic Medicine", colorHex: "#4FC3F7", aliases: ["fmt", "forensic", "forensics", "fm"]),
        SubjectTag(id: "PSM", name: "PSM", colorHex: "#4DD0E1", aliases: ["community medicine", "spm", "cm", "community"]),
        SubjectTag(id: "ENT", name: "ENT", colorHex: "#4DB6AC", aliases: ["otorhinolaryngology"]),
        SubjectTag(id: "Ophthalmology", name: "Ophthalmology", colorHex: "#81C784", aliases: ["ophthal", "opthal", "opthalmology", "eye", "optha", "ophtha"]),
        SubjectTag(id: "Medicine", name: "Medicine", colorHex: "#EF5350", aliases: ["med", "general medicine", "internal medicine", "gm"]),
        SubjectTag(id: "Surgery", name: "Surgery", colorHex: "#FF8A65", aliases: ["surg", "general surgery", "gs"]),
        SubjectTag(id: "OBG", name: "OBG", colorHex: "#EC407A", aliases: ["obgyn", "obgy", "obs", "gynae", "gyn", "gyne", "obstetrics", "gynaecology", "gynecology", "obstetrics and gynaecology", "obstetrics and gynecology", "o&g"]),
        SubjectTag(id: "Pediatrics", name: "Pediatrics", colorHex: "#FFB74D", aliases: ["paediatrics", "peds", "paeds", "ped", "paed"]),
        SubjectTag(id: "Orthopaedics", name: "Orthopaedics", colorHex: "#A1887F", aliases: ["orthopedics", "ortho"]),
        SubjectTag(id: "Dermatology", name: "Dermatology", colorHex: "#FFD54F", aliases: ["derma", "derm", "skin"]),
        SubjectTag(id: "Psychiatry", name: "Psychiatry", colorHex: "#AED581", aliases: ["psych", "psy"]),
        SubjectTag(id: "Radiology", name: "Radiology", colorHex: "#90A4AE", aliases: ["radio", "rads"]),
        SubjectTag(id: "Anaesthesia", name: "Anaesthesia", colorHex: "#B0BEC5", aliases: ["anesthesia", "anaesthesiology", "anesthesiology", "anaes", "anes", "anaesth"]),
    ]

    public subscript(id: String?) -> SubjectTag? {
        guard let id else { return nil }
        return tags.first { $0.id == id }
    }

    /// Lowercased letters and digits; "ae"/"oe" spellings folded so British
    /// and American spellings match ("Paediatrics" = "Pediatrics").
    public static func normalise(_ s: String) -> String {
        let folded = s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .replacingOccurrences(of: "&", with: "and")
        let letters = String(folded.filter { $0.isLetter || $0.isNumber })
        return letters.replacingOccurrences(of: "ae", with: "e").replacingOccurrences(of: "oe", with: "e")
    }

    /// The tag a subject name belongs to ("Obstetrics and Gynaecology" → OBG).
    public func tag(forSubjectName name: String) -> SubjectTag? {
        let key = Self.normalise(name)
        guard !key.isEmpty else { return nil }
        if let exact = tags.first(where: { $0.keys.contains(key) }) { return exact }
        // "MangoMedic Medicine ED8"-style names: a tag name inside the name.
        // Longest key first, so "forensic medicine" beats "medicine".
        let candidates = tags.flatMap { tag in tag.keys.filter { $0.count >= 4 }.map { (tag, $0) } }
            .sorted { $0.1.count > $1.1.count }
        return candidates.first { key.contains($0.1) }?.0
    }

    /// Merges stored edits with built-ins added since: stored tags win.
    public func withMissingDefaults() -> SubjectTagList {
        var result = tags
        for tag in Self.defaults where !result.contains(where: { $0.id == tag.id }) {
            result.append(tag)
        }
        return SubjectTagList(tags: result)
    }
}
