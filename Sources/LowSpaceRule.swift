import Foundation

/// When to send a low-space notification. Kept apart from the sending so it can be tested.
struct LowSpaceRule {
    enum Severity: Int { case low = 1, critical }

    /// Reminders while nothing changes: every 4 hours when low, every 30 minutes when critical.
    static func interval(_ severity: Severity) -> TimeInterval { severity == .critical ? 1800 : 14_400 }

    static func shouldNotify(_ severity: Severity, last: (severity: Severity, date: Date)?, now: Date) -> Bool {
        guard let last else { return true }
        if severity.rawValue > last.severity.rawValue { return true }
        return now.timeIntervalSince(last.date) >= interval(severity)
    }
}
