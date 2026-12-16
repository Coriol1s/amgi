//
//  AmgiAppIntentsPackage.swift
//  AmgiApp
//
//  The widget configuration intents live in WidgetFeature. The system looks
//  for an intent's code in the app as well as the widget, so the app includes
//  that package too; without it the Subject Rings picker can't load.
//

import AppIntents
import WidgetFeature

struct AmgiAppIntentsPackage: AppIntentsPackage {
    static var includedPackages: [any AppIntentsPackage.Type] {
        [WidgetFeatureIntentsPackage.self]
    }
}
