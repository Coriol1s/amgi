//
//  PlanComponents.swift
//  PlanFeature
//
//  Small building blocks shared by the Plan screens.
//

import AppCore
import SwiftUI
import Theme
import UI

/// A ring that fills toward a goal.
struct PlanRing: View {
    let value: Double
    let color: Color
    var lineWidth: CGFloat = 5

    @Environment(\.palette) private var palette

    var body: some View {
        ZStack {
            Circle().stroke(palette.surfaceElevated, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(0.001, min(1, value)))
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .animation(AmgiMotion.quick, value: value)
    }
}

/// Circular V / Q / F indicators used in Up Next, Global Search, and Evening Wrap-Up.
struct ChapterStageCircles: View {
    let videoDone: Bool
    let qbankDone: Bool
    let flashcardsDone: Bool
    var showQBank: Bool = true
    var showFlashcards: Bool = true
    var size: CGFloat = 24

    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 5) {
            circle("V", done: videoDone)
            if showQBank {
                circle("Q", done: qbankDone)
            }
            if showFlashcards {
                circle("F", done: flashcardsDone)
            }
        }
    }

    private func circle(_ letter: String, done: Bool) -> some View {
        Text(letter)
            .amgiFont(.micro)
            .foregroundStyle(done ? palette.positive : palette.textTertiary)
            .frame(width: size, height: size)
            .background(
                Circle().fill(done ? palette.positive.opacity(0.18) : palette.surfaceElevated)
            )
            .overlay(
                Circle().strokeBorder(done ? palette.positive.opacity(0.55) : palette.border.opacity(0.45), lineWidth: 1)
            )
            .accessibilityLabel("\(stageName(letter)): \(done ? "done" : "not done")")
    }

    private func stageName(_ letter: String) -> String {
        switch letter {
        case "V": "Video"
        case "Q": "QBank"
        case "F": "Flashcards"
        default: letter
        }
    }
}

/// A goal ring with its count and label underneath.
struct PlanGoalRing: View {
    let label: String
    let done: Int
    let goal: Int
    let color: Color
    var valueText: String? = nil

    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: AmgiSpacing.xs) {
            PlanRing(value: goal > 0 ? Double(done) / Double(goal) : 0, color: color)
                .frame(width: 60, height: 60)
                .overlay {
                    if done >= goal, goal > 0 {
                        Image(systemName: "checkmark")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(color)
                    }
                }
            Text(valueText ?? "\(done)/\(goal)")
                .amgiFont(.bodyEmphasis, .monospacedDigits)
                .foregroundStyle(palette.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(label)
                .amgiFont(.micro)
                .foregroundStyle(palette.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label): \(valueText ?? "\(done) of \(goal)")")
    }
}

/// A thin horizontal progress bar.
struct PlanBar: View {
    let value: Double
    let color: Color
    var height: CGFloat = 6

    @Environment(\.palette) private var palette

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(palette.surfaceElevated)
                Capsule().fill(color)
                    .frame(width: geo.size.width * max(0, min(1, value)))
            }
        }
        .frame(height: height)
        .animation(AmgiMotion.quick, value: value)
        .accessibilityHidden(true)
    }
}

/// A round 44-point tick button.
struct PlanCheckButton: View {
    let isOn: Bool
    let label: String
    var tint: Color? = nil
    /// What this tick stands for (`RewardKey`), when finishing it earns a reward.
    var rewardKey: String? = nil
    let action: () -> Void

    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .strokeBorder(isOn ? Color.clear : palette.textTertiary, lineWidth: 2)
                    .background(Circle().fill(isOn ? (tint ?? palette.positive) : Color.clear))
                    .frame(width: 26, height: 26)
                if isOn {
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .heavy))
                        .foregroundStyle(.white)
                }
            }
            .modifier(RewardPop(key: rewardKey, color: tint ?? palette.positive))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // A rewarded tick brings its own vibration.
        .sensoryFeedback(.success, trigger: isOn) { _, new in
            new && (rewardKey == nil || !RewardCenter.shared.settings.isOn)
        }
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "Done" : "Not done")
        .accessibilityAddTraits(.isToggle)
    }
}

/// Section heading used across the Plan screens.
struct PlanSectionHeader: View {
    let title: String
    var trailing: String? = nil

    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .amgiFont(.sectionHeading)
                .foregroundStyle(palette.textPrimary)
            Spacer()
            if let trailing {
                Text(trailing)
                    .amgiFont(.caption)
                    .foregroundStyle(palette.textSecondary)
            }
        }
        .padding(.horizontal, AmgiSpacing.xs)
    }
}

extension PlanPaceStatus {
    var label: String {
        switch self {
        case .noTarget: "No target date"
        case .done: "Syllabus done"
        case .onTrack: "On track"
        case .slightlyBehind: "Slightly behind"
        case .behind: "Behind"
        }
    }

    var symbol: String {
        switch self {
        case .noTarget: "calendar"
        case .done: "checkmark.seal.fill"
        case .onTrack: "checkmark.circle.fill"
        case .slightlyBehind: "exclamationmark.circle.fill"
        case .behind: "exclamationmark.triangle.fill"
        }
    }

    func color(_ palette: Palette) -> Color {
        switch self {
        case .noTarget: palette.textSecondary
        case .done, .onTrack: palette.positive
        case .slightlyBehind: palette.warning
        case .behind: palette.danger
        }
    }
}

extension Double {
    var percentText: String { "\(Int((self * 100).rounded()))%" }
}
