#if DEBUG || FLEET_PREVIEW
import Foundation

/// Invented accounts and limits for Providers-tab tests, captures and the preview app.
/// Nothing here reads a real login, and release builds leave this file out.
enum ProviderMenuFixture {
    struct Link {
        let provider: String
        var windows: [(label: String, percent: Double, hours: Double?)] = []
        var credits: Int? = nil
        var failure: ProviderStatus.QuotaFailure? = nil
        var current = false
    }

    static func live(_ provider: String, _ windows: [(String, Double, Double?)], credits: Int? = nil,
                     current: Bool = false) -> Link {
        Link(provider: provider, windows: windows.map { (label: $0.0, percent: $0.1, hours: $0.2) },
             credits: credits, current: current)
    }

    static func dead(_ provider: String, _ failure: ProviderStatus.QuotaFailure, current: Bool = false) -> Link {
        Link(provider: provider, failure: failure, current: current)
    }

    /// Rows in the order the menu receives them: by provider name, then badge, with setup rows included.
    /// `launch` names the account that is the launch default of a provider, in place of the seeded one.
    static func rows(_ accounts: [(name: String, links: [Link])], setup: [String] = ["grok"],
                     idPrefix: String = "", launch: [String: String] = [:],
                     now: Date = Date()) -> [MenuAccountConnection] {
        var rows: [MenuAccountConnection] = []
        for (index, seed) in accounts.enumerated() {
            let id = "\(idPrefix)account-\(index)"
            let connections = seed.links.map {
                ProviderConnection(id: "\($0.provider)-\(index)", providerID: $0.provider, globalAssociation: true)
            }
            let account = FleetAccount(id: id, badgeIndex: index, name: seed.name,
                                       email: "account\(index)@example.test", connections: connections)
            for (link, connection) in zip(seed.links, connections) {
                rows.append(MenuAccountConnection(account: account, connection: connection,
                                                  status: status(link, id: connection.statusID, now: now),
                                                  isSelected: link.failure == nil,
                                                  isCurrentCLI: launch[link.provider].map { $0 == id } ?? link.current))
            }
        }
        for provider in setup {
            let account = FleetAccount(id: "setup:" + provider, badgeIndex: -1, name: "", email: "", connections: [])
            rows.append(MenuAccountConnection(account: account, connection: .global(provider),
                                              status: status(dead(provider, .cliMissing), id: provider, now: now),
                                              isSelected: false, isSetup: true))
        }
        return sortedAccountProviderRows(rows)
    }

    private static func status(_ link: Link, id: String, now: Date) -> ProviderStatus {
        let name = ProviderCatalog.definition(for: link.provider)?.name ?? link.provider
        guard let failure = link.failure else {
            let windows = link.windows.enumerated().map { index, window in
                ProviderLimitWindow(id: "w\(index)", label: window.label, remainingPercent: window.percent,
                                    resetAt: window.hours.map { now.addingTimeInterval($0 * 3600) },
                                    quotaGroup: link.provider == "antigravity" ? (window.label.contains("Claude") ? "Claude" : "Gemini") : nil)
            }
            return ProviderStatus(id: id, name: name, state: .ok, detail: "", lastUpdated: now,
                                  remainingPercent: link.windows.map(\.percent).min(), limitWindows: windows,
                                  resetCredits: link.credits.map { ResetCredits(availableCount: $0, expirations: []) },
                                  providerID: link.provider, authentication: .signedIn)
        }
        switch failure {
        case .cliMissing:
            return ProviderStatus(id: id, name: name, state: .notInstalled, detail: "CLI not installed",
                                  lastUpdated: nil, providerID: link.provider)
        case .signInRequired:
            return ProviderStatus(id: id, name: name, state: .noKey, detail: "Sign in required",
                                  lastUpdated: nil, providerID: link.provider)
        default:
            return ProviderStatus(id: id, name: name, state: .offline, detail: "Quota credentials expired",
                                  lastUpdated: now, providerID: link.provider, authentication: .signedIn,
                                  quotaState: .unavailable, quotaFailure: failure)
        }
    }

    private static let claude: [(String, Double, Double?)] = [("5h", 64, 2), ("7d", 81, 90), ("7d (Fable)", 72, 90)]
    private static let codex: [(String, Double, Double?)] = [("5h", 88, 3), ("7d", 18, 60)]
    private static let antigravity: [(String, Double, Double?)] =
        [("5h (Gemini)", 70, 3), ("7d (Gemini)", 90, 110), ("5h (Claude)", 35, 3), ("7d (Claude)", 60, 110)]

