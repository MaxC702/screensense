import Foundation

/// Whether the user has ScreenSense Plus, for every process to read.
///
/// Only the app asks the App Store, and it leaves the answer here. The
/// extensions have to decide in an instant and cannot wait for that.
struct PlusAccess: Codable, Equatable {
    /// `nil` without Plus.
    var activeUntil: Date?

    /// A subscription that renews does so without the app being opened, so the
    /// extensions go on trusting it this long past the date last seen. Opening
    /// the app always replaces this with what the App Store says.
    static let renewalAllowance: TimeInterval = 30 * 24 * 60 * 60

    func isActive(now: Date = .now) -> Bool {
        guard let activeUntil else { return false }
        return activeUntil > now
    }

    static func isActive(now: Date = .now) -> Bool {
        BreakStore.loadPlus().isActive(now: now)
    }
}
