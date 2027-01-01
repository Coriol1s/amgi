//
//  BodyMapViews.swift
//  PlanFeature
//
//  The body map: each Medicine system is an organ that gains colour from
//  the bottom as its chapters are finished.
//

import AppCore
import CoreGraphics
import Foundation
import SwiftUI
import Theme
import UI
import UIKit

extension BodySystem {
    var color: Color { FocusStyle.hex(colorHex) ?? FocusStyle.ecgRed }

    fileprivate var imageName: String { "BodyMap-\(rawValue)" }

    /// Vessels and bones cover the whole body, so they stay off it until they're started.
    fileprivate var waitsUntilStarted: Bool { self == .hematology || self == .rheumatology }
}

// MARK: - The body

struct BodyMapFigure: View {
    let map: BodyMap
    /// Organs that have just been finished, which beat.
    var beating: Set<BodySystem> = []
    var onTap: ((BodySystem) -> Void)? = nil

    @State private var beat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var outline: Double { map.isComplete ? 1 : fraction(.acidBase) }

    private func fraction(_ organ: BodySystem) -> Double {
        guard let entry = map.entries[organ] else { return 0 }
        if entry.isDone { return 1 }
        // A little colour shows from the very first tick.
        return entry.fraction > 0 ? max(0.08, min(0.95, entry.fraction)) : 0
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Image("BodyMap-body", bundle: .module)
                    .resizable()
                    .opacity(0.45 + 0.55 * outline)
                    .shadow(color: BodySystem.acidBase.color.opacity(outline >= 1 ? 0.7 : 0), radius: 8)
                ForEach(BodySystem.allCases) { organ in
                    if let box = BodyMapLayout.boxes[organ], map.entries[organ] != nil {
                        organView(organ, size: CGSize(width: geo.size.width * box.width, height: geo.size.height * box.height))
                            .position(x: geo.size.width * box.midX, y: geo.size.height * box.midY)
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(coordinateSpace: .local) { point in
                guard let onTap, geo.size.width > 0, geo.size.height > 0 else { return }
                let spot = CGPoint(x: point.x / geo.size.width, y: point.y / geo.size.height)
                if let organ = BodyMapHitTest.organ(at: spot, among: visible) { onTap(organ) }
            }
        }
        .aspectRatio(BodyMapLayout.aspect, contentMode: .fit)
        // Without a tap of its own, touches go to whatever holds it.
        .allowsHitTesting(onTap != nil)
        .animation(reduceMotion ? nil : .smooth(duration: 0.9), value: map)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Body map, \(map.systemsDone) of \(map.entries.count) systems complete")
        .task(id: beating) {
            guard !reduceMotion, !beating.isEmpty else { return }
            for _ in 0..<3 {
                beat += 1
                try? await Task.sleep(for: .milliseconds(900))
                if Task.isCancelled { return }
            }
        }
    }

    private var visible: [BodySystem] {
        BodySystem.allCases.filter { map.entries[$0] != nil && (!$0.waitsUntilStarted || fraction($0) > 0) }
    }

    @ViewBuilder
    private func organView(_ organ: BodySystem, size: CGSize) -> some View {
        let amount = fraction(organ)
        Group {
            if organ == .ecg {
                ZStack {
                    PulseTrace(beats: 2, total: 2)
                        .stroke(organ.color.opacity(0.14), style: StrokeStyle(lineWidth: size.width * 0.02, lineCap: .round, lineJoin: .round))
                    PulseTrace(beats: amount * 2, total: 2)
                        .stroke(organ.color, style: StrokeStyle(lineWidth: size.width * 0.02, lineCap: .round, lineJoin: .round))
                        .opacity(amount > 0 ? 1 : 0)
                }
            } else {
                ZStack {
                    if !organ.waitsUntilStarted || amount > 0 {
                        Image(organ.imageName, bundle: .module)
                            .resizable()
                            .saturation(0)
                            .opacity(amount >= 1 ? 0 : 0.16)
                    }
                    Image(organ.imageName, bundle: .module)
                        .resizable()
                        .mask(alignment: .bottom) {
                            Rectangle().frame(height: size.height * amount)
                        }
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .phaseAnimator([1.0, 1.14, 1.0, 1.08, 1.0], trigger: beating.contains(organ) ? beat : 0) { view, scale in
            view.scaleEffect(scale)
        } animation: { _ in
            .easeInOut(duration: 0.13)
        }
    }
}

/// Finds the organ drawn at a spot, by looking at the pictures themselves: their boxes overlap.
@MainActor
private enum BodyMapHitTest {
    static func organ(at spot: CGPoint, among organs: [BodySystem]) -> BodySystem? {
        let here = organs.filter { BodyMapLayout.boxes[$0]?.contains(spot) == true }
        if let drawn = here.reversed().first(where: { isDrawn($0, at: spot) }) { return drawn }
        // A near miss: the smallest thing around it.
        func area(_ organ: BodySystem) -> CGFloat {
            BodyMapLayout.boxes[organ].map { $0.width * $0.height } ?? 1
        }
        return here.filter { !$0.waitsUntilStarted }.min { area($0) < area($1) }
    }

    private static func isDrawn(_ organ: BodySystem, at spot: CGPoint) -> Bool {
        guard let box = BodyMapLayout.boxes[organ],
              let image = UIImage(named: organ.imageName, in: .module, compatibleWith: nil)?.cgImage
        else { return false }
        let x = (spot.x - box.minX) / box.width * CGFloat(image.width)
        let y = (spot.y - box.minY) / box.height * CGFloat(image.height)
        var pixel: [UInt8] = [0, 0, 0, 0]
        return pixel.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            // Core Graphics counts y from the bottom.
            context.draw(image, in: CGRect(
                x: -x, y: y - CGFloat(image.height),
                width: CGFloat(image.width), height: CGFloat(image.height)
            ))
            return buffer[3] > 40
        }
    }
}

// MARK: - The card

/// The body with its systems listed, so an organ behind another can still be picked.
struct BodyMapCard: View {
    let map: BodyMap
    /// The Plan tab's version: a smaller body beside the systems nearest to done.
    var isCompact = false
    /// Opens a syllabus system's chapters.
    let onOpen: (String) -> Void

    @State private var selected: BodySystem?
    @Environment(\.palette) private var palette

    /// What the details show before anything is tapped.
    private var current: BodySystem? { selected ?? map.byNearestToDone.first }

    var body: some View {
        VStack(alignment: .leading, spacing: AmgiSpacing.md) {
            HStack(alignment: .firstTextBaseline) {
                Text("Body map")
                    .amgiFont(.bodyEmphasis)
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                Text("\(map.systemsDone) of \(map.entries.count) systems")
                    .amgiFont(.captionBold, .monospacedDigits)
                    .foregroundStyle(map.isComplete ? palette.positive : palette.textSecondary)
            }
            if isCompact {
                HStack(alignment: .center, spacing: AmgiSpacing.md) {
                    figure.frame(width: 150)
                    VStack(alignment: .leading, spacing: AmgiSpacing.xs) {
                        ForEach(map.byNearestToDone.prefix(3)) { row($0) }
                    }
                    .frame(maxWidth: .infinity)
                }
                details
            } else {
                figure
                    .frame(maxWidth: 340)
                    .frame(maxWidth: .infinity)
                details
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: AmgiSpacing.sm)], spacing: AmgiSpacing.xs) {
                    ForEach(map.byNearestToDone) { row($0) }
                }
            }
        }
        .sensoryFeedback(.selection, trigger: selected)
    }

