import SwiftUI
import AppKit
import Observation

/// State behind the Storage and Clean up pages. All slow work happens on background threads.
@MainActor @Observable
final class StorageModel {
    enum Page { case main, storage, cleanup }

    enum CleanupStep: Equatable {
        case choosing, confirming, clearing
        case done(ClearResult)
    }

    struct ClearResult: Equatable {
        var freed: UInt64
        var expected: UInt64
        /// Things left alone because an app was using them.
        var inUse: [String] = []
        var failed: [String] = []
    }

    static let scanEvery: TimeInterval = 86_400
    /// Rows that would give back less than this aren't worth showing.
    static let worthShowing: UInt64 = 50 * 1_048_576

    private(set) var page: Page = .main
    private(set) var scan: ScanResult?
    private(set) var history: [DayTotals] = []
    private(set) var scanning = false
    private(set) var items: [CleanupItem]?
    private(set) var measuring = false
    private(set) var step: CleanupStep = .choosing
    /// Paths that something is using, worked out once per measurement. Checking means searching every
    /// running command line, which is far too slow to do while drawing.
    private(set) var inUse: Set<String> = []
    /// Safe rows the user has unticked.
    private(set) var unticked: Set<CleanupItem.Kind> = []

    @ObservationIgnored private let monitor: SystemMonitor
    @ObservationIgnored private let store = ScanStore.standard
    @ObservationIgnored private let catalog = CleanupCatalog.standard
    @ObservationIgnored private var dailyTimer: Timer?
    @ObservationIgnored private var resultSeen = false
    @ObservationIgnored private var demo = false

    init(monitor: SystemMonitor) {
        self.monitor = monitor
        scan = store.loadScan()
        history = store.loadHistory()
    }

    // MARK: Pages

    func show(_ page: Page) {
        self.page = page
        switch page {
        case .main: break
        case .storage: scanIfOld()
        case .cleanup:
            if case .done = step { resultSeen = true } else if step != .clearing { step = .choosing }
            measure()
        }
    }

    /// The panel always opens on the main page, unless a clear is running or its result hasn't been seen.
    func panelClosed() {
        switch step {
        case .clearing: return
        case .done where !resultSeen: return
        default: break
        }
        step = .choosing
        page = .main
    }

    // MARK: Scanning

