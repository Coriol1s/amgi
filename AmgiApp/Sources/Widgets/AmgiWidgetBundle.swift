//
//  AmgiWidgetBundle.swift
//  AmgiWidget
//
//  Created by Vladimir Gusev on 07.04.2026.
//

import AppIntents
import WidgetKit
import SwiftUI
import WidgetFeature

@main
struct AmgiWidgetBundle: WidgetBundle {
    var body: some Widget {
        AmgiWidget()
        PlanTasksWidget()
        PlanTimelineWidget()
        PlanSubjectRingsWidget()
        PlanSubjectRingsSlot1Widget()
        PlanSubjectRingsSlot2Widget()
        PlanSubjectRingsSlot3Widget()
        PlanSubjectRingsSlot4Widget()
        PlanProgressWidget()
        PlanTodayWidget()
        PlanUpNextWidget()
        PlanCountdownWidget()
        FocusLiveActivityWidget()
    }
}

/// Tells the system where the widget intents are: they're defined in WidgetFeature.
struct AmgiWidgetIntentsPackage: AppIntentsPackage {
    static var includedPackages: [any AppIntentsPackage.Type] {
        [WidgetFeatureIntentsPackage.self]
    }
}
