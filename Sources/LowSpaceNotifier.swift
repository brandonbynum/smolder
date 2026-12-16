import Foundation
import UserNotifications

/// Sends a notification when free space drops below the limits the panel uses.
@MainActor
final class LowSpaceNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = LowSpaceNotifier()
    nonisolated static let enabledKey = "notifyLowSpace"

    private var timer: Timer?
    private var onOpen: (() -> Void)?
    private var last: (severity: LowSpaceRule.Severity, date: Date)?

    private var enabled: Bool { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }

    func start(monitor: SystemMonitor, onOpen: @escaping () -> Void) {
        // Notifications need a real app bundle.
        guard Bundle.main.bundleIdentifier != nil else { return }
        self.onOpen = onOpen
        UNUserNotificationCenter.current().delegate = self
        if enabled { askPermission() }
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self, weak monitor] _ in
            MainActor.assumeIsolated { if let monitor { self?.check(monitor) } }
        }
        timer.tolerance = 15
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func askPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, error in
            if let error { NSLog("Smolder: notifications aren't available: \(error)") }
        }
    }

    private func check(_ monitor: SystemMonitor) {
        let severity: LowSpaceRule.Severity
        switch monitor.diskLevel {
        case .good: last = nil; return
        case .warn: severity = .low
        case .critical: severity = .critical
        }
        guard enabled, LowSpaceRule.shouldNotify(severity, last: last, now: Date()) else { return }
        last = (severity, Date())

        let content = UNMutableNotificationContent()
        content.title = severity == .critical ? "Your disk is almost full" : "Disk space is low"
        content.body = "\(Format.gb(monitor.diskFree)) free. Click to see what you can clear."
        content.sound = .default
        // One identifier, so a new notice replaces the old one.
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "low-space", content: content, trigger: nil))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        await MainActor.run { onOpen?() }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
