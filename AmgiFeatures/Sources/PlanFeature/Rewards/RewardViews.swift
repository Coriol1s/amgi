//
//  RewardViews.swift
//  PlanFeature
//
//  What the rewards look like: the burst around a tick, the Today's pulse
//  card, the chapter banner, the card after a timer and the full screen.
//

import AppCore
package import SwiftUI
import Theme
import UI

// MARK: - Trace

/// An ECG with one beat per finished task. Animating `beats` draws the next one.
struct PulseTrace: Shape {
    var beats: Double
    var total: Int

    var animatableData: Double {
        get { beats }
        set { beats = newValue }
    }

    func path(in rect: CGRect) -> Path {
        // y runs from -0.28 to 1, so the baseline sits near the bottom.
        let unit = rect.height / 1.28
        let baseline = rect.minY + unit
        var path = Path()
        for (index, point) in RewardMath.trace(beats: beats, total: total).enumerated() {
            let p = CGPoint(x: rect.minX + rect.width * point.x, y: baseline - unit * point.y)
            if index == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        return path
    }
}

/// The trace over a faint line for what's still to do.
private struct PulseLine: View {
    let beats: Double
    let total: Int
    var lineWidth: CGFloat = 2.5

    @Environment(\.palette) private var palette

    var body: some View {
        PulseTrace(beats: beats, total: total)
            .stroke(FocusStyle.ecgRed, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
            .background {
                GeometryReader { geo in
                    Path { path in
                        let y = geo.size.height / 1.28
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: geo.size.width, y: y))
                    }
                    .stroke(palette.border, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [3, 5]))
                }
            }
            .accessibilityHidden(true)
    }
}

/// Today's tasks as a heartbeat, one beat for each one finished.
struct TodaysPulseCard: View {
    let done: Int
    let total: Int

    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        AmgiCard {
            VStack(alignment: .leading, spacing: AmgiSpacing.sm) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Today's pulse")
                        .amgiFont(.bodyEmphasis)
                        .foregroundStyle(palette.textPrimary)
                    Spacer()
                    Text("\(done) of \(total)")
                        .amgiFont(.captionBold, .monospacedDigits)
                        .foregroundStyle(done == total ? palette.positive : palette.textSecondary)
                        .contentTransition(.numericText(value: Double(done)))
                }
                PulseLine(beats: Double(done), total: total)
                    .frame(height: 46)
                Text(RewardMath.mood(done: done, total: total))
                    .amgiFont(.caption)
                    .foregroundStyle(palette.textSecondary)
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.9), value: done)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Today's pulse, \(done) of \(total) tasks done")
    }
}

// MARK: - Tick

/// A ring and sparks flying out of a tick, once.
struct TickBurst: View {
    let color: Color
    let sparks: Int

    @State private var out = false

    var body: some View {
        ZStack {
            Circle()
                .stroke(color, lineWidth: 2.5)
                .frame(width: 26, height: 26)
                .scaleEffect(out ? 2.5 : 0.8)
                .opacity(out ? 0 : 0.9)
            ForEach(0..<sparks, id: \.self) { index in
                Circle()
                    .fill(color)
                    .frame(width: 4.5, height: 4.5)
                    .offset(y: out ? (index.isMultiple(of: 2) ? -32 : -25) : -8)
                    .rotationEffect(.degrees(Double(index) / Double(max(1, sparks)) * 360))
                    .opacity(out ? 0 : 1)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            withAnimation(.easeOut(duration: 0.7)) { out = true }
        }
    }
}

/// Pops a tick and sends out its burst when the thing it stands for is finished here.
struct RewardPop: ViewModifier {
    let key: String?
    let color: Color

    @State private var burst: UUID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .phaseAnimator([1.0, 1.35, 0.92], trigger: burst) { view, scale in
                view.scaleEffect(scale)
            } animation: { _ in
                .spring(duration: 0.18, bounce: 0.4)
            }
            .overlay {
                if let burst {
                    TickBurst(color: color, sparks: RewardCenter.shared.settings.strength == .strong ? 12 : 0)
                        .id(burst)
                }
            }
            .onChange(of: RewardCenter.shared.tick) { _, tick in
                guard !reduceMotion, let key, let tick, tick.key == key else { return }
                burst = tick.id
            }
    }
}

