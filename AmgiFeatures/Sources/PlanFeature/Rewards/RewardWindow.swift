//
//  RewardWindow.swift
//  PlanFeature
//
//  A window above the app, so a reward shows over any tab, sheet or cover.
//  It exists only while there's something to show, and lets every touch
//  outside the banner through to the app.
//

import AppCore
import SwiftUI
import Theme
import UIKit

final class RewardWindow: UIWindow {
    private static var current: RewardWindow?

    /// Shows the window in the scene in front. False when there isn't one.
    static func open() -> Bool {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive })
            ?? scenes.first(where: { $0.activationState == .foregroundInactive })
        else { return false }
        if let current, current.windowScene === scene {
            current.isHidden = false
            return true
        }
        close()
        let window = RewardWindow(windowScene: scene)
        window.windowLevel = .normal + 1
        window.backgroundColor = .clear
        let host = UIHostingController(rootView: RewardOverlayRoot())
        host.view.backgroundColor = .clear
        window.rootViewController = host
        window.isHidden = false
        current = window
        return true
    }

    static func close() {
        current?.isHidden = true
        current?.rootViewController = nil
        current = nil
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let center = RewardCenter.shared
        if center.isModal { return true }
        return center.banner != nil && center.bannerFrame.contains(point)
    }
}

private struct RewardOverlayRoot: View {
    @AppStorage(AppearancePreferences.Keys.appFont) private var appFontRaw = AppFont.editorial.rawValue

    var body: some View {
        RewardOverlayView()
            .themedRoot()
            .environment(\.appFont, AppFont(rawValue: appFontRaw) ?? .editorial)
    }
}