    static let fourAccounts: [(name: String, links: [Link])] = [
        ("Personal", [
            live("claude", claude, credits: 1), live("codex", codex, credits: 1),
            live("glm", [("5h", 100, nil), ("7d", 47, 96)], credits: 2, current: true),
            live("kimi", [("5h", 93, 4), ("7d", 78, 170), ("1m", 85, 520)], current: true),
            dead("antigravity", .credentialsExpired),
        ]),
        ("Work", [
            live("claude", [("5h", 22, 1), ("7d", 38, 50), ("7d (Fable)", 9, 50)], credits: 2, current: true),
            live("codex", [("5h", 41, 2), ("7d", 67, 120)], current: true),
        ]),
        ("Studio", [
            live("claude", [("5h", 100, nil), ("7d", 96, 140), ("7d (Fable)", 100, 140)], credits: 0),
            dead("qwen", .signInRequired),
        ]),
        ("Lab", [live("antigravity", antigravity, current: true)]),
    ]

    static let eightAccounts: [(name: String, links: [Link])] = fourAccounts + [
        ("Atlas", [live("claude", claude), live("codex", [("5h", 76, 2), ("7d", 54, 100)])]),
        ("Nimbus", [live("codex", [("5h", 12, 1), ("7d", 73, 150)]), dead("kimi", .credentialsExpired, current: true)]),
        ("Quartz", [live("antigravity", antigravity), live("claude", claude, credits: 3)]),
        ("Harbor", [live("claude", claude), dead("codex", .signInRequired)]),
    ]

    /// Accounts with one to nine providers, every mark and long provider names, for folded rows.
    /// Providers the catalog does not know are shown under the given name.
    static let oneToNine: [(name: String, links: [Link])] = {
        let pool: [Link] = [
            live("claude", claude, current: true), live("codex", codex), dead("kimi", .signInRequired),
            live("Northwind Assistant", [("5h", 71, 2)]), dead("qwen", .credentialsExpired),
            live("antigravity", antigravity), live("glm", [("5h", 8, 1)], current: true),
            live("Long Provider Name Studio", [("5h", 55, 3)]), live("grok", [("5h", 40, 2)]),
        ]
        let names = ["One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Northwind Research Collective"]
        return names.enumerated().map { index, name in (name: name, links: Array(pool.prefix(index + 1))) }
    }()

    /// The warnings sit at the end of a long account, where a line cut by position would lose them.
    static let warningsLast: [(name: String, links: [Link])] = [
        ("Personal", [
            live("antigravity", antigravity), live("claude", claude), dead("kimi", .signInRequired),
            dead("qwen", .credentialsExpired), live("Northwind Assistant", [("5h", 71, 2)]),
            live("codex", [("5h", 6, 1)]), live("glm", [("5h", 19, 1)]), live("grok", [("5h", 40, 2)], current: true),
        ]),
        ("Work", [live("claude", claude, current: true)]),
    ]

    /// One account with five providers, two of them without quota and one signed out, next to three small ones.
    static let fiveProviders: [(name: String, links: [Link])] = [
        ("Personal", [
            live("antigravity", antigravity), live("codex", [("5h", 7, 2), ("7d", 44, 60)]),
            dead("claude", .credentialsExpired), dead("kimi", .signInRequired), dead("qwen", .credentialsExpired),
        ]),
        ("Work", [live("codex", codex, current: true), dead("claude", .credentialsExpired)]),
        ("Studio", [live("claude", claude)]),
        ("Spare", [live("antigravity", antigravity, current: true)]),
    ]

    /// An account that holds every provider, and long names both open and folded.
    static let stress: [(name: String, links: [Link])] = [
        ("Personal", [live("claude", claude, credits: 1), live("codex", codex, current: true)]),
        ("Northwind Research Collective Europe", [
            live("claude", [("5h", 22, 1), ("7d", 38, 50), ("7d (Fable)", 9, 50)], credits: 2, current: true),
        ]),
        ("Everything", [
            live("antigravity", antigravity), live("claude", claude, credits: 1), live("codex", codex),
            live("glm", [("5h", 100, nil), ("7d", 47, 96)]), dead("grok", .signInRequired),
            live("kimi", [("5h", 9, 4), ("7d", 78, 170)]), dead("qwen", .credentialsExpired),
        ]),
        ("A spare account with a very long folded name", [live("claude", claude), dead("codex", .signInRequired)]),
    ]
}
#endif
