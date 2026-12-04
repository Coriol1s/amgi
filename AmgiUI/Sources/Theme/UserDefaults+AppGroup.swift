//
//  UserDefaults+AppGroup.swift
//  Theme
//
//  Created by Vladimir Gusev on 28.04.2026.
//

public import Foundation
import Security

public extension UserDefaults {
    /// App Group store shared across the iOS app, widget extension, and watch app.
    /// Falls back to `.standard` if the App Group entitlement is missing
    /// (e.g. running unit tests outside the app sandbox), so callers can always
    /// read/write something. Tests should pass in their own `UserDefaults` instance.
    ///
    /// Marked `nonisolated(unsafe)` because `UserDefaults` is documented thread-safe
    /// but not `Sendable`-conforming on this SDK. Required so the widget extension
    /// and watch app (non-main contexts) can read the same store.
    nonisolated(unsafe) static let amgiAppGroup: UserDefaults = {
        UserDefaults(suiteName: ThemeAppGroup.identifier) ?? .standard
    }()
}

/// A copy of `AppCore.AppGroup`'s resolution: Theme is dependency-free on
/// purpose, so it cannot import the canonical one. Keep the two in step.
/// AltStore and SideStore re-sign the group as `<base>.<TEAMID>`, so the base
/// name only works for builds signed with the original entitlements.
enum ThemeAppGroup {
    static let baseIdentifier = "group.com.amgiapp"

    static let identifier: String = {
        let fm = FileManager.default
        if fm.containerURL(forSecurityApplicationGroupIdentifier: baseIdentifier) != nil { return baseIdentifier }
        var candidates: [String] = []
        if let groups = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] {
            candidates += groups.filter { $0.hasPrefix(baseIdentifier) }
        }
        if let team = teamIdentifier() { candidates.append("\(baseIdentifier).\(team)") }
        for candidate in candidates where fm.containerURL(forSecurityApplicationGroupIdentifier: candidate) != nil {
            migrateDefaults(to: candidate)
            return candidate
        }
        return baseIdentifier
    }()

    private static func teamIdentifier() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "vitals.appgroup",
            kSecAttrAccount as String: "team",
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
            kSecReturnAttributes as String: true,
        ]
        var result: CFTypeRef?
        var status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            status = SecItemAdd(query as CFDictionary, &result)
        }
        guard status == errSecSuccess,
              let attributes = result as? [String: Any],
              let group = attributes[kSecAttrAccessGroup as String] as? String,
              let team = group.split(separator: ".").first,
              team.count == 10
        else { return nil }
        return String(team)
    }

    /// Same key and behaviour as AppCore, so whichever runs first copies the
    /// settings saved under the base name, once.
    private static func migrateDefaults(to group: String) {
        let migratedKey = "vitals.appgroup.migratedFromBase"
        guard let target = UserDefaults(suiteName: group), !target.bool(forKey: migratedKey) else { return }
        let old = UserDefaults.standard.persistentDomain(forName: baseIdentifier) ?? [:]
        for (key, value) in old where target.object(forKey: key) == nil {
            target.set(value, forKey: key)
        }
        target.set(true, forKey: migratedKey)
    }
}
