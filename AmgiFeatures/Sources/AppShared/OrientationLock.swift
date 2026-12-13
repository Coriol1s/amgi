//
//  OrientationLock.swift
//  AppShared
//
//  The app is portrait-only on iPhone, except while the study timer is on
//  screen, which may turn to landscape. Screens ask for landscape with
//  `acquire()` and hand it back with `release()`; the app delegate answers
//  UIKit's orientation question from `mask`. iPad keeps every orientation.
//

public import UIKit

@MainActor
public enum OrientationLock {
    /// Screens currently asking for landscape.
    private static var holders = 0

    /// What the app delegate reports as supported right now.
    public static var mask: UIInterfaceOrientationMask {
        if UIDevice.current.userInterfaceIdiom == .pad { return .all }
        return holders > 0 ? .allButUpsideDown : .portrait
    }

    /// Lets the interface turn to landscape until a matching `release()`.
    public static func acquire() {
        holders += 1
        refresh(rotateToPortrait: false)
    }

    /// Ends one `acquire()`. When the last one goes, a phone left in
    /// landscape turns back to portrait.
    public static func release() {
        holders = max(0, holders - 1)
        if holders == 0 { refresh(rotateToPortrait: true) }
    }

    private static func refresh(rotateToPortrait: Bool) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        for scene in scenes {
            for window in scene.windows {
                window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            }
            guard rotateToPortrait, UIDevice.current.userInterfaceIdiom != .pad,
                  scene.interfaceOrientation.isLandscape else { continue }
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait)) { _ in }
        }
    }
}
