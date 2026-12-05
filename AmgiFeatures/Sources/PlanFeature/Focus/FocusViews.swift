//
//  FocusViews.swift
//  PlanFeature
//
//  The study timer on screen: the full focus sheet (ring, Open Marrow,
//  Pause and Finish & Log), the mini bar that floats above the tab bar on
//  every tab, and the prompts that go with starting and finishing.
//  Coloured by the task's subject tag, with the ECG mark as its icon.
//

package import AnkiKit
import AppCore
import AppShared
package import Foundation
package import SwiftUI
import Theme
import UI
import UIKit

// MARK: - Style

enum FocusStyle {
    static let symbol = "waveform.path.ecg"
    /// Finish & Log: the blue of the design, fixed across themes.
    static let actionBlue = hex("#8AB4F8") ?? Color(red: 0.54, green: 0.71, blue: 0.97)
    /// Text on `actionBlue`.
    static let onActionBlue = hex("#0B1F3A") ?? Color(red: 0.04, green: 0.12, blue: 0.23)
    /// The timer's red when a task has no subject colour.
    static let ecgRed = hex("#FF453A") ?? Color(red: 1, green: 0.27, blue: 0.23)

    static func hex(_ value: String) -> Color? {
        UIColor(amgiHex: value).map { Color(uiColor: $0) }
    }

    static func color(_ focus: ActiveFocus?) -> Color {
        focus?.colorHex.flatMap(hex) ?? ecgRed
    }

    /// "Medicine • Video"
    static func badge(_ focus: ActiveFocus) -> String {
        [focus.subjectName, focus.kind?.title].compactMap { $0 }.joined(separator: " • ")
    }
}

/// The ECG mark in a tinted circle.
struct FocusGlyph: View {
    let color: Color
    var size: CGFloat = 44

