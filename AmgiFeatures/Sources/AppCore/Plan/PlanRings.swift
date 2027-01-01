//
//  PlanRings.swift
//  AppCore
//
//  Fitness-style concentric rings for a subject's video, QBank and
//  flashcard progress, and the settings that style them. Shared by the
//  Subject Rings widget and the ring settings screen's preview.
//

import Foundation
public import SwiftUI

public struct PlanRingSettings: Codable, Sendable, Equatable {
    public enum Ring: String, Codable, Sendable, CaseIterable, Identifiable {
        case video, qbank, flashcards

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .video: "Video"
            case .qbank: "QBank"
            case .flashcards: "Flashcards"
            }
        }

        public var symbol: String {
            switch self {
            case .video: "play.rectangle"
            case .qbank: "list.bullet.clipboard"
            case .flashcards: "rectangle.stack"
            }
        }
    }

    public enum CardMeasure: String, Codable, Sendable, CaseIterable, Identifiable {
        /// Cards studied at least once.
        case seen
        /// Cards graduated to review.
        case review

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .seen: "Cards seen"
            case .review: "Cards in review"
            }
        }
    }

    public enum Thickness: String, Codable, Sendable, CaseIterable, Identifiable {
        case thin, regular, thick

        public var id: String { rawValue }
        public var title: String { rawValue.capitalized }

        /// Each ring's line width, as a fraction of the rings' diameter.
        public var ratio: Double {
            switch self {
            case .thin: 0.075
            case .regular: 0.1
            case .thick: 0.125
            }
        }
    }

    /// Outside to inside.
    public var order: [Ring]
    public var hidden: Set<Ring>
    public var videoColor: String
    public var qbankColor: String
    public var flashcardColor: String
    /// Ring colours for a subject that has its own, by subject ID. Subjects
    /// not listed use the shared colours above.
    public var subjectColors: [String: SubjectColors]
    /// Shade each subject's rings from its tag colour (darkest outside,
    /// lightest inside) unless the subject has its own colours.
    public var useTagColors: Bool
    public var thickness: Thickness
    public var cardMeasure: CardMeasure
    /// Overall percentage under the subject name in the middle.
    public var showPercent: Bool
    /// The subject a Subject Rings widget shows when it has none chosen in
    /// Edit Widget. Pick it in Settings, for when the widget's own picker
    /// won't open.
    public var defaultSubjectID: String?
    /// The subject each numbered Subject Rings widget ("Subject Rings 1"…"4")
    /// shows, by subject ID. Keys are "1"…"4".
    public var slotSubjects: [String: String]

    public static let slotCount = 4

    public static let defaultVideoColor = "#FA114F"
    public static let defaultQBankColor = "#A6FF00"
    public static let defaultFlashcardColor = "#00E5FF"

    /// One subject's own ring colours.
    public struct SubjectColors: Codable, Sendable, Equatable {
        public var video: String
        public var qbank: String
        public var flashcards: String

        public init(video: String, qbank: String, flashcards: String) {
            self.video = video
            self.qbank = qbank
            self.flashcards = flashcards
        }

        public subscript(ring: Ring) -> String {
            get {
                switch ring {
                case .video: video
                case .qbank: qbank
                case .flashcards: flashcards
                }
            }
            set {
                switch ring {
                case .video: video = newValue
                case .qbank: qbank = newValue
                case .flashcards: flashcards = newValue
                }
            }
        }
    }

    public init(
        order: [Ring] = Ring.allCases,
        hidden: Set<Ring> = [],
        videoColor: String = PlanRingSettings.defaultVideoColor,
        qbankColor: String = PlanRingSettings.defaultQBankColor,
        flashcardColor: String = PlanRingSettings.defaultFlashcardColor,
        subjectColors: [String: SubjectColors] = [:],
        useTagColors: Bool = true,
        thickness: Thickness = .regular,
        cardMeasure: CardMeasure = .seen,
        showPercent: Bool = false,
        defaultSubjectID: String? = nil,
        slotSubjects: [String: String] = [:]
    ) {
        self.order = order
        self.hidden = hidden
        self.videoColor = videoColor
        self.qbankColor = qbankColor
        self.flashcardColor = flashcardColor
        self.subjectColors = subjectColors
        self.useTagColors = useTagColors
        self.thickness = thickness
        self.cardMeasure = cardMeasure
        self.showPercent = showPercent
        self.defaultSubjectID = defaultSubjectID
        self.slotSubjects = slotSubjects
    }

    // Tolerates settings saved by older versions.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PlanRingSettings()
        let order = try c.decodeIfPresent([Ring].self, forKey: .order) ?? d.order
        // Keep every ring exactly once, whatever was stored.
        var seen = Set<Ring>()
        self.order = (order + Ring.allCases).filter { seen.insert($0).inserted }
        hidden = try c.decodeIfPresent(Set<Ring>.self, forKey: .hidden) ?? d.hidden
        videoColor = try c.decodeIfPresent(String.self, forKey: .videoColor) ?? d.videoColor
        qbankColor = try c.decodeIfPresent(String.self, forKey: .qbankColor) ?? d.qbankColor
        flashcardColor = try c.decodeIfPresent(String.self, forKey: .flashcardColor) ?? d.flashcardColor
        subjectColors = (try? c.decodeIfPresent([String: SubjectColors].self, forKey: .subjectColors)) ?? d.subjectColors
        useTagColors = try c.decodeIfPresent(Bool.self, forKey: .useTagColors) ?? d.useTagColors
        thickness = try c.decodeIfPresent(Thickness.self, forKey: .thickness) ?? d.thickness
        cardMeasure = try c.decodeIfPresent(CardMeasure.self, forKey: .cardMeasure) ?? d.cardMeasure
        showPercent = try c.decodeIfPresent(Bool.self, forKey: .showPercent) ?? d.showPercent
        defaultSubjectID = try c.decodeIfPresent(String.self, forKey: .defaultSubjectID)
        slotSubjects = (try? c.decodeIfPresent([String: String].self, forKey: .slotSubjects)) ?? [:]
    }

    /// The shared colour for `ring`, or `subjectID`'s own when it has one.
    public func colorHex(for ring: Ring, subjectID: String? = nil) -> String {
        if let subjectID, let own = subjectColors[subjectID] { return own[ring] }
        switch ring {
        case .video: return videoColor
        case .qbank: return qbankColor
        case .flashcards: return flashcardColor
        }
    }

    /// Sets the shared colour, or `subjectID`'s own when it has its own colours.
    public mutating func setColorHex(_ hex: String, for ring: Ring, subjectID: String? = nil) {
        if let subjectID, subjectColors[subjectID] != nil {
            subjectColors[subjectID]?[ring] = hex
            return
        }
        switch ring {
        case .video: videoColor = hex
        case .qbank: qbankColor = hex
        case .flashcards: flashcardColor = hex
        }
    }

    public func hasOwnColors(_ subjectID: String) -> Bool {
        subjectColors[subjectID] != nil
    }

    /// Gives `subjectID` its own colours (starting from the shared ones), or
    /// returns it to the shared colours.
    public mutating func setOwnColors(_ own: Bool, for subjectID: String) {
        if own {
            guard subjectColors[subjectID] == nil else { return }
            subjectColors[subjectID] = SubjectColors(video: videoColor, qbank: qbankColor, flashcards: flashcardColor)
        } else {
            subjectColors[subjectID] = nil
        }
    }

    /// Rings to draw for `subject`, outside to inside. No flashcard ring for
    /// a subject without cards; it appears once the subject has some.
    public func rings(for subject: PlanWidgetSubject) -> [PlanRingValue] {
        let visible: [Ring] = order.filter { ring in
            guard !hidden.contains(ring) else { return false }
            return ring != .flashcards || subject.hasCards
        }
        let shades = tagShades(for: subject, count: visible.count)
        return visible.enumerated().map { index, ring in
            let fraction: Double
            switch ring {
            case .video: fraction = subject.videoFraction
            case .qbank: fraction = subject.qbankFraction
            case .flashcards: fraction = subject.cardFraction(cardMeasure)
            }
            let hex = shades?[index] ?? colorHex(for: ring, subjectID: subject.id)
            return PlanRingValue(ring: ring, fraction: fraction, colorHex: hex)
        }
    }

    /// Brightness steps for 1, 2 or 3 rings, outside to inside. Three rings
    /// on #858585 give #585858, #707070 and #A0A0A0.
    private static let shadeSteps: [[Double]] = [[1], [0.7, 1.15], [0.66, 0.84, 1.2]]

    /// The tag colour's shades, outside to inside, when they apply: the
    /// option is on, the subject has no colours of its own and its tag has
    /// a colour.
    func tagShades(for subject: PlanWidgetSubject, count: Int) -> [String]? {
        guard useTagColors, count > 0, subjectColors[subject.id] == nil,
              let hex = subject.colorHex,
              let base = PlanRingSettings.rgb(hex)
        else { return nil }
        let steps = Self.shadeSteps[min(count, 3) - 1]
        return (0..<count).map { i in
            PlanRingSettings.hex(PlanRingSettings.scaled(base, by: steps[min(i, steps.count - 1)]))
        }
    }

    static func rgb(_ hex: String) -> (r: Double, g: Double, b: Double)? {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        return (Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
    }

    /// Scales HSB brightness. A lighter shade that runs out of brightness
    /// loses saturation instead, so it still reads lighter.
    static func scaled(_ c: (r: Double, g: Double, b: Double), by factor: Double) -> (r: Double, g: Double, b: Double) {
        let mx = max(c.r, c.g, c.b), mn = min(c.r, c.g, c.b)
        let delta = mx - mn
        var h = 0.0
        if delta > 0 {
            if mx == c.r { h = ((c.g - c.b) / delta).truncatingRemainder(dividingBy: 6) }
            else if mx == c.g { h = (c.b - c.r) / delta + 2 }
            else { h = (c.r - c.g) / delta + 4 }
            h /= 6
            if h < 0 { h += 1 }
        }
        var sat = mx == 0 ? 0 : delta / mx
        let wanted = mx * factor
        let v = min(1, wanted)
        if wanted > 1 { sat = max(0, sat - (wanted - 1) * sat / max(wanted, 0.0001)) }
        let i = Int(h * 6) % 6
        let f = h * 6 - Double(Int(h * 6))
        let p = v * (1 - sat), q = v * (1 - f * sat), t = v * (1 - (1 - f) * sat)
        switch i {
        case 0: return (v, t, p)
        case 1: return (q, v, p)
        case 2: return (p, v, t)
        case 3: return (p, q, v)
        case 4: return (t, p, v)
        default: return (v, p, q)
        }
    }

    static func hex(_ c: (r: Double, g: Double, b: Double)) -> String {
        func b(_ x: Double) -> Int { Int((max(0, min(1, x)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", b(c.r), b(c.g), b(c.b))
    }

    // MARK: Storage (device-local, shared with the widget)

    private static let key = "vitals.widget.rings"

    public static func load() -> PlanRingSettings {
        guard let data = AppGroup.defaults.data(forKey: key),
              let value = try? JSONDecoder().decode(PlanRingSettings.self, from: data)
        else { return PlanRingSettings() }
        return value
    }

    public func save() {
        if let data = try? JSONEncoder().encode(self) {
            AppGroup.defaults.set(data, forKey: Self.key)
        }
    }
}

public struct PlanRingValue: Sendable, Equatable, Identifiable {
    public var ring: PlanRingSettings.Ring
    public var fraction: Double
    public var colorHex: String

    public var id: PlanRingSettings.Ring { ring }

    public init(ring: PlanRingSettings.Ring, fraction: Double, colorHex: String) {
        self.ring = ring
        self.fraction = fraction
        self.colorHex = colorHex
    }
}

// MARK: - Drawing

public extension Color {
    /// `#RRGGBB`; nil for anything else.
    init?(planHex hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let value = UInt32(s, radix: 16) else { return nil }
        self.init(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }
}

/// Concentric rings in the style of Apple Fitness: a dim track under each
/// ring, round caps, outermost ring first. Fills to the square it is given.
public struct PlanRingsView<Center: View>: View {
    var rings: [PlanRingValue]
    var thickness: PlanRingSettings.Thickness
    var center: Center

    public init(rings: [PlanRingValue], thickness: PlanRingSettings.Thickness, @ViewBuilder center: () -> Center) {
        self.rings = rings
        self.thickness = thickness
        self.center = center()
    }

    public var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            let line = size * thickness.ratio
            let gap = line * 0.12
            ZStack {
                ForEach(Array(rings.enumerated()), id: \.element.id) { index, value in
                    let inset = CGFloat(index) * (line + gap)
                    ring(value, line: line)
                        .padding(inset + line / 2)
                }
                let innerInset = CGFloat(rings.count) * (line + gap)
                center
                    .frame(width: max(0, size - innerInset * 2) * 0.82)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(width: size, height: size)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .aspectRatio(1, contentMode: .fit)
    }

    private func ring(_ value: PlanRingValue, line: CGFloat) -> some View {
        let color = Color(planHex: value.colorHex) ?? Color(red: 0.94, green: 0.33, blue: 0.31)
        let fraction = max(0, min(1, value.fraction))
        return ZStack {
            Circle()
                .stroke(color.opacity(0.22), lineWidth: line)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(
                    AngularGradient(
                        colors: [color.opacity(0.75), color],
                        center: .center,
                        startAngle: .degrees(0),
                        endAngle: .degrees(360 * max(fraction, 0.01))
                    ),
                    style: StrokeStyle(lineWidth: line, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .animation(.smooth(duration: 0.8), value: fraction)
                // A closed ring glows, as Fitness does.
                .background {
                    Circle()
                        .stroke(color.opacity(fraction >= 1 ? 0.6 : 0), lineWidth: line)
                        .blur(radius: line * 0.35)
                }
                // A zero ring still shows its start cap, as Fitness does.
                .opacity(fraction > 0 ? 1 : 0)
            if fraction == 0 {
                Circle()
                    .trim(from: 0, to: 0.0001)
                    .stroke(color, style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }
        .accessibilityElement()
        .accessibilityLabel("\(value.ring.title) \(Int((fraction * 100).rounded())) percent")
    }
}

public extension PlanRingsView where Center == EmptyView {
    init(rings: [PlanRingValue], thickness: PlanRingSettings.Thickness) {
        self.init(rings: rings, thickness: thickness) { EmptyView() }
    }
}