    private var figure: some View {
        BodyMapFigure(map: map) { selected = $0 }
            .padding(AmgiSpacing.sm)
            // The artwork is drawn for a dark ground, in the light theme too.
            .background(RoundedRectangle(cornerRadius: AmgiRadius.card, style: .continuous).fill(FocusStyle.hex("#0B0F1A") ?? .black))
    }

    private func row(_ organ: BodySystem) -> some View {
        let entry = map.entries[organ]
        return Button {
            selected = organ
        } label: {
            HStack(spacing: AmgiSpacing.sm) {
                Circle()
                    .fill(organ.color)
                    .overlay(Circle().strokeBorder(palette.border, lineWidth: 1))
                    .frame(width: 10, height: 10)
                Text(entry?.name ?? "")
                    .amgiFont(.caption)
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 2)
                if entry?.isDone == true {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .heavy))
                        .foregroundStyle(palette.positive)
                        .accessibilityLabel("Complete")
                } else {
                    Text("\(entry?.done ?? 0)/\(entry?.total ?? 0)")
                        .amgiFont(.micro, .monospacedDigits)
                        .foregroundStyle(palette.textSecondary)
                }
            }
            .padding(.horizontal, AmgiSpacing.sm)
            .frame(minHeight: 44)
            .background(
                RoundedRectangle(cornerRadius: AmgiRadius.control, style: .continuous)
                    .fill(current == organ ? palette.surfaceElevated : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var details: some View {
        if let current, let entry = map.entries[current] {
            VStack(alignment: .leading, spacing: AmgiSpacing.sm) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.name)
                            .amgiFont(.bodyEmphasis)
                            .foregroundStyle(palette.textPrimary)
                        Text(entry.isDone ? "Complete" : "\(entry.done) of \(entry.total) chapters done")
                            .amgiFont(.caption, .monospacedDigits)
                            .foregroundStyle(palette.textSecondary)
                    }
                    Spacer()
                    Button("Chapters") { onOpen(entry.systemID) }
                        .amgiFont(.captionBold)
                        .foregroundStyle(palette.link)
                        .frame(minWidth: 44, minHeight: 44)
                        .buttonStyle(.plain)
                }
                PlanBar(value: entry.fraction, color: current.color)
            }
        }
    }
}
