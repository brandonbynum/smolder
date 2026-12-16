import SwiftUI
import AppKit
import ServiceManagement

@main
struct SmolderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    var body: some Scene { Settings { EmptyView() } }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var monitor: SystemMonitor?
    private var controller: StatusController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let monitor = SystemMonitor()
        let storage = StorageModel(monitor: monitor)
        self.monitor = monitor

        // Debug aid: `Smolder --render out.png [--page storage|growth|cleanup|confirm|result]` writes an image and quits.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--render"), i + 1 < args.count {
            monitor.setDetailed(true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                Snapshot.render(monitor: monitor, storage: storage, to: args[i + 1], dark: args.contains("--dark"))
                NSApp.terminate(nil)
            }
            return
        }

        // Debug aid: `Smolder --scan` measures everything, prints it and quits. Saves and clears nothing.
        if args.contains("--scan") {
            Task { await Snapshot.printScan(); NSApp.terminate(nil) }
            return
        }

        // A debug run from the build folder must not become the copy that opens at login.
        if !args.contains(where: { $0.hasPrefix("--debug") }) { LoginItem.setUpOnFirstLaunch() }
        controller = StatusController(monitor: monitor, storage: storage)
        storage.startDailyScans()
        LowSpaceNotifier.shared.start(monitor: monitor) { [weak self] in self?.controller?.showCleanup() }
        UpdateChecker.shared.start()
        if args.contains("--debug-cycle") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.controller?.debugCycle(40) }
        }
        if args.contains("--debug-pages") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.controller?.debugPages() }
        }
        if args.contains("--debug-show") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.controller?.debugShow() }
        }
    }

    /// Opening the app again shows the panel. macOS hides menu bar items that don't fit, so this may be the only way in.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        controller?.open()
        return false
    }
}

enum LabelMode: String, CaseIterable, Identifiable {
    case disk, cpu, memory, iconOnly
    var id: String { rawValue }
    var title: String {
        switch self {
        case .disk: "Free disk space"
        case .cpu: "CPU usage"
        case .memory: "Memory usage"
        case .iconOnly: "Icon only"
        }
    }
    static var current: LabelMode {
        LabelMode(rawValue: UserDefaults.standard.string(forKey: "labelMode") ?? "") ?? .disk
    }
}

// MARK: Status item + hover panel

/// Owns the menu bar item and shows the glass panel while the pointer hovers over it.
/// Clicking the item (or anything in the panel) pins the panel open until you click elsewhere.
@MainActor
final class StatusController: NSObject {
    private let monitor: SystemMonitor
    private let storage: StorageModel
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let panel: HoverPanel
    private var showWork: DispatchWorkItem?
    private var hoverTimer: Timer?
    private var pointerLeftAt: Date?
    private var pinned = false
    private var outsideClickMonitor: Any?
    private var escapeMonitor: Any?

    private static let showDelay = 0.12
    private static let hideDelay = 0.3

