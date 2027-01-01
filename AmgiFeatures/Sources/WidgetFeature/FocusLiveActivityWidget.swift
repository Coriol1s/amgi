//
//  FocusLiveActivityWidget.swift
//  WidgetFeature
//
//  The study timer on the Lock Screen and in the Dynamic Island: the ECG
//  mark and a self-updating clock when compact; subject, title, clock,
//  progress against the plan, and Pause / Finish & Log when expanded.
//  The clock and the bar run on their own from the start date, so nothing
//  has to update them every second.
//

import ActivityKit
import AppCore
import AppIntents
public import SwiftUI
import Theme
import UIKit
public import WidgetKit

public struct FocusLiveActivityWidget: Widget {
    public init() {}

    public var body: some WidgetConfiguration {
        ActivityConfiguration(for: FocusActivityAttributes.self) { context in
            FocusLockScreenView(attributes: context.attributes, state: context.state, isStale: context.isStale)
                .activityBackgroundTint(FocusLiveStyle.background)
                .activitySystemActionForegroundColor(FocusLiveStyle.text)
                .widgetURL(FocusLink.open)
        } dynamicIsland: { context in
            let color = FocusLiveStyle.color(context.attributes.colorHex)
            let stopped = context.state.isEffectivelyStopped(isStale: context.isStale)
            let capped = context.state.isCapped(isStale: context.isStale)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    FocusLiveGlyph(color: color, size: 44)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    // Balances the glyph so the title stays centred.
                    Color.clear.frame(width: 44, height: 44)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 4) {
                        if let badge = FocusLiveStyle.badge(context.attributes) {
                            Text(badge)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(color)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(color.opacity(0.22)))
                        }
                        Text(context.attributes.title)
                            .font(.system(size: 19, weight: .bold))
                            .foregroundStyle(FocusLiveStyle.text)
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if let note = context.state.doneNote {
                        FocusDoneRow(note: note, color: color)
                            .padding(.horizontal, 4)
                    } else if context.state.askFinished {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Closed Marrow? Did you finish it?")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(FocusLiveStyle.secondaryText)
                                .frame(maxWidth: .infinity)
                            FocusAskButtons(attributes: context.attributes)
                        }
                        .padding(.horizontal, 4)
                    } else {
                        VStack(spacing: 8) {
                            FocusLiveClock(state: context.state, isStale: context.isStale)
                                .font(.system(size: 44, weight: .semibold))
                                .foregroundStyle(stopped ? FocusLiveStyle.secondaryText : FocusLiveStyle.text)
                                .frame(maxWidth: .infinity)
                            if capped {
                                Text("Paused at 2× planned")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(FocusLiveStyle.amber)
                            }
                            FocusLiveProgress(state: context.state, isStale: context.isStale, color: color)
                            FocusLiveButtons(state: context.state, isStale: context.isStale)
                        }
                        .padding(.horizontal, 4)
                    }
                }
            } compactLeading: {
                if context.state.doneNote != nil {
                    FocusDoneTick(color: color, size: 24)
                } else {
                    FocusLiveGlyph(color: color, size: 24)
                }
            } compactTrailing: {
                FocusLiveClock(state: context.state, isStale: context.isStale)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(stopped ? FocusLiveStyle.secondaryText : FocusLiveStyle.text)
                    .frame(maxWidth: 64)
            } minimal: {
                Image(systemName: stopped ? "pause.fill" : FocusLiveStyle.symbol)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(stopped ? FocusLiveStyle.secondaryText : color)
            }
            .widgetURL(FocusLink.open)
            .keylineTint(color)
        }
    }
}

// MARK: - Lock Screen

struct FocusLockScreenView: View {
    let attributes: FocusActivityAttributes
    let state: FocusActivityAttributes.ContentState
    var isStale: Bool = false

