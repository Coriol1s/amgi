//
//  VitalsAppDelegate.swift
//  RootFeature
//
//  Answers UIKit's "which orientations?" question from `OrientationLock`, so
//  the phone stays portrait everywhere except the study timer.
//

import AppShared
public import UIKit

@MainActor
public final class VitalsAppDelegate: NSObject, UIApplicationDelegate {
    public func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        OrientationLock.mask
    }
}
