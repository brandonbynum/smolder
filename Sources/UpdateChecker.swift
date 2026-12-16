import AppKit
import Observation

/// Asks GitHub once a day whether there's a newer release. It only tells you: it never downloads or installs anything.
@MainActor @Observable
final class UpdateChecker {
    static let shared = UpdateChecker()
    nonisolated static let enabledKey = "checkForUpdates"
    nonisolated static let repo = "brandonbynum/smolder"
    private static let lastCheckKey = "lastUpdateCheck", latestKey = "latestVersion"

    static let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"

    /// The newer version, if there is one.
    private(set) var available: String?
    @ObservationIgnored private var timer: Timer?

    private var enabled: Bool { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true }

    func start() {
        // Show what the last check found straight away, without asking again.
        if enabled { show(UserDefaults.standard.string(forKey: Self.latestKey)) }
        checkIfDue()
        let timer = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIfDue() }
        }
        timer.tolerance = 300
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func setEnabled(_ on: Bool) {
        if on { check() } else { available = nil }
    }

    func openReleasePage() {
        // Fixed here, so the answer from the network can't choose what opens.
        NSWorkspace.shared.open(URL(string: "https://github.com/\(Self.repo)/releases/latest")!)
    }

    /// For `--render --update 1.2.3`.
    func show(_ version: String?) {
        available = version.flatMap { UpdateRule.isNewer($0, than: Self.current) ? $0 : nil }
    }

    private func checkIfDue() {
        let last = UserDefaults.standard.object(forKey: Self.lastCheckKey) as? Date ?? .distantPast
        if enabled, abs(Date().timeIntervalSince(last)) > 24 * 3600 { check() }
    }

    private func check() {
        Task {
            // Offline or refused: leave the date alone, so the next hourly tick tries again.
            let version: String?
            switch await Self.fetch(repo: Self.repo) {
            case .failed: return
            case .noRelease: version = nil
            case .latest(let latest): version = latest
            }
            UserDefaults.standard.set(Date(), forKey: Self.lastCheckKey)
            UserDefaults.standard.set(version, forKey: Self.latestKey)
            // It may have been turned off while waiting.
            if enabled { show(version) }
        }
    }

    enum Answer: Equatable { case failed, noRelease, latest(String) }

    nonisolated static func fetch(repo: String) async -> Answer {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!, timeoutInterval: 20)
        request.setValue("Smolder", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(for: request) else { return .failed }
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return UpdateRule.version(fromRelease: data).map { .latest($0) } ?? .noRelease
        case 404: return .noRelease
        default: return .failed
        }
    }
}