    var body: some View {
        if let note = state.doneNote {
            VStack(alignment: .leading, spacing: 10) {
                Text(attributes.title)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(FocusLiveStyle.text)
                    .lineLimit(1)
                FocusDoneRow(note: note, color: FocusLiveStyle.color(attributes.colorHex))
            }
            .padding(16)
        } else if state.askFinished {
            FocusAskView(attributes: attributes)
                .padding(16)
        } else {
            timer
        }
    }

    private var timer: some View {
        let color = FocusLiveStyle.color(attributes.colorHex)
        let stopped = state.isEffectivelyStopped(isStale: isStale)
        let capped = state.isCapped(isStale: isStale)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(attributes.title)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(FocusLiveStyle.text)
                    .lineLimit(1)
                if let subject = attributes.subjectName {
                    Text("• \(subject)")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(FocusLiveStyle.secondaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: FocusLiveStyle.symbol)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(color)
            }
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                FocusLiveClock(state: state, isStale: isStale)
                    .font(.system(size: 40, weight: .semibold))
                    .foregroundStyle(stopped ? FocusLiveStyle.secondaryText : FocusLiveStyle.text)
                if capped {
                    Text("Paused at 2× planned")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(FocusLiveStyle.amber)
                        .lineLimit(1)
                }
            }
            FocusLiveProgress(state: state, isStale: isStale, color: color)
            FocusLiveButtons(state: state, isStale: isStale)
        }
        .padding(16)
    }
}

// MARK: - Finished

/// A full ring with a tick, in the subject's colour.
struct FocusDoneTick: View {
    let color: Color
    let size: CGFloat

    var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: size * 0.46, weight: .heavy))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .overlay(Circle().strokeBorder(color, lineWidth: max(2, size * 0.1)))
            .transition(.scale.combined(with: .opacity))
    }
}

/// "Done. Logged 42m", shown for a few seconds after Mark Watched.
struct FocusDoneRow: View {
    let note: String
    let color: Color

    var body: some View {
        HStack(spacing: 14) {
            FocusDoneTick(color: color, size: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text("Done")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(FocusLiveStyle.text)
                Text(note)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(FocusLiveStyle.secondaryText)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Closed Marrow?

/// "Closed Marrow? Did you finish …?" with its two buttons, shown in place
/// of the timer after Marrow closes.
struct FocusAskView: View {
    let attributes: FocusActivityAttributes

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: FocusLiveStyle.symbol)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(FocusLiveStyle.red)
                    .frame(width: 26, height: 26)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(FocusLiveStyle.buttonFill))
                Text("Vitals")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(FocusLiveStyle.secondaryText)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Closed Marrow?")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(FocusLiveStyle.text)
                Text("Did you finish \(attributes.title)?")
                    .font(.system(size: 17))
                    .foregroundStyle(FocusLiveStyle.secondaryText)
                    .lineLimit(2)
            }
            FocusAskButtons(attributes: attributes)
        }
    }
}

/// Mark Watched (or Log Score for a QBank) and Not Now.
struct FocusAskButtons: View {
    let attributes: FocusActivityAttributes

    var body: some View {
        HStack(spacing: 10) {
            if attributes.isQBank {
                if let url = FocusLink.logScore {
                    Link(destination: url) { pill("Log Score", symbol: nil) }
                }
            } else {
                Button(intent: FocusMarkWatchedIntent()) { pill("Mark Watched", symbol: nil) }
                    .buttonStyle(.plain)
            }
            Button(intent: FocusNotNowIntent()) { pill("Not Now", symbol: nil) }
                .buttonStyle(.plain)
        }
    }

    private func pill(_ title: String, symbol: String?) -> some View {
        Group {
            if let symbol {
                Label(title, systemImage: symbol)
            } else {
                Text(title)
            }
        }
        .font(.system(size: 16, weight: .semibold))
        .foregroundStyle(FocusLiveStyle.text)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(maxWidth: .infinity, minHeight: 46)
        .background(Capsule().fill(FocusLiveStyle.buttonFill))
    }
}

// MARK: - Pieces