    init(monitor: SystemMonitor, storage: StorageModel) {
        self.monitor = monitor
        self.storage = storage
        let resize = ResizeRelay()
        self.panel = HoverPanel(rootView: PanelView(monitor: monitor, storage: storage, onResize: { resize.action?() }))
        super.init()
        // Wait for the layout pass to finish before moving the window.
        resize.action = { [weak self] in
            DispatchQueue.main.async { if let self, self.panel.isVisible { self.position(animated: false) } }
        }

        // Lets macOS remember where you drag the item.
        item.autosaveName = "Smolder"
        if let button = item.button {
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(statusItemClicked)
            button.addTrackingArea(NSTrackingArea(rect: .zero,
                                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                                  owner: self, userInfo: nil))
        }
        panel.onClickInside = { [weak self] in self?.pin() }
        monitor.onUpdate = { [weak self] in self?.refresh() }
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    // MARK: Menu bar label

    private func refresh() {
        guard let button = item.button else { return }
        let warning = monitor.overall != .good
        var config = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        if warning {
            config = config.applying(.init(paletteColors: [monitor.overall == .critical ? .systemRed : .systemOrange]))
        }
        let image = NSImage(systemSymbolName: Self.icon(for: monitor), accessibilityDescription: "System health")?
            .withSymbolConfiguration(config)
        image?.isTemplate = !warning
        button.image = image

        let text: String
        switch LabelMode.current {
        case .disk: text = String(format: "%.0f GB", monitor.diskFreeGB)
        case .cpu: text = Format.percent(monitor.cpu)
        case .memory: text = Format.percent(monitor.memFraction)
        case .iconOnly: text = ""
        }
        // Plain title so the menu bar applies its own (light/dark aware) text color.
        button.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        button.title = text.isEmpty ? "" : " \(text)"
        button.toolTip = panel.isVisible ? nil : "\(monitor.statusText) · \(Format.gb(monitor.diskFree)) free"

        if panel.isVisible { position(animated: false) }
    }

    /// A gauge whose needle follows CPU load, or a warning sign when something needs attention.
    static func icon(for monitor: SystemMonitor) -> String {
        if monitor.overall != .good { return "exclamationmark.triangle.fill" }
        switch monitor.cpu {
        case ..<0.15: return "gauge.with.dots.needle.0percent"
        case ..<0.4: return "gauge.with.dots.needle.33percent"
        case ..<0.6: return "gauge.with.dots.needle.50percent"
        case ..<0.85: return "gauge.with.dots.needle.67percent"
        default: return "gauge.with.dots.needle.100percent"
        }
    }

    // MARK: Hover

    @objc func mouseEntered(with event: NSEvent) {
        pointerLeftAt = nil
        guard !panel.isVisible else { return }
        let work = DispatchWorkItem { [weak self] in self?.showPanel() }
        showWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.showDelay, execute: work)
    }

    @objc func mouseExited(with event: NSEvent) {
        showWork?.cancel()
    }

    private func pointerIsInside() -> Bool {
        let point = NSEvent.mouseLocation
        if let window = item.button?.window, window.frame.contains(point) { return true }
        // Include the gap between the menu bar and the panel so moving down doesn't close it.
        var zone = panel.frame
        if let window = item.button?.window { zone = zone.union(NSRect(x: zone.minX, y: zone.maxY, width: zone.width, height: window.frame.minY - zone.maxY + 1)) }
        return panel.isVisible && zone.insetBy(dx: -6, dy: -6).contains(point)
    }

