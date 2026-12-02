import Foundation

/// Shared quota window timing constants.
enum QuotaPace {
    static let daySeconds: TimeInterval = 24 * 60 * 60
    /// Provider windows whose reported duration is exactly one week.
    static let weekSeconds = 7 * daySeconds
    /// Reset timestamps may round against the observation clock by this much.
    static let clockTolerance: TimeInterval = 60
}