    var body: some View {
        Image(systemName: FocusStyle.symbol)
            .font(.system(size: size * 0.45, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(Circle().fill(color.opacity(0.22)))
            .accessibilityHidden(true)
    }
}

// MARK: - Focus sheet

enum FocusClockMode: String, CaseIterable {
    case timer
    case countdown

    var title: String {
        switch self {
        case .timer: "Timer"
        case .countdown: "Countdown"
        }
    }
}

package struct FocusSheetView: View {
    let onStudyDeck: (DeckID) -> Void

    package init(onStudyDeck: @escaping (DeckID) -> Void) {
        self.onStudyDeck = onStudyDeck
    }

    @State private var focus = FocusModel.shared
    @State private var isFullscreen = false
    @AppStorage("vitals.focus.clockMode") private var clockModeRaw = FocusClockMode.timer.rawValue
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    private var clockMode: Binding<FocusClockMode> {
        Binding(
            get: { FocusClockMode(rawValue: clockModeRaw) ?? .timer },
            set: { clockModeRaw = $0.rawValue }
        )
    }

    package var body: some View {
        Group {
            if let active = focus.active {
                content(active)
            } else {
                ContentUnavailableView("No timer running", systemImage: FocusStyle.symbol, description: Text("Tap ▶ on a task in the Calendar to start one."))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background)
        .overlay(alignment: .top) { FocusToastBanner(focus: focus) }
        .fullScreenCover(isPresented: $isFullscreen) {
            FocusFullscreenView(
                clockMode: clockMode,
                onStudyDeck: { deck in
                    isFullscreen = false
                    focus.showSheet = false
                    onStudyDeck(deck)
                }
            )
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private func content(_ active: ActiveFocus) -> some View {
        let color = FocusStyle.color(active)
        let mode = clockMode.wrappedValue
        return TimelineView(.periodic(from: .now, by: 1)) { context in
            let now = context.date
            let stopped = active.isStopped(at: now)
            VStack(spacing: AmgiSpacing.lg) {
                // Top bar: subject badge + fullscreen button.
                ZStack {
                    let badge = FocusStyle.badge(active)
                    if !badge.isEmpty {
                        Text(badge)
                            .amgiFont(.captionBold)
                            .foregroundStyle(color)
                            .padding(.horizontal, AmgiSpacing.md)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(color.opacity(0.2)))
                    }
                    HStack {
                        Spacer()
                        Button {
                            isFullscreen = true
                        } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(palette.textSecondary)
                                .frame(width: 40, height: 40)
                                .background(Circle().fill(palette.surfaceElevated))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Fullscreen timer")
                    }
                }
                .padding(.horizontal, AmgiSpacing.lg)
                .padding(.top, AmgiSpacing.lg)

                Text(active.title)
                    .amgiFont(size: 28, weight: .bold, relativeTo: .largeTitle)
                    .foregroundStyle(palette.textPrimary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, AmgiSpacing.lg)

                FocusClockModePicker(mode: clockMode, tint: color, darkSurface: false)

                Spacer(minLength: 0)

                FlipClockTimerCard(
                    active: active,
                    now: now,
                    mode: mode,
                    color: color,
                    isFullscreen: false
                )
                .padding(.horizontal, AmgiSpacing.lg)

                FocusClockSubtitle(active: active, now: now, mode: mode, darkSurface: false)

                if let link = FocusSheetActions.linkTitle(active) {
                    Button {
                        FocusSheetActions.openLink(active, focus: focus, onStudyDeck: onStudyDeck)
                    } label: {
                        Label(link, systemImage: "arrow.up.right")
                            .labelStyle(TrailingIconLabelStyle())
                            .amgiFont(.bodyEmphasis)
                            .foregroundStyle(palette.textPrimary)
                            .padding(.horizontal, AmgiSpacing.xl)
                            .frame(minHeight: 50)
                            .background(RoundedRectangle(cornerRadius: AmgiRadius.control, style: .continuous).fill(palette.surfaceElevated))
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 0)

                HStack(spacing: AmgiSpacing.md) {
                    Button {
                        Task { await focus.togglePause() }
                    } label: {
                        Label(stopped ? "Resume" : "Pause", systemImage: stopped ? "play.fill" : "pause.fill")
                            .amgiFont(.bodyEmphasis)
                            .foregroundStyle(palette.textPrimary)
                            .frame(maxWidth: .infinity, minHeight: 56)
                            .background(Capsule().fill(palette.surfaceElevated))
                    }
                    .buttonStyle(.plain)
                    Button {
                        Task { await focus.finish() }
                    } label: {
                        Label("Finish & Log", systemImage: "checkmark.circle")
                            .amgiFont(.bodyEmphasis)
                            .foregroundStyle(FocusStyle.onActionBlue)
                            .frame(maxWidth: .infinity, minHeight: 56)
                            .background(Capsule().fill(FocusStyle.actionBlue))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, AmgiSpacing.lg)
                .padding(.bottom, AmgiSpacing.lg)
            }
        }
    }
}

private enum FocusSheetActions {
    static func linkTitle(_ active: ActiveFocus) -> String? {
        switch active.kind {
        case .video, .qbank: "Open Marrow"
        case .flashcards: "Open Flashcards"
        default: nil
        }
    }

    @MainActor
    static func openLink(_ active: ActiveFocus, focus: FocusModel, onStudyDeck: @escaping (DeckID) -> Void) {
        if active.kind == .flashcards {
            Task {
                if let deck = await focus.flashcardDeck() {
                    focus.showSheet = false
                    onStudyDeck(deck)
                }
            }
        } else {
            FocusMarrow.open()
        }
    }
}

// MARK: - Fullscreen flip clock

private struct FocusFullscreenView: View {
    @Binding var clockMode: FocusClockMode
    let onStudyDeck: (DeckID) -> Void

    @State private var focus = FocusModel.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let active = focus.active {
                let color = FocusStyle.color(active)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let now = context.date
                    let stopped = active.isStopped(at: now)
                    VStack(spacing: AmgiSpacing.lg) {
                        // Top bar: mode switcher, Open Marrow on top, exit fullscreen.
                        HStack(spacing: AmgiSpacing.md) {
                            FocusClockModePicker(mode: $clockMode, tint: color, darkSurface: true)

                            Spacer(minLength: AmgiSpacing.sm)

                            if let link = FocusSheetActions.linkTitle(active) {
                                Button {
                                    FocusSheetActions.openLink(active, focus: focus, onStudyDeck: onStudyDeck)
                                } label: {
                                    Label(link, systemImage: "arrow.up.right")
                                        .labelStyle(TrailingIconLabelStyle())
                                        .amgiFont(.captionBold)
                                        .foregroundStyle(Color.white)
                                        .padding(.horizontal, AmgiSpacing.lg)
                                        .frame(height: 38)
                                        .background(Capsule().fill(color.opacity(0.26)))
                                        .overlay(Capsule().stroke(color.opacity(0.55), lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                            }

                            Spacer(minLength: AmgiSpacing.sm)

                            Button {
                                dismiss()
                            } label: {
                                Image(systemName: "arrow.down.right.and.arrow.up.left")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(Color(white: 0.78))
                                    .frame(width: 38, height: 38)
                                    .background(Circle().fill(Color(white: 0.14)))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Exit fullscreen")
                        }
                        .padding(.horizontal, AmgiSpacing.lg)
                        .padding(.top, AmgiSpacing.md)

                        Spacer(minLength: 0)

                        FlipClockTimerCard(
                            active: active,
                            now: now,
                            mode: clockMode,
                            color: color,
                            isFullscreen: true
                        )
                        .padding(.horizontal, AmgiSpacing.xl)

                        VStack(spacing: 4) {
                            Text(active.title)
                                .amgiFont(.bodyEmphasis)
                                .foregroundStyle(Color(white: 0.72))
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                            FocusClockSubtitle(active: active, now: now, mode: clockMode, darkSurface: true)
                        }
                        .padding(.horizontal, AmgiSpacing.lg)

                        Spacer(minLength: 0)

                        HStack(spacing: AmgiSpacing.md) {
                            Button {
                                Task { await focus.togglePause() }
                            } label: {
                                Label(stopped ? "Resume" : "Pause", systemImage: stopped ? "play.fill" : "pause.fill")
                                    .amgiFont(.bodyEmphasis)
                                    .foregroundStyle(Color.white)
                                    .padding(.horizontal, AmgiSpacing.xl)
                                    .frame(minWidth: 136, minHeight: 48)
                                    .background(Capsule().fill(Color(white: 0.14)))
                            }
                            .buttonStyle(.plain)

                            Button {
                                dismiss()
                                Task { await focus.finish() }
                            } label: {
                                Label("Finish & Log", systemImage: "checkmark.circle")
                                    .amgiFont(.bodyEmphasis)
                                    .foregroundStyle(FocusStyle.onActionBlue)
                                    .padding(.horizontal, AmgiSpacing.xl)
                                    .frame(minWidth: 156, minHeight: 48)
                                    .background(Capsule().fill(FocusStyle.actionBlue))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.bottom, AmgiSpacing.lg)
                    }
                    .onChange(of: stopped) { _, isStopped in
                        UIApplication.shared.isIdleTimerDisabled = !isStopped
                    }
                    .onAppear {
                        UIApplication.shared.isIdleTimerDisabled = !stopped
                    }
                }
            }
        }
        .overlay(alignment: .top) { FocusToastBanner(focus: focus) }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onChange(of: focus.active == nil) { _, ended in
            if ended { dismiss() }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }
}

// MARK: - FlipClock components

private struct FocusClockModePicker: View {
    @Binding var mode: FocusClockMode
    let tint: Color
    let darkSurface: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 4) {
            ForEach(FocusClockMode.allCases, id: \.self) { item in
                let selected = mode == item
                Button {
                    withAnimation(AmgiMotion.standard) { mode = item }
                } label: {
                    Text(item.title)
                        .amgiFont(.captionBold)
                        .foregroundStyle(selected ? Color.white : (darkSurface ? Color(white: 0.65) : palette.textSecondary))
                        .padding(.horizontal, AmgiSpacing.md)
                        .padding(.vertical, 7)
                        .background(
                            Capsule().fill(selected ? tint.opacity(darkSurface ? 0.45 : 0.85) : Color.clear)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Capsule().fill(darkSurface ? Color(white: 0.13) : palette.surfaceElevated))
    }
}

private struct FocusClockSubtitle: View {
    let active: ActiveFocus
    let now: Date
    let mode: FocusClockMode
    let darkSurface: Bool
    @Environment(\.palette) private var palette

    var body: some View {
        let elapsed = active.elapsed(at: now)
        let overtime = max(0, elapsed - active.plannedSeconds)
        let stopped = active.isStopped(at: now)
        let secondary = darkSurface ? Color(white: 0.56) : palette.textSecondary

        HStack(spacing: 8) {
            if active.hitCap(at: now) {
                Text("Paused at 2× planned")
                    .amgiFont(.captionBold)
                    .foregroundStyle(palette.warning)
            } else if mode == .countdown, overtime > 0 {
                Text("Overtime +\(FocusFormat.clock(overtime))")
                    .amgiFont(.captionBold)
                    .monospacedDigit()
                    .foregroundStyle(palette.warning)
                if stopped {
                    Text("· Paused")
                        .amgiFont(.captionBold)
                        .foregroundStyle(secondary)
                }
            } else {
                Text("\(FocusFormat.duration(active.plannedSeconds)) planned")
                    .amgiFont(.body)
                    .foregroundStyle(secondary)
                if stopped {
                    Text("· Paused")
                        .amgiFont(.captionBold)
                        .foregroundStyle(secondary)
                }
            }
        }
    }
}

/// Split-flap clock framed by a rounded-rectangle progress border.
private struct FlipClockTimerCard: View {
    let active: ActiveFocus
    let now: Date
    let mode: FocusClockMode
    let color: Color
    let isFullscreen: Bool

    private var elapsed: TimeInterval { active.elapsed(at: now) }
    private var planned: TimeInterval { max(1, active.plannedSeconds) }

    private var displayedSeconds: TimeInterval {
        switch mode {
        case .timer: elapsed
        case .countdown: max(0, planned - elapsed)
        }
    }

    private var progress: Double {
        switch mode {
        case .timer: min(1, max(0, elapsed / planned))
        case .countdown: min(1, max(0, (planned - elapsed) / planned))
        }
    }

    private var segments: [String] {
        let total = max(0, Int(displayedSeconds.rounded(.down)))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return [String(format: "%02d", h), String(format: "%02d", m), String(format: "%02d", s)]
        }
        return [String(format: "%02d", m), String(format: "%02d", s)]
    }

    var body: some View {
        let count = segments.count
        let outerRadius: CGFloat = isFullscreen ? 34 : 26
        let innerRadius: CGFloat = isFullscreen ? 24 : 18
        let borderWidth: CGFloat = isFullscreen ? 6 : 5
        let inset: CGFloat = isFullscreen ? 18 : 14
        let spacing: CGFloat = isFullscreen ? 16 : 12
        let aspect: CGFloat = count == 3 ? 2.65 : 1.85

        GeometryReader { geo in
            let availW = geo.size.width
            let availH = geo.size.height
            let frameW = min(availW, availH * aspect)
            let frameH = frameW / aspect
            let cardW = (frameW - inset * 2 - spacing * CGFloat(count - 1)) / CGFloat(count)
            let cardH = frameH - inset * 2

            ZStack {
                // Dark recessed backdrop inside the rounded progress border.
                TopCenterRoundedRect(cornerRadius: outerRadius)
                    .fill(Color(white: 0.05))

                // Track border.
                TopCenterRoundedRect(cornerRadius: outerRadius)
                    .stroke(Color(white: 0.2), lineWidth: borderWidth)

                // Soft glow under the progress stroke.
                TopCenterRoundedRect(cornerRadius: outerRadius)
                    .trim(from: 0, to: progress)
                    .stroke(color.opacity(0.5), style: StrokeStyle(lineWidth: borderWidth + 4, lineCap: .round))
                    .blur(radius: 8)

                // Progress border sweeping clockwise from top-center.
                TopCenterRoundedRect(cornerRadius: outerRadius)
                    .trim(from: 0, to: progress)
                    .stroke(color, style: StrokeStyle(lineWidth: borderWidth, lineCap: .round))

                HStack(spacing: spacing) {
                    ForEach(Array(segments.enumerated()), id: \.offset) { _, text in
                        FlipDigitTile(
                            text: text,
                            cornerRadius: innerRadius,
                            countsDown: mode == .countdown
                        )
                        .frame(width: max(20, cardW), height: max(20, cardH))
                    }
                }
                .padding(inset)
            }
            .frame(width: frameW, height: frameH)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: isFullscreen ? 760 : 420)
        .frame(height: isFullscreen ? nil : 210)
        .frame(maxHeight: isFullscreen ? 380 : 220)
        .animation(AmgiMotion.standard, value: progress)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(mode == .countdown ? "Remaining" : "Elapsed") \(FocusFormat.clock(displayedSeconds))")
    }
}

/// One matte-black mechanical split-flap digit tile (e.g. "25" or "00").
/// When `text` changes, the old top half folds down 90° and the new bottom
/// half unfolds from 90° to flat, just like a physical flip clock.
private struct FlipDigitTile: View {
    let text: String
    let cornerRadius: CGFloat
    let countsDown: Bool

    @State private var current: String
    @State private var previous: String
    @State private var flipProgress: Double = 1

    init(text: String, cornerRadius: CGFloat, countsDown: Bool) {
        self.text = text
        self.cornerRadius = cornerRadius
        self.countsDown = countsDown
        _current = State(initialValue: text)
        _previous = State(initialValue: text)
    }

    var body: some View {
        MechanicalFlipCard(
            previous: previous,
            current: current,
            cornerRadius: cornerRadius,
            progress: flipProgress
        )
        .onChange(of: text) { oldValue, newValue in
            guard oldValue != newValue else { return }
            previous = oldValue
            current = newValue
            flipProgress = 0
            withAnimation(.easeInOut(duration: 0.45)) {
                flipProgress = 1
            }
        }
    }
}

private struct MechanicalFlipCard: View, Animatable {
    let previous: String
    let current: String
    let cornerRadius: CGFloat
    var progress: Double

    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let halfH = h / 2
            let fontSize = min(h * 0.78, w * 0.68)
            let splitHeight = max(2, h * 0.018)
            let isFirstHalf = progress < 0.5
            let topPhase = min(1, max(0, progress * 2))
            let bottomPhase = min(1, max(0, (progress - 0.5) * 2))

            ZStack {
                // Static background: new top half + old bottom half (new once settled).
                VStack(spacing: 0) {
                    flapHalf(text: current, isTop: true, width: w, fullHeight: h, fontSize: fontSize)
                    flapHalf(
                        text: progress >= 1 ? current : previous,
                        isTop: false,
                        width: w,
                        fullHeight: h,
                        fontSize: fontSize
                    )
                }

                // Animated flap: old top folding down (0...0.5), then new bottom unfolding (0.5...1).
                if progress < 1 {
                    if isFirstHalf {
                        VStack(spacing: 0) {
                            flapHalf(text: previous, isTop: true, width: w, fullHeight: h, fontSize: fontSize)
                                .overlay(Color.black.opacity(0.45 * topPhase))
                                .rotation3DEffect(
                                    .degrees(-90 * topPhase),
                                    axis: (x: 1, y: 0, z: 0),
                                    anchor: .bottom,
                                    perspective: 0.35
                                )
                            Spacer(minLength: halfH)
                        }
                    } else {
                        VStack(spacing: 0) {
                            Spacer(minLength: halfH)
                            flapHalf(text: current, isTop: false, width: w, fullHeight: h, fontSize: fontSize)
                                .overlay(Color.black.opacity(0.45 * (1 - bottomPhase)))
                                .rotation3DEffect(
                                    .degrees(90 * (1 - bottomPhase)),
                                    axis: (x: 1, y: 0, z: 0),
                                    anchor: .top,
                                    perspective: 0.35
                                )
                        }
                    }
                }

                // Classic center split hinge line.
                Rectangle()
                    .fill(Color.black.opacity(0.9))
                    .frame(height: splitHeight)
            }
        }
    }

    private func flapHalf(text: String, isTop: Bool, width: CGFloat, fullHeight: CGFloat, fontSize: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(
                    LinearGradient(
                        stops: [
                            .init(color: Color(white: 0.135), location: 0),
                            .init(color: Color(white: 0.105), location: 0.49),
                            .init(color: Color(white: 0.092), location: 0.51),
                            .init(color: Color(white: 0.118), location: 1),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(Color.white.opacity(0.05), lineWidth: 1)
                )

            Text(text)
                .font(.system(size: fontSize, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Color(white: 0.87))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
        }
        .frame(width: width, height: fullHeight)
        .frame(width: width, height: fullHeight / 2, alignment: isTop ? .top : .bottom)
        .clipped()
    }
}

/// Rounded rectangle whose path starts at top-center and runs clockwise, so
/// `.trim(from: 0, to: progress)` sweeps cleanly around the perimeter.
private struct TopCenterRoundedRect: Shape {
    var cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let r = min(cornerRadius, rect.width / 2, rect.height / 2)
        var p = Path()
        p.move(to: CGPoint(x: rect.midX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        p.addArc(
            center: CGPoint(x: rect.maxX - r, y: rect.minY + r),
            radius: r,
            startAngle: .degrees(-90),
            endAngle: .degrees(0),
            clockwise: false
        )
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        p.addArc(
            center: CGPoint(x: rect.maxX - r, y: rect.maxY - r),
            radius: r,
            startAngle: .degrees(0),
            endAngle: .degrees(90),
            clockwise: false
        )
        p.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        p.addArc(
            center: CGPoint(x: rect.minX + r, y: rect.maxY - r),
            radius: r,
            startAngle: .degrees(90),
            endAngle: .degrees(180),
            clockwise: false
        )
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        p.addArc(
            center: CGPoint(x: rect.minX + r, y: rect.minY + r),
            radius: r,
            startAngle: .degrees(180),
            endAngle: .degrees(270),
            clockwise: false
        )
        p.closeSubpath()
        return p
    }
}

/// Text, then the icon: "Open Marrow ↗".
private struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.title
            configuration.icon
        }
    }
}

/// Opens Marrow directly via `marrow://`. When Marrow isn't installed or the
/// scheme cannot be opened, shows a brief non-intrusive banner instead of
/// bouncing through the Shortcuts app.
package enum FocusMarrow {
    package static let url = URL(string: "marrow://")!
    package static let fallbackToast = "Timer started — switch to Marrow"

    @MainActor
    package static func open(
        canOpen: (URL) -> Bool = { UIApplication.shared.canOpenURL($0) },
        launch: (URL, @escaping @MainActor @Sendable (Bool) -> Void) -> Void = { url, completion in
            UIApplication.shared.open(url, options: [:]) { opened in
                Task { @MainActor in completion(opened) }
            }
        }
    ) {
        guard canOpen(url) else {
            FocusModel.shared.toast = fallbackToast
            return
        }
        launch(url) { opened in
            if !opened {
                FocusModel.shared.toast = fallbackToast
            }
        }
    }
}

// MARK: - Mini bar

/// The running timer above the tab bar, on every tab.
struct FocusMiniBar: View {
    @State private var focus = FocusModel.shared
    @Environment(\.palette) private var palette

    var body: some View {
        if let active = focus.active {
            let color = FocusStyle.color(active)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let stopped = active.isStopped(at: context.date)
                HStack(spacing: AmgiSpacing.md) {
                    FocusGlyph(color: color, size: 48)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(active.title)
                            .amgiFont(.captionBold)
                            .foregroundStyle(palette.textPrimary)
                            .lineLimit(1)
                        Text(FocusFormat.clock(active.elapsed(at: context.date)))
                            .amgiFont(size: 24, weight: .semibold, relativeTo: .title2)
                            .monospacedDigit()
                            .foregroundStyle(stopped ? palette.textSecondary : palette.textPrimary)
                    }
                    Spacer(minLength: 0)
                    roundButton(stopped ? "play.fill" : "pause.fill", label: stopped ? "Resume" : "Pause") {
                        Task { await focus.togglePause() }
                    }
                    roundButton("stop.fill", label: "Finish and log") {
                        Task { await focus.finish() }
                    }
                }
                .padding(.vertical, AmgiSpacing.sm)
                .padding(.horizontal, AmgiSpacing.sm)
                .amgiMaterial(.regular, in: Capsule(), interactive: true)
                .contentShape(Capsule())
                .onTapGesture { focus.showSheet = true }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Study timer: \(active.title)")
                .accessibilityAddTraits(.isButton)
            }
            .padding(.horizontal, AmgiSpacing.md)
            .padding(.bottom, AmgiSpacing.sm)
            .transition(AmgiMotion.slide(from: .bottom))
        }
    }

    private func roundButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(palette.textPrimary)
                .frame(width: 48, height: 48)
                .background(Circle().fill(palette.surfaceElevated.opacity(0.9)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

package extension View {
    /// Docks the running timer's mini bar at the bottom, above the tab bar.
    func focusMiniBar() -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) { FocusMiniBar() }
    }

    /// The timer's sheet and prompts. Apply once, at the root.
    func focusFlows(onStudyDeck: @escaping (DeckID) -> Void) -> some View {
        modifier(FocusFlows(onStudyDeck: onStudyDeck))
    }
}

// MARK: - Prompts

private struct FocusFlows: ViewModifier {
    let onStudyDeck: (DeckID) -> Void

    @State private var focus = FocusModel.shared

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if !focus.showSheet {
                    FocusToastBanner(focus: focus)
                }
            }
            .sheet(isPresented: $focus.showSheet, onDismiss: { focus.sheetDidDismiss() }) {
                FocusSheetView(onStudyDeck: onStudyDeck)
            }
            .sheet(item: $focus.qbankTarget) { target in
                NavigationStack {
                    LogQBankView(model: PlanModel.shared, chapterID: target.chapterID)
                }
            }
            .alert(
                startTitle,
                isPresented: Binding(get: { focus.startPrompt != nil }, set: { if !$0 { focus.startPrompt = nil } }),
                presenting: focus.startPrompt
            ) { prompt in
                switch prompt {
                case .marrow:
                    Button("Open Marrow") { FocusMarrow.open() }
                case .flashcards:
                    Button("Open Flashcards") {
                        Task {
                            if let deck = await focus.flashcardDeck() { onStudyDeck(deck) }
                        }
                    }
                }
                Button("Not Now", role: .cancel) {}
            } message: { prompt in
                switch prompt {
                case .marrow(let title):
                    Text("The timer for \(title) is running. Open Marrow to watch or practise?")
                case .flashcards(let title):
                    Text("The timer for \(title) is running. Open its flashcards?")
                }
            }
            .alert(
                "Finish \(focus.active?.title ?? "the running timer")?",
                isPresented: Binding(get: { focus.switchTarget != nil }, set: { if !$0 { focus.switchTarget = nil } })
            ) {
                Button("Finish & Start") { Task { await focus.confirmSwitch() } }
                Button("Cancel", role: .cancel) { focus.switchTarget = nil }
            } message: {
                Text("One timer runs at a time. Log the running one and start \(focus.switchTarget?.title ?? "this task")?")
            }
            .alert(
                focus.message ?? "",
                isPresented: Binding(get: { focus.message != nil }, set: { if !$0 { focus.message = nil } })
            ) {
                Button("OK", role: .cancel) { focus.message = nil }
            }
            .modifier(FocusCompletionDialogs(focus: focus))
    }
}

private struct FocusCompletionDialogs: ViewModifier {
    @Bindable var focus: FocusModel

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                focus.finishPrompt?.question ?? "",
                isPresented: Binding(get: { focus.finishPrompt != nil }, set: { if !$0 { focus.finishPrompt = nil } }),
                titleVisibility: .visible,
                presenting: focus.finishPrompt
            ) { prompt in
                Button(prompt.confirmTitle) {
                    Task { await focus.markDone(prompt.focus) }
                }
                Button("Not Yet", role: .cancel) {}
            } message: { prompt in
                Text("Logged \(FocusFormat.duration(prompt.logged)).")
            }
            .confirmationDialog(
                "Did you finish \(focus.marrowQuestion?.title ?? "it")?",
                isPresented: Binding(get: { focus.marrowQuestion != nil }, set: { if !$0 { focus.marrowQuestion = nil } }),
                titleVisibility: .visible,
                presenting: focus.marrowQuestion
            ) { asked in
                Button(asked.kind == .qbank ? "Log Score" : "Mark Watched") {
                    Task { await focus.answerMarrowQuestion(finished: true) }
                }
                Button("Not Now", role: .cancel) {
                    Task { await focus.answerMarrowQuestion(finished: false) }
                }
            } message: { _ in
                Text("The timer keeps running until you finish it.")
            }
            .confirmationDialog(
                "Mark \(focus.flashcardsPrompt?.title ?? "flashcards") completed?",
                isPresented: Binding(get: { focus.flashcardsPrompt != nil }, set: { if !$0 { focus.flashcardsPrompt = nil } }),
                titleVisibility: .visible,
                presenting: focus.flashcardsPrompt
            ) { prompt in
                Button("Mark Completed") {
                    Task { await focus.confirmFlashcardsCompleted(prompt) }
                }
                Button("Not Now", role: .cancel) {
                    focus.flashcardsPrompt = nil
                }
            } message: { prompt in
                if prompt.activeFocus != nil {
                    Text("Stops the timer and marks flashcards completed.")
                } else {
                    Text("Marks flashcards completed in your Plan.")
                }
            }
    }
}

private extension FocusFlows {
    var startTitle: String {
        switch focus.startPrompt {
        case .flashcards: "Open flashcards?"
        default: "Open Marrow?"
        }
    }
}

private struct FocusToastBanner: View {
    @Bindable var focus: FocusModel
    @Environment(\.palette) private var palette

    var body: some View {
        if let toast = focus.toast {
            Label(toast, systemImage: FocusStyle.symbol)
                .amgiFont(.captionBold)
                .foregroundStyle(palette.textPrimary)
                .padding(.horizontal, AmgiSpacing.lg)
                .padding(.vertical, AmgiSpacing.sm)
                .background(Capsule().fill(palette.surfaceElevated))
                .amgiChromeShadow(Capsule())
                .padding(.top, AmgiSpacing.md)
                .transition(.move(edge: .top).combined(with: .opacity))
                .allowsHitTesting(false)
                .task(id: toast) {
                    try? await Task.sleep(for: .seconds(3))
                    withAnimation(AmgiMotion.standard) {
                        if focus.toast == toast { focus.toast = nil }
                    }
                }
        }
    }
}