    private func startHoverTracking() {
        hoverTimer?.invalidate()
        let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkPointer() }
        }
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer
    }

    private func checkPointer() {
        guard !pinned else { pointerLeftAt = nil; return }
        if pointerIsInside() {
            pointerLeftAt = nil
        } else if let left = pointerLeftAt {
            if Date().timeIntervalSince(left) > Self.hideDelay { hidePanel() }
        } else {
            pointerLeftAt = Date()
        }
    }

    // MARK: Pinning

    @objc private func statusItemClicked() {
        if pinned { hidePanel() } else { open() }
    }

    /// Shows the panel and keeps it open until you click elsewhere.
    func open() {
        showWork?.cancel()
        showPanel()
        pin()
    }

    private func pin() {
        guard !pinned else { return }
        pinned = true
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.hidePanel() }
        }
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { MainActor.assumeIsolated { self?.hidePanel() }; return nil }
            return event
        }
    }

    private func unpin() {
        pinned = false
        if let m = outsideClickMonitor { NSEvent.removeMonitor(m) }
        if let m = escapeMonitor { NSEvent.removeMonitor(m) }
        outsideClickMonitor = nil
        escapeMonitor = nil
    }

    // MARK: Showing and hiding

    /// Opens the panel on the Clean up page, for a clicked notification.
    func showCleanup() {
        open()
        storage.show(.cleanup)
    }

    func debugCycle(_ remaining: Int) {
        guard remaining > 0 else { print("CYCLE done"); fflush(stdout); return }
        showPanel()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.hidePanel()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self?.debugCycle(remaining - 1) }
        }
    }

    /// Steps through the pages with real data, printing the window frame and the longest main-thread stall.
    func debugPages() {
        showPanel()
        pin()
        if let m = outsideClickMonitor { NSEvent.removeMonitor(m); outsideClickMonitor = nil }
        Task {
            var last = Date(), stall = 0.0
            let timer = Timer(timeInterval: 0.02, repeats: true) { _ in
                MainActor.assumeIsolated { stall = max(stall, Date().timeIntervalSince(last)); last = Date() }
            }
            RunLoop.main.add(timer, forMode: .common)
            @MainActor func report(_ name: String) async {
                stall = 0; last = Date()
                try? await Task.sleep(for: .seconds(3))
                print("PAGE \(name) window=\(self.panel.windowNumber) visible=\(self.panel.isVisible) alpha=\(self.panel.alphaValue) frame=\(self.panel.frame) content=\(self.panel.rawFittingSize) stall=\(Int(stall * 1000))ms")
                fflush(stdout)
                try? await Task.sleep(for: .seconds(2))
            }
            await report("main")
            storage.show(.storage)
            if !CommandLine.arguments.contains("--no-scan") { storage.scanNow() }
            await report("storage, scanning")
            while storage.scanning { try? await Task.sleep(for: .seconds(1)) }
            await report("storage")
            storage.show(.cleanup)
            while storage.measuring { try? await Task.sleep(for: .seconds(1)) }
            await report("cleanup")
            storage.askToClear()
            await report("confirm")
            storage.backToChoosing()
            hidePanel()
            try? await Task.sleep(for: .seconds(1))
            print("CLOSED page=\(storage.page) step=\(storage.step)")
            showPanel()
            pin()
            await report("main again")
            hidePanel()
            fflush(stdout)
            NSApp.terminate(nil)
        }
    }

    func debugShow() {
        showPanel()
        pin()
        // Profiling: stay open even when the user clicks elsewhere.
        if let m = outsideClickMonitor { NSEvent.removeMonitor(m); outsideClickMonitor = nil }
        let button = item.button?.window?.frame ?? .zero
        print("DEBUG button=\(button) panel=\(panel.frame) raw=\(panel.rawFittingSize)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            print("DEBUG after 1s panel=\(self.panel.frame) visible=\(self.panel.isVisible) alpha=\(self.panel.alphaValue) raw=\(self.panel.rawFittingSize)")
            fflush(stdout)
        }
        fflush(stdout)
    }

    private func showPanel() {
        monitor.setDetailed(true)
        panel.setLive(true)
        position(animated: false)
        pointerLeftAt = nil
        startHoverTracking()
        guard !panel.isVisible || panel.alphaValue < 1 else { return }
        if !panel.isVisible { panel.alphaValue = 0 }
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            panel.animator().alphaValue = 1
        }
        item.button?.toolTip = nil
        item.button?.highlight(true)
    }

    private func hidePanel() {
        unpin()
        hoverTimer?.invalidate()
        hoverTimer = nil
        item.button?.highlight(false)
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.14
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.panel.alphaValue == 0 else { return }
                self.panel.orderOut(nil)
                self.panel.setLive(false)
                self.monitor.setDetailed(false)
                self.storage.panelClosed()
                self.refresh()
            }
        })
    }

    /// Places the panel just under the menu bar item, kept on screen.
    private func position(animated: Bool) {
        guard let button = item.button, let window = button.window else { return }
        let size = panel.contentFittingSize
        let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        let x = min(max(anchor.midX - size.width / 2, screen.minX + 8), screen.maxX - size.width - 8)
        let frame = NSRect(x: x.rounded(), y: (anchor.minY - 8 - size.height).rounded(), width: size.width, height: size.height)
        if frame != panel.frame { panel.setFrame(frame, display: true, animate: animated) }
    }
}

/// Lets the panel's content call back to the controller that is created after it.
@MainActor
private final class ResizeRelay { var action: (() -> Void)? }