/// A slow glow behind the last thing left.
struct LastOneGlow: ViewModifier {
    let isLast: Bool
    let color: Color

    @State private var bright = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.background {
            if isLast {
                RoundedRectangle(cornerRadius: AmgiRadius.control, style: .continuous)
                    .fill(color.opacity(bright ? 0.2 : 0.08))
                    .padding(.horizontal, -AmgiSpacing.xs)
                    .onAppear {
                        guard !reduceMotion else { return }
                        withAnimation(.easeInOut(duration: 1.6).repeatForever(autoreverses: true)) { bright = true }
                    }
                    .onDisappear { bright = false }
            }
        }
    }
}

/// "Last one", beside the details of the last thing left.
struct LastOneLabel: View {
    let color: Color

    var body: some View {
        Label("Last one", systemImage: "flag.checkered")
            .foregroundStyle(color)
    }
}

/// A tick to try the reward on, in Settings.
package struct RewardSampleTick: View {
    package init() {}

    package var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: 13, weight: .heavy))
            .foregroundStyle(.white)
            .frame(width: 26, height: 26)
            .background(Circle().fill(FocusStyle.ecgRed))
            .modifier(RewardPop(key: RewardCenter.sampleKey, color: FocusStyle.ecgRed))
            .frame(width: 44, height: 44)
            .accessibilityHidden(true)
    }
}

// MARK: - Overlay

struct RewardOverlayView: View {
    @State private var center = RewardCenter.shared

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear
            if let banner = center.banner {
                RewardBannerView(banner: banner)
                    .id(banner.id)
                    .onGeometryChange(for: CGRect.self) { proxy in
                        proxy.frame(in: .global)
                    } action: { frame in
                        center.bannerFrame = frame
                    }
                    .onTapGesture { center.dismissBanner() }
                    .transition(AmgiMotion.slide(from: .top))
            }
            if let card = center.card {
                RewardTimerCardView(card: card)
                    .id(card.id)
                    .transition(.opacity)
            }
            if let finale = center.finale {
                RewardFinaleView(finale: finale, confetti: center.settings.strength == .strong)
                    .id(finale.id)
                    .transition(.opacity)
            }
        }
    }
}

private struct RewardBannerView: View {
    let banner: RewardBanner

    @State private var beats = 0.0
    @State private var fill = 0.0
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var fraction: Double {
        banner.total > 0 ? Double(banner.done) / Double(banner.total) : 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AmgiSpacing.sm) {
            HStack(spacing: AmgiSpacing.md) {
                Image(systemName: banner.isBig ? "trophy.fill" : "checkmark.seal.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(banner.color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(banner.title)
                        .amgiFont(.bodyEmphasis)
                        .foregroundStyle(palette.textPrimary)
                    Text(banner.subtitle)
                        .amgiFont(.caption)
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                PulseTrace(beats: beats, total: 2)
                    .stroke(FocusStyle.ecgRed, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .frame(width: 72, height: 30)
                    .accessibilityHidden(true)
            }
            if banner.total > 1 { PlanBar(value: fill, color: banner.color, height: 5) }
            if let note = banner.note, !note.isEmpty {
                Text(note)
                    .amgiFont(.caption, .monospacedDigits)
                    .foregroundStyle(palette.textSecondary)
            }
        }
        .padding(AmgiSpacing.lg)
        .background(RoundedRectangle(cornerRadius: AmgiRadius.card, style: .continuous).fill(palette.surfaceElevated))
        .amgiChromeShadow(RoundedRectangle(cornerRadius: AmgiRadius.card, style: .continuous))
        .frame(maxWidth: 520)
        .padding(.horizontal, AmgiSpacing.lg)
        .padding(.top, AmgiSpacing.sm)
        .accessibilityElement(children: .combine)
        .onAppear {
            guard !reduceMotion else {
                beats = 2
                fill = fraction
                return
            }
            fill = banner.total > 0 ? max(0, Double(banner.done - 1) / Double(banner.total)) : 1
            withAnimation(.easeOut(duration: 0.9)) { beats = 2 }
            withAnimation(.smooth(duration: 0.7).delay(0.3)) { fill = fraction }
        }
    }
}

private struct RewardStat: View {
    let value: String
    let label: String

    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 2) {
            Text(value)
                .amgiFont(.cardTitle, .monospacedDigits)
                .foregroundStyle(palette.textPrimary)
            Text(label)
                .amgiFont(.micro)
                .foregroundStyle(palette.textSecondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

private struct RewardTimerCardView: View {
    let card: RewardTimerCard

    @State private var center = RewardCenter.shared
    @State private var ring = 0.0
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var target: Double {
        card.ringTotal > 0 ? Double(card.ringDone) / Double(card.ringTotal) : 1
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.6)
                .ignoresSafeArea()
                .onTapGesture { center.dismissCard() }
                .accessibilityHidden(true)
            ViewThatFits(in: .vertical) {
                content
                ScrollView { content }
            }
            .frame(maxWidth: 420)
            .padding(AmgiSpacing.lg)
        }
        .accessibilityAddTraits(.isModal)
        .onAppear {
            guard !reduceMotion, card.ringMoved, card.ringTotal > 0 else {
                ring = target
                return
            }
            ring = max(0, Double(card.ringDone - 1) / Double(card.ringTotal))
            withAnimation(.smooth(duration: 0.9).delay(0.35)) { ring = target }
        }
    }

    private var content: some View {
        VStack(spacing: AmgiSpacing.lg) {
            ringView
            VStack(spacing: AmgiSpacing.xs) {
                Text(card.title)
                    .amgiFont(.cardTitle)
                    .foregroundStyle(palette.textPrimary)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                Text(card.subtitle)
                    .amgiFont(.caption)
                    .foregroundStyle(palette.textSecondary)
                    .multilineTextAlignment(.center)
                if let note = card.note {
                    Text(note)
                        .amgiFont(.captionBold, .monospacedDigits)
                        .foregroundStyle(palette.positive)
                        .padding(.top, 2)
                }
            }
            HStack(alignment: .top, spacing: AmgiSpacing.sm) {
                RewardStat(value: FocusFormat.duration(card.sessionSeconds), label: "this session")
                if let early = card.minutesEarly {
                    RewardStat(value: "\(early)m", label: "under plan")
                }
                RewardStat(value: FocusFormat.duration(card.todaySeconds), label: "today")
            }
            buttons
        }
        .padding(AmgiSpacing.xl)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(palette.border, lineWidth: 1))
    }

