import Foundation

/// Fleet 2.0 removed usage statistics. Deletes what earlier versions stored for them:
/// token caches, the quota history file and the statistics preferences. Quota data,
/// accounts and provider logs are untouched.
enum StatisticsRemoval {
    static let files = ["usage-analytics-cache.json", "usage-analytics-files-cache.json", "weekly-quota-history.json"]
    static let preferenceKeys = ["analytics.autoRefresh.enabled", "analytics.autoRefresh.minutes",
                                 "analytics.selectedProviders", "quotaHistory.hourlyDays", "statistics.period"]

    static func purge(support: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                        .appendingPathComponent("AI Fleet", isDirectory: true),
                      defaults: UserDefaults = .standard) {
        for name in files {
            try? FileManager.default.removeItem(at: support.appendingPathComponent(name))
        }
        for key in preferenceKeys { defaults.removeObject(forKey: key) }
    }
}