/// Borderless floating panel with a Liquid Glass background.
final class HoverPanel: NSPanel {
    var onClickInside: (() -> Void)?
    private let hosting: NSHostingView<AnyView>
    private let content: AnyView

    init<Content: View>(rootView: Content) {
        content = AnyView(rootView)
        hosting = NSHostingView(rootView: AnyView(EmptyView()))
        super.init(contentRect: NSRect(x: 0, y: 0, width: 360, height: 600),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false

        // The reference is a dark, fogged room: the panel is always dark, with a smoky warm tint.
        appearance = NSAppearance(named: .darkAqua)
        hosting.sizingOptions = [.intrinsicContentSize]
        hosting.autoresizingMask = [.width, .height]
        // `--no-glass` shows the older look on a newer Mac, for testing.
        if #available(macOS 26, *), !CommandLine.arguments.contains("--no-glass") {
            let glass = NSGlassEffectView()
            glass.cornerRadius = Self.cornerRadius
            glass.tintColor = NSColor(srgbRed: 0.105, green: 0.100, blue: 0.094, alpha: 0.6)
            glass.contentView = hosting
            contentView = Self.clipped(glass)
        } else {
            contentView = Self.frosted(hosting)
        }
    }

    private static let cornerRadius: CGFloat = 28

    /// While the panel is the active window, the glass draws its own shadow into the window's corners.
    /// macOS then outlines the whole rectangle, so keep the glass inside its rounded shape.
    private static func clipped(_ glass: NSView) -> NSView {
        let clip = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 600))
        clip.wantsLayer = true
        clip.layer?.cornerRadius = cornerRadius
        clip.layer?.cornerCurve = .continuous
        clip.layer?.masksToBounds = true
        glass.frame = clip.bounds
        glass.autoresizingMask = [.width, .height]
        clip.addSubview(glass)
        return clip
    }

    /// The look before macOS 26: a blurred window behind the same smoky tint.
    private static func frosted(_ content: NSView) -> NSView {
        let blur = NSVisualEffectView()
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        let size = cornerRadius * 2 + 1
        let mask = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
            return true
        }
        mask.capInsets = NSEdgeInsets(top: cornerRadius, left: cornerRadius, bottom: cornerRadius, right: cornerRadius)
        mask.resizingMode = .stretch
        blur.maskImage = mask

        let tint = NSView()
        tint.wantsLayer = true
        tint.layer?.backgroundColor = NSColor(srgbRed: 0.105, green: 0.100, blue: 0.094, alpha: 0.55).cgColor
        tint.layer?.cornerRadius = cornerRadius
        tint.layer?.cornerCurve = .continuous
        for view in [tint, content] {
            view.frame = blur.bounds
            view.autoresizingMask = [.width, .height]
            blur.addSubview(view)
        }
        return blur
    }

    override var canBecomeKey: Bool { true }

    private var lastGoodSize = NSSize(width: 360, height: 560)

    /// Size of the live content; falls back to the last good size if SwiftUI hasn't laid out yet.
    var rawFittingSize: NSSize { hosting.intrinsicContentSize }

    var contentFittingSize: NSSize {
        let size = hosting.intrinsicContentSize
        if size.width > 100, size.height > 100 { lastGoodSize = size }
        return lastGoodSize
    }

    /// Detach the SwiftUI content while hidden so live data doesn't keep redrawing
    /// the blurs and glows nobody can see.
    func setLive(_ live: Bool) {
        hosting.rootView = live ? content : AnyView(EmptyView())
        if live { hosting.layoutSubtreeIfNeeded() }
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown || event.type == .rightMouseDown { onClickInside?() }
        super.sendEvent(event)
    }
}

// MARK: Login item

enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("Smolder: could not change login item: \(error)")
        }
    }

    /// Turn on "open at login" the first time the app runs from its bundle.
    static func setUpOnFirstLaunch() {
        let key = "didSetUpLoginItem"
        guard Bundle.main.bundleIdentifier != nil, !UserDefaults.standard.bool(forKey: key) else { return }
        // Not from Downloads or the disk image: that copy won't be there next time.
        let folder = Bundle.main.bundleURL.deletingLastPathComponent().path
        guard ["/Applications", NSHomeDirectory() + "/Applications"].contains(folder) else { return }
        UserDefaults.standard.set(true, forKey: key)
        set(true)
    }
}

// MARK: Snapshot

@MainActor
enum Snapshot {
    static func printScan() async {
        let start = Date()
        let scan = await DiskScanner.inBackground { DiskScanner.scan() }
        print(String(format: "Full scan: %.0f s", Date().timeIntervalSince(start)))
        for folder in scan.folders.prefix(25) { print("\(folder.bytes / 1_048_576) MB\t\(folder.path)") }
        print("Skipped without Full Disk Access: \(scan.skipped)")
        let listStart = Date()
        let items = await DiskScanner.inBackground { CleanupCatalog.standard.measuredItems() }
        let running = RunningState(appIDs: Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)),
                                   commands: RunningState.currentCommands() ?? [])
        print(String(format: "\nCleanup list: %.0f s", Date().timeIntervalSince(listStart)))
        for item in items {
            print("\(item.isSafe ? "safe " : "check") \(item.title)")
            for target in item.targets {
                print("      \(target.bytes / 1_048_576) MB\t\(target.label)\(running.isUsing(target) ? " (in use)" : "")\t\(target.path)")
            }
        }
        fflush(stdout)
    }

    static func render(monitor: SystemMonitor, storage: StorageModel, to path: String, dark: Bool) {
        if CommandLine.arguments.contains("--demo") { monitor.loadDemo(); storage.loadDemo() }
        // The panel is always dark. `--simulate warn|critical` fakes trouble to check those states.
        if let i = CommandLine.arguments.firstIndex(of: "--simulate"), i + 1 < CommandLine.arguments.count {
            // `low` is under 50 GB: suggestions show, but nothing is wrong yet.
            let low = CommandLine.arguments[i + 1] == "low"
            let critical = CommandLine.arguments[i + 1] == "critical"
            if !low {
                monitor.pressure = critical ? 4 : 2
                monitor.thermal = critical ? .critical : .serious
            }
            monitor.diskFree = UInt64((low ? 42 : critical ? 5 : 12) * 1_073_741_824)
        }
        if let i = CommandLine.arguments.firstIndex(of: "--page"), i + 1 < CommandLine.arguments.count {
            storage.showForRender(CommandLine.arguments[i + 1])
        }
        if let i = CommandLine.arguments.firstIndex(of: "--update"), i + 1 < CommandLine.arguments.count {
            UpdateChecker.shared.show(CommandLine.arguments[i + 1])
        }
        // `--demo-history` fills the chart, which otherwise only has ~5 s of samples in a render.
        if CommandLine.arguments.contains("--demo-history") {
            let now = monitor.now
            monitor.cpuHistory = (0..<60).map { i in
                let t = Double(i)
                let v = 0.32 + 0.16 * sin(t / 5.5) + 0.10 * sin(t / 1.9) + (i > 38 && i < 47 ? 0.3 : 0)
                return Sample(date: now.addingTimeInterval(Double(i - 59) * 2), value: min(max(v, 0.02), 1))
            }
        }
        // ImageRenderer can't draw glass, so stand in for the smoke-tinted glass over a mid-tone desktop.
        // `--bare` leaves the desktop out, for the README.
        let bare = CommandLine.arguments.contains("--bare")
        let view = PanelView(monitor: monitor, storage: storage)
            .background(Color(red: 0.150, green: 0.143, blue: 0.135), in: .rect(cornerRadius: 28, style: .continuous))
            .padding(bare ? 0 : 16)
            .background(bare ? .clear : Color(red: 0.30, green: 0.31, blue: 0.33))
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.cgImage else { return }
        let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        try? png?.write(to: URL(fileURLWithPath: path))
    }
}
