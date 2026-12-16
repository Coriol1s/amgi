//
//  WidgetIntentsPackage.swift
//  WidgetFeature
//
//  The widget intents (Choose Subject and its subject list) live in this
//  framework, not in the widget extension. Declaring the framework as an
//  App Intents package, and including it from the extension, makes the
//  system find them. Without it the Subject picker sits on "Loading…" and
//  closes.
//

public import AppIntents

public struct WidgetFeatureIntentsPackage: AppIntentsPackage {}