/// Counts up on its own while running; shows the paused or capped time otherwise.
struct FocusLiveClock: View {
    let state: FocusActivityAttributes.ContentState
    var isStale: Bool = false

    var body: some View {
        Group {
            if !state.isEffectivelyStopped(isStale: isStale), let start = state.countStart, let cap = state.capDate, cap > start {
                Text(timerInterval: start...cap, pauseTime: nil, countsDown: false, showsHours: true)
            } else {
                Text(FocusFormat.clock(state.displayedElapsed(isStale: isStale)))
            }
        }
        .monospacedDigit()
        .multilineTextAlignment(.center)
        .lineLimit(1)
        .minimumScaleFactor(0.6)
    }
}

/// Elapsed against planned; fills on its own while running.
struct FocusLiveProgress: View {
    let state: FocusActivityAttributes.ContentState
    var isStale: Bool = false
    let color: Color

    var body: some View {
        Group {
            if !state.isEffectivelyStopped(isStale: isStale), let start = state.countStart, state.plannedSeconds > 0 {
                ProgressView(
                    timerInterval: start...start.addingTimeInterval(state.plannedSeconds),
                    countsDown: false,
                    label: { EmptyView() },
                    currentValueLabel: { EmptyView() }
                )
            } else {
                ProgressView(value: state.fraction(isStale: isStale))
            }
        }
        .progressViewStyle(.linear)
        .tint(color)
        .background(Capsule().fill(color.opacity(0.22)))
    }
}

struct FocusLiveButtons: View {
    let state: FocusActivityAttributes.ContentState
    var isStale: Bool = false

    var body: some View {
        let capped = state.isCapped(isStale: isStale)
        let stopped = state.isEffectivelyStopped(isStale: isStale)
        HStack(spacing: 10) {
            if !capped {
                Button(intent: FocusPauseResumeIntent()) {
                    Label(stopped ? "Resume" : "Pause", systemImage: stopped ? "play.fill" : "pause.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(FocusLiveStyle.text)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Capsule().fill(FocusLiveStyle.buttonFill))
                }
                .buttonStyle(.plain)
            }
            if let url = FocusLink.finish {
                Link(destination: url) {
                    Label("Finish & Log", systemImage: "checkmark.circle")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(FocusLiveStyle.onBlue)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Capsule().fill(FocusLiveStyle.blue))
                }
            }
        }
    }
}

struct FocusLiveGlyph: View {
    let color: Color
    let size: CGFloat

    var body: some View {
        Image(systemName: FocusLiveStyle.symbol)
            .font(.system(size: size * 0.48, weight: .bold))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(Circle().fill(color.opacity(0.24)))
    }
}

enum FocusLiveStyle {
    static let symbol = "waveform.path.ecg"
    static let background = hex("#0E0F12") ?? Color(red: 0.05, green: 0.06, blue: 0.07)
    static let text = hex("#FFFFFF") ?? Color(red: 1, green: 1, blue: 1)
    static let secondaryText = hex("#9EA3AE") ?? Color(red: 0.62, green: 0.64, blue: 0.68)
    static let buttonFill = hex("#2C2D33") ?? Color(red: 0.17, green: 0.18, blue: 0.2)
    static let blue = hex("#8AB4F8") ?? Color(red: 0.54, green: 0.71, blue: 0.97)
    static let onBlue = hex("#0B1F3A") ?? Color(red: 0.04, green: 0.12, blue: 0.23)
    static let red = hex("#FF453A") ?? Color(red: 1, green: 0.27, blue: 0.23)
    static let amber = hex("#FFB74D") ?? Color(red: 1, green: 0.72, blue: 0.30)

    static func hex(_ value: String) -> Color? {
        UIColor(amgiHex: value).map { Color(uiColor: $0) }
    }

    static func color(_ hex: String?) -> Color {
        hex.flatMap { self.hex($0) } ?? red
    }

    static func badge(_ attributes: FocusActivityAttributes) -> String? {
        let parts = [attributes.subjectName, attributes.kindTitle].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " • ")
    }
}
