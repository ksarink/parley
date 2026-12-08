import Foundation

/// Until 0.1.0 Parley's bundle identifier was the placeholder `com.example.parley`; settings
/// (servers, friends, access tokens, audio) were stored under it. Copies them once to the
/// current identifier. Files in Application Support don't depend on it and stay where they are.
enum SettingsMigration {
    static let oldDomain = "com.example.parley"
    private static let doneKey = "SettingsMigratedFromPlaceholderID"

    static func run(into defaults: UserDefaults = .standard) {
        guard Bundle.main.bundleIdentifier != oldDomain, !defaults.bool(forKey: doneKey) else { return }
        defaults.set(true, forKey: doneKey)
        guard let old = defaults.persistentDomain(forName: oldDomain) else { return }
        // AppKit's own keys (window frames and such) start fresh.
        for (key, value) in old where !key.hasPrefix("NS") && defaults.object(forKey: key) == nil {
            defaults.set(value, forKey: key)
        }
    }
}
