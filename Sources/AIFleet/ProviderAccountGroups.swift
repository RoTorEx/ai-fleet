import Foundation

/// Amber starts at a quarter of the quota left, vermilion at a tenth.
enum QuotaLevel {
    case normal, low, critical

    init(remainingPercent: Double) {
        self = remainingPercent <= 10 ? .critical : remainingPercent <= 25 ? .low : .normal
    }
}

/// One account of the Providers tab with the provider connections it holds.
struct MenuAccountGroup: Identifiable {
    let account: FleetAccount
    /// Working connections first; each half keeps the provider-name order.
    let rows: [MenuAccountConnection]
    /// One of its connections is the default for new launches of its provider, signed in or not.
    let inUse: Bool
    var id: String { account.id }
}

struct MenuProviderList {
    /// Labelled accounts in badge order.
    let accounts: [MenuAccountGroup]
    /// Setup rows and connections without a labelled account. They stay below the accounts.
    let unassigned: [MenuAccountConnection]
    var isEmpty: Bool { accounts.isEmpty && unassigned.isEmpty }
}

/// Groups the menu rows by account. An account whose every row is hidden is left out.
func menuProviderList(_ connections: [MenuAccountConnection], hideSignedOut: Bool = false) -> MenuProviderList {
    var byAccount: [String: [MenuAccountConnection]] = [:]
    var unassigned: [MenuAccountConnection] = []
    for row in connections {
        if row.isSetup || row.account.badge.isEmpty {
            unassigned.append(row)
        } else {
            byAccount[row.account.id, default: []].append(row)
        }
    }
    let groups = byAccount.values.compactMap { all -> MenuAccountGroup? in
        let rows = menuRowsAvailableFirst(all, hideSignedOut: hideSignedOut)
        guard let account = rows.first?.account else { return nil }
        return MenuAccountGroup(account: account, rows: rows, inUse: all.contains { $0.isCurrentCLI == true })
    }
    return MenuProviderList(
        accounts: groups.sorted { ($0.account.badgeIndex, $0.id) < ($1.account.badgeIndex, $1.id) },
        unassigned: menuRowsAvailableFirst(unassigned, hideSignedOut: hideSignedOut))
}

/// What a folded account still says about one of its providers.
struct MenuAccountSummaryItem: Equatable, Identifiable {
    enum Tone { case current, spare, low, critical, unavailable }

    let id: String
    /// The same mark the provider's own row leads with.
    let mark: String
    let name: String
    let tone: Tone
}

func menuAccountSummary(_ rows: [MenuAccountConnection], lowestID: String?) -> [MenuAccountSummaryItem] {
    rows.map { row in
        let tone: MenuAccountSummaryItem.Tone
        if !MenuConnectionState(status: row.status).available {
            tone = .unavailable
        } else {
            switch QuotaLevel(remainingPercent: row.status.remainingPercent ?? 100) {
            case .critical: tone = .critical
            case .low: tone = .low
            case .normal: tone = row.isCurrentAccount ? .current : .spare
            }
        }
        return MenuAccountSummaryItem(id: row.id, mark: menuConnectionMark(row, lowestID: lowestID),
                                      name: row.status.name, tone: tone)
    }
}

extension MenuAccountSummaryItem {
    /// The mark never parts from its name.
    var label: String { mark.isEmpty ? name : mark + "\u{00A0}" + name }
}

/// One way to write a folded account's summary on a single line.
struct MenuFoldedSummary: Equatable {
    static let separator = "   "

    /// In the order of the unfolded account.
    let shown: [MenuAccountSummaryItem]
    let hidden: [MenuAccountSummaryItem]

    /// The line says how many providers it leaves out; unfolding shows them all.
    var more: String { hidden.isEmpty ? "" : shown.isEmpty ? "\(hidden.count) providers" : "+\(hidden.count)" }

    /// A quota warning that found no room still colours the count.
    var moreTone: MenuAccountSummaryItem.Tone {
        hidden.contains { $0.tone == .critical } ? .critical : hidden.contains { $0.tone == .low } ? .low : .spare
    }

    /// The pieces of the line, in order; `separator` goes between them.
    var labels: [String] { shown.map(\.label) + (more.isEmpty ? [] : [more]) }
}

/// Every way to write a folded account's summary on one line, from all providers down to their
/// count alone; the row takes the first that fits. A line keeps whole names only. Room goes first
/// to the providers in use, then to quota warnings (critical before low), then to the rest in
/// their order; a name too long for the room left is counted, and a shorter one after it may stay.
func menuFoldedSummaries(_ items: [MenuAccountSummaryItem], measure: (String) -> CGFloat) -> [MenuFoldedSummary] {
    func rank(_ item: MenuAccountSummaryItem) -> Int {
        if item.mark == "→" || item.mark == "↓" { return 0 }
        switch item.tone {
        case .critical: return 1
        case .low: return 2
        case .current, .spare, .unavailable: return 3
        }
    }
    func line(_ kept: Set<String>) -> MenuFoldedSummary {
        MenuFoldedSummary(shown: items.filter { kept.contains($0.id) }, hidden: items.filter { !kept.contains($0.id) })
    }
    func width(_ line: MenuFoldedSummary) -> CGFloat {
        line.labels.map(measure).reduce(0, +) + CGFloat(max(0, line.labels.count - 1)) * measure(MenuFoldedSummary.separator)
    }
    let byPriority = items.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    var lines = [line(Set(items.map(\.id)))]
    while let last = lines.last, !last.shown.isEmpty {
        // The fullest line that is narrower than the one before.
        let room = width(last) - 0.5
        var kept: Set<String> = []
        for item in byPriority where width(line(kept.union([item.id]))) <= room { kept.insert(item.id) }
        lines.append(line(kept))
    }
    return lines
}

/// Which accounts are unfolded in the Providers tab. One instance lives for one menu opening.
final class AccountFoldState: ObservableObject {
    static let key = "menu.accountFolds"

    private let defaults: UserDefaults
    /// Choices made by hand, by account ID. Only these are saved, and they always win.
    @Published private(set) var chosen: [String: Bool]
    /// Untouched accounts seen in use during this opening. They stay open, so a Switch never folds one in an open menu.
    private var opened: Set<String> = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        chosen = (defaults.dictionary(forKey: Self.key) ?? [:]).compactMapValues { $0 as? Bool }
    }

    /// An account without a saved choice is open while it is in use, also when limits arrive after the menu opened.
    func isOpen(_ accountID: String, inUse: Bool) -> Bool {
        if let choice = chosen[accountID] { return choice }
        if inUse { opened.insert(accountID) }
        return opened.contains(accountID)
    }

    func toggle(_ accountID: String, inUse: Bool) {
        chosen[accountID] = !isOpen(accountID, inUse: inUse)
        defaults.set(chosen, forKey: Self.key)
    }

    /// Opens or folds all these accounts at once. It is a choice made by hand for each of them.
    func setAll(_ accountIDs: [String], open: Bool) {
        for accountID in accountIDs { chosen[accountID] = open }
        defaults.set(chosen, forKey: Self.key)
    }

    /// Drops the choices of removed accounts. A hidden provider does not remove its account.
    func forget<IDs: Sequence>(except accountIDs: IDs) where IDs.Element == String {
        let existing = Set(accountIDs)
        let kept = chosen.filter { existing.contains($0.key) }
        guard kept.count != chosen.count else { return }
        chosen = kept
        defaults.set(kept, forKey: Self.key)
    }
}