    /// Scans once a day, starting a minute after launch so it stays out of the way at login.
    func startDailyScans() {
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            self?.dailyCheck()
        }
        let timer = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.dailyCheck() }
        }
        timer.tolerance = 600
        RunLoop.main.add(timer, forMode: .common)
        dailyTimer = timer
    }

    private func dailyCheck() {
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        scanIfOld()
        if items == nil { measure() }
    }

    private func scanIfOld() {
        if let scan, Date().timeIntervalSince(scan.date) < Self.scanEvery { return }
        scanNow()
    }

    func scanNow() {
        guard !scanning, !demo else { return }
        scanning = true
        Task {
            let result = await DiskScanner.inBackground { DiskScanner.scan() }
            // An empty scan means something went wrong: keep the last good one.
            if !result.folders.isEmpty {
                history = store.save(result)
                scan = result
            }
            scanning = false
            measure()
        }
    }

    /// Sizes the cleanup list again and checks which apps are open.
    func measure() {
        guard !measuring, step != .clearing, !demo else { return }
        measuring = true
        Task {
            let catalog = catalog, apps = Self.openApps()
            let (measured, used) = await DiskScanner.inBackground { () -> ([CleanupItem], Set<String>) in
                let measured = catalog.measuredItems()
                let targets = measured.filter(\.isSafe).flatMap(\.targets)
                // If the running commands can't be read, treat everything as in use.
                guard let commands = RunningState.currentCommands() else { return (measured, Set(targets.map(\.path))) }
                let running = RunningState(appIDs: apps, commands: commands)
                return (measured, Set(targets.filter(running.isUsing).map(\.path)))
            }
            items = measured
            inUse = used
            measuring = false
        }
    }

    private static func openApps() -> Set<String> {
        Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    }

    // MARK: Breakdown

    struct Growth: Equatable { var since: Date; var bytes: [String: Int64] }

    /// What each folder gained since about a week ago, for folders measured both times.
    var growth: Growth? {
        guard let scan, let base = ScanStore.baseline(for: scan.date, in: history) else { return nil }
        var changes: [String: Int64] = [:]
        for folder in scan.folders {
            if let before = base.bytes[folder.path] { changes[folder.path] = Int64(folder.bytes) - Int64(before) }
        }
        return Growth(since: base.date, bytes: changes)
    }

    /// What the rows shown don't cover: smaller folders, macOS and anything Smolder can't read.
    func otherBytes(shown: [FolderSize]) -> UInt64 {
        let used = monitor.diskTotal - min(monitor.diskFree, monitor.diskTotal)
        let sum = shown.reduce(0) { $0 + $1.bytes }
        return used > sum ? used - sum : 0
    }

    // MARK: Clean up

    /// The part of an item that can be cleared right now.
    func available(_ item: CleanupItem) -> [CleanupTarget] { item.targets.filter { !inUse.contains($0.path) } }
    func availableBytes(_ item: CleanupItem) -> UInt64 { available(item).reduce(0) { $0 + $1.bytes } }

    /// Names of open apps that stop part of an item from being cleared, when it's enough to matter.
    func blockers(_ item: CleanupItem) -> [String] {
        let blocked = item.targets.filter { inUse.contains($0.path) && $0.bytes >= Self.worthShowing }
        return Array(Set(blocked.map(\.label))).sorted()
    }

    var safeItems: [CleanupItem] {
        (items ?? []).filter { $0.isSafe && (availableBytes($0) >= Self.worthShowing || !blockers($0).isEmpty) }
            .sorted { availableBytes($0) > availableBytes($1) }
    }
    var checkItems: [CleanupItem] {
        (items ?? []).filter { !$0.isSafe && $0.bytes >= Self.worthShowing }.sorted { $0.bytes > $1.bytes }
    }
    var selectedItems: [CleanupItem] {
        safeItems.filter { availableBytes($0) >= Self.worthShowing && !unticked.contains($0.kind) }
    }
    var selectedBytes: UInt64 { selectedItems.reduce(0) { $0 + availableBytes($1) } }
    var safeBytes: UInt64 { safeItems.reduce(0) { $0 + availableBytes($1) } }

    func toggle(_ item: CleanupItem) {
        if unticked.remove(item.kind) == nil { unticked.insert(item.kind) }
    }

    /// Every folder the Clear button would empty.
    var selectedTargets: [CleanupTarget] { selectedItems.flatMap(available).sorted { $0.bytes > $1.bytes } }

    func askToClear() { if selectedBytes > 0 { step = .confirming } }
    func backToChoosing() { step = .choosing; resultSeen = false; measure() }

    /// Runs only from the confirmation's button.
    func clearConfirmed() {
        guard step == .confirming, !demo else { return }
        let targets = selectedTargets
        let expected = targets.reduce(0) { $0 + $1.bytes }
        step = .clearing
        resultSeen = false
        Task {
            let before = Probes.disk()?.free ?? 0
            var result = ClearResult(freed: 0, expected: expected)
            for target in targets {
                // Check again for each one: an app may have opened since the list was drawn.
                let commands = await DiskScanner.inBackground { RunningState.currentCommands() }
                guard let commands else { result.failed.append(target.label); continue }
                let state = RunningState(appIDs: Self.openApps(), commands: commands), catalog = catalog
                switch await DiskScanner.inBackground({ catalog.empty(target, running: state) }) {
                case .cleared: break
                case .inUse: result.inUse.append(target.label)
                case .refused, .failed: result.failed.append(target.label)
                }
            }
            // APFS gives space back a moment after the files go.
            for _ in 0..<8 {
                let now = Probes.disk()?.free ?? 0
                result.freed = now > before ? now - before : 0
                if Double(result.freed) >= Double(expected) * 0.9 { break }
                try? await Task.sleep(for: .milliseconds(500))
            }
            monitor.sample()
            step = .done(result)
            if page == .cleanup, monitor.detailed { resultSeen = true }
            measure()
        }
    }

    /// "Check first" items are never cleared here: this opens the place where the user can decide.
    func open(_ item: CleanupItem) {
        func app(_ id: String) -> Bool {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return false }
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            return true
        }
        let files = item.targets.map { URL(fileURLWithPath: $0.path) }
        switch item.kind {
        case .messages:
            if let url = URL(string: "x-apple.systempreferences:com.apple.settings.Storage") { NSWorkspace.shared.open(url) }
        case .docker where app("com.docker.docker"): break
        case .podman where app("io.podmandesktop.PodmanDesktop"): break
        case .simulators where app("com.apple.dt.Xcode"): break
        default: NSWorkspace.shared.activateFileViewerSelecting(files)
        }
    }

    // MARK: Screenshots

    /// Fixed data for `--render --demo`. Never touches the disk.
    func loadDemo() {
        demo = true
        func gb(_ value: Double) -> UInt64 { UInt64(value * 1_073_741_824) }
        let sizes: [(String, Double, Double)] = [
            ("Applications", 52.4, 0.6), ("Pictures", 41.7, 1.9), ("App data", 36.2, 3.4), ("Messages", 28.9, 1.2), ("Xcode and simulators", 24.3, 6.8),
            ("Projects", 18.6, 0.8), ("Caches", 14.1, 4.7), ("Music", 11.5, 0), ("App containers", 9.8, 0.3)]
        let folders = sizes.map { FolderSize(name: $0.0, path: "/demo/" + $0.0, bytes: gb($0.1)) }.sorted { $0.bytes > $1.bytes }
        let noAccess = CommandLine.arguments.contains("--no-access")
        scan = ScanResult(date: Date().addingTimeInterval(-7200), folders: folders,
                          skipped: noAccess ? ["Desktop", "Documents", "Downloads", "Messages", "Pictures"] : [])
        history = CommandLine.arguments.contains("--no-history") ? [] : [
            DayTotals(date: Date().addingTimeInterval(-7 * 86_400),
                      bytes: Dictionary(uniqueKeysWithValues: sizes.map { ("/demo/" + $0.0, gb($0.1 - $0.2)) }))]
        func item(_ kind: CleanupItem.Kind, _ title: String, _ detail: String, _ safe: Bool, _ parts: [(String, String, Double)]) -> CleanupItem {
            CleanupItem(kind: kind, title: title, detail: detail, isSafe: safe, targets: parts.map {
                CleanupTarget(label: $0.0, path: "/Users/you/" + $0.1, bytes: gb($0.2))
            })
        }
        inUse = ["/Users/you/Library/Caches/com.microsoft.VSCode.ShipIt"]
        items = [
            item(.xcode, "Xcode build files", "Xcode rebuilds these", true, [("Xcode", "Library/Developer/Xcode/DerivedData", 8.2)]),
            item(.packages, "Package caches", "Downloaded again when needed", true, [
                ("Homebrew", "Library/Caches/Homebrew", 1.9), ("npm", ".npm/_cacache", 1.4), ("Cargo", ".cargo/registry", 0.8), ("pip", "Library/Caches/pip", 0.3)]),
            item(.updaters, "Updater leftovers", "Old app update downloads", true, [
                ("Visual Studio Code", "Library/Caches/com.microsoft.VSCode.ShipIt", 0.4), ("Notion", "Library/Caches/notion-updater", 0.7), ("Slack", "Library/Caches/com.tinyspeck.slackmacgap.ShipIt", 0.5)]),
            item(.testBrowsers, "Test browsers", "Puppeteer and Playwright install these again", true, [("Playwright", "Library/Caches/ms-playwright", 0.9)]),
            item(.messages, "Messages attachments", "Photos and videos from your chats", false, [("Messages", "m", 22.6)]),
            item(.docker, "Docker", "Images, containers and their data", false, [("Docker", "d", 14.8)]),
            item(.simulators, "iOS simulators", "Includes their apps and data", false, [("Simulators", "s", 9.4)]),
            item(.recordings, "Screen recordings", "On your Desktop and in Movies", false, [("Recordings", "r", 3.1)]),
        ]
        if CommandLine.arguments.contains("--empty") { items = [] }
        if CommandLine.arguments.contains("--first-scan") { scan = nil; history = []; items = nil; scanning = true; measuring = true }
    }

    func showForRender(_ name: String) {
        switch name {
        case "storage": page = .storage
        case "growth":
            page = .storage
            UserDefaults.standard.setVolatileDomain(["storageSort": "growth"], forName: UserDefaults.argumentDomain)
        case "cleanup": page = .cleanup
        case "confirm": page = .cleanup; step = .confirming
        case "clearing": page = .cleanup; step = .clearing
        case "result":
            page = .cleanup
            step = .done(ClearResult(freed: 15_354_560_000, expected: 15_783_000_000, inUse: ["Slack"]))
        default: break
        }
    }
}
