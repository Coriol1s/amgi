//
//  AppGroup.swift
//  AppCore
//
//  Created by Vladimir Gusev on 20.08.2026.
//

public import Foundation
import Security

/// The App Group container shared by the app, the widget extension, and the
/// watch.
///
/// Canonical for everything that can see `AppCore`. One copy of the
/// resolution lives outside that reach and must be kept in sync by hand:
/// `Theme/UserDefaults+AppGroup.swift` (Theme is deliberately
/// dependency-free, so it cannot import this). The two `.entitlements` files
/// name the base identifier.
public enum AppGroup: Sendable {
    /// The identifier in the entitlements files.
    public static let baseIdentifier = "group.com.amgiapp"

    /// The identifier this install can actually use. AltStore and SideStore
    /// re-sign with `<base>.<TEAMID>`, so the base name has no container on a
    /// sideloaded install and app and widget can't share data through it.
    public static let identifier: String = AppGroupResolver.resolve(base: baseIdentifier)

    /// Shared defaults, falling back to `.standard` when the entitlement is
    /// missing, which is the case in previews and unit tests.
    public static var defaults: UserDefaults {
        UserDefaults(suiteName: identifier) ?? .standard
    }
}

/// Finds the usable app group and, the first time a re-signed one is used,
/// copies over settings the app saved under the base name while it couldn't
/// reach the shared container.
enum AppGroupResolver {
    static func resolve(base: String) -> String {
        let fm = FileManager.default
        if fm.containerURL(forSecurityApplicationGroupIdentifier: base) != nil { return base }
        for candidate in candidates(base: base) where fm.containerURL(forSecurityApplicationGroupIdentifier: candidate) != nil {
            migrateDefaults(from: base, to: candidate)
            return candidate
        }
        return base
    }

    private static func candidates(base: String) -> [String] {
        var result: [String] = []
        // AltStore lists the groups it signed with.
        if let groups = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] {
            result += groups.filter { $0.hasPrefix(base) }
        }
        if let team = teamIdentifier() {
            result.append("\(base).\(team)")
        }
        return result
    }

    /// The signing team, read from the default keychain access group
    /// (`TEAMID.bundle.id`) of a small marker item.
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

    private static let migratedKey = "vitals.appgroup.migratedFromBase"

    private static func migrateDefaults(from base: String, to group: String) {
        guard let target = UserDefaults(suiteName: group), !target.bool(forKey: migratedKey) else { return }
        let old = UserDefaults.standard.persistentDomain(forName: base) ?? [:]
        for (key, value) in old where target.object(forKey: key) == nil {
            target.set(value, forKey: key)
        }
        target.set(true, forKey: migratedKey)
    }
}