    private var ringView: some View {
        ZStack {
            Circle().stroke(palette.surfaceElevated, lineWidth: 12)
            Circle()
                .trim(from: 0, to: max(0.001, min(1, ring)))
                .stroke(card.color, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 2) {
                Text("\(card.ringDone)/\(card.ringTotal)")
                    .amgiFont(.cardTitle, .monospacedDigits)
                    .foregroundStyle(palette.textPrimary)
                Text(card.ringLabel)
                    .amgiFont(.micro)
                    .foregroundStyle(palette.textSecondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
            .padding(.horizontal, 20)
        }
        .frame(width: 136, height: 136)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(card.ringDone) of \(card.ringTotal) \(card.ringLabel)")
    }

    private var buttons: some View {
        VStack(spacing: AmgiSpacing.sm) {
            Button {
                center.startNext(card)
            } label: {
                Text(card.next.map { "Next: \($0.title)" } ?? "Done")
                    .amgiFont(.bodyEmphasis)
                    .foregroundStyle(FocusStyle.onActionBlue)
                    .lineLimit(1)
                    .padding(.horizontal, AmgiSpacing.md)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(Capsule().fill(FocusStyle.actionBlue))
            }
            .buttonStyle(.plain)
            if !card.isSample {
                Button {
                    center.takeBreak(card)
                } label: {
                    Text("Take a break")
                        .amgiFont(.bodyEmphasis)
                        .foregroundStyle(palette.textPrimary)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background(Capsule().fill(palette.surfaceElevated))
                }
                .buttonStyle(.plain)
                HStack {
                    if card.prompt != nil {
                        Button("More options") { center.moreOptions(card) }
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    if card.next != nil {
                        Button("Not now") { center.dismissCard() }
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                }
                .amgiFont(.caption)
                .foregroundStyle(palette.textSecondary)
                .buttonStyle(.plain)
            }
        }
    }
}

private struct RewardFinaleView: View {
    let finale: RewardFinale
    let confetti: Bool

    @State private var center = RewardCenter.shared
    @State private var beats = 0.0
    @State private var shown = false
    /// Whether the organs just finished have lit up yet.
    @State private var lit = false
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            palette.background.opacity(0.97)
                .ignoresSafeArea()
            VStack(spacing: AmgiSpacing.xl) {
                Spacer()
                if let map = finale.map {
                    BodyMapFigure(map: lit ? map : Self.unlit(finale.organs, in: map), beating: lit ? finale.organs : [])
                        .frame(maxHeight: 340)
                } else {
                    PulseLine(beats: beats, total: max(1, finale.beats), lineWidth: 3.5)
                        .frame(height: 110)
                }
                VStack(spacing: AmgiSpacing.sm) {
                    Text(finale.title)
                        .amgiFont(.displayHero)
                        .foregroundStyle(palette.textPrimary)
                    Text(finale.subtitle)
                        .amgiFont(.body)
                        .foregroundStyle(palette.textSecondary)
                }
                .multilineTextAlignment(.center)
                .scaleEffect(shown ? 1 : 0.9)
                .opacity(shown ? 1 : 0)
                HStack(alignment: .top, spacing: AmgiSpacing.md) {
                    ForEach(finale.stats) { stat in
                        RewardStat(value: stat.value, label: stat.label)
                    }
                }
                .opacity(shown ? 1 : 0)
                Spacer()
                Button {
                    center.dismissFinale()
                } label: {
                    Text(finale.button)
                        .amgiFont(.bodyEmphasis)
                        .foregroundStyle(FocusStyle.onActionBlue)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(Capsule().fill(FocusStyle.actionBlue))
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: 460)
            .padding(AmgiSpacing.xl)
            if confetti, !reduceMotion {
                ConfettiView(colors: finale.colors)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { center.dismissFinale() }
        .accessibilityAddTraits(.isModal)
        .onAppear {
            guard !reduceMotion else {
                beats = Double(finale.beats)
                shown = true
                lit = true
                return
            }
            withAnimation(.easeInOut(duration: 1.3)) { beats = Double(finale.beats) }
            withAnimation(.spring(duration: 0.5, bounce: 0.25).delay(0.5)) { shown = true }
            Task {
                try? await Task.sleep(for: .milliseconds(500))
                lit = true
            }
        }
    }

    /// The map as it was before `organs` were finished.
    private static func unlit(_ organs: Set<BodySystem>, in map: BodyMap) -> BodyMap {
        var map = map
        for organ in organs {
            map.entries[organ]?.fraction = 0
            map.entries[organ]?.done = 0
        }
        return map
    }
}

/// Paper falling once. Each piece's path comes from its index, so nothing is stored per frame.
private struct ConfettiView: View {
    let colors: [Color]

    @State private var start = Date()
    @State private var finished = false

    private static let pieces = 90
    private static let length = 4.0

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: finished)) { timeline in
            let time = timeline.date.timeIntervalSince(start)
            Canvas { context, size in
                guard !colors.isEmpty, time < Self.length else { return }
                for index in 0..<Self.pieces {
                    Self.draw(index, at: time, color: colors[index % colors.count], size: size, in: context)
                }
            }
        }
        .task {
            try? await Task.sleep(for: .seconds(Self.length))
            finished = true
        }
    }

    /// A fixed "random" number in 0..<1 for piece `index`.
    private static func noise(_ index: Int, _ salt: Int) -> Double {
        let value = sin(Double(index) * 12.9898 + Double(salt) * 78.233) * 43758.5453
        return value - value.rounded(.down)
    }

    private static func draw(_ index: Int, at time: Double, color: Color, size: CGSize, in context: GraphicsContext) {
        let t = time - noise(index, 1) * 0.7
        guard t > 0 else { return }
        let sway = sin(t * (2 + 2 * noise(index, 2)) + Double(index)) * 18
        let x = size.width * noise(index, 3) + sway
        let y = -20 + size.height * (0.28 + 0.3 * noise(index, 4)) * t + 40 * t * t
        guard y < size.height + 20 else { return }
        var piece = context
        piece.opacity = max(0, min(1, (length - time) / 0.8))
        piece.translateBy(x: x, y: y)
        piece.rotate(by: .radians(t * (2 + 5 * noise(index, 5))))
        // Narrowing and widening reads as tumbling.
        let width = 8 * abs(cos(t * (3 + 3 * noise(index, 6)))) + 1
        piece.fill(Path(CGRect(x: -width / 2, y: -5, width: width, height: 10)), with: .color(color))
    }
}
