import SwiftUI
import Observation

enum Level: Int, Comparable {
    case good, warn, critical
    static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }

    func color(accent: Color) -> Color {
        switch self {
        case .good: accent
        case .warn: Fog.warn
        case .critical: Fog.critical
        }
    }
}

struct Sample: Identifiable {
    let date: Date
    let value: Double
    var id: Date { date }
}

/// Polls the system every couple of seconds and publishes readings to SwiftUI.
@MainActor @Observable
final class SystemMonitor {
    // Free space at which the panel turns orange, then red, and low-space notifications are sent.
    static let diskWarnGB = 15.0
    static let diskCriticalGB = 8.0
    /// Below this the panel points out what could be cleared. Not a warning: no colour, no notification.
    static let diskSuggestGB = 50.0
    static let historyWindow: TimeInterval = 120

    var cpu = 0.0
    var cpuHistory: [Sample] = []
    var load = 0.0
    var memUsed: UInt64 = 0
    var memTotal: UInt64 = 1
    var pressure: Int32 = 1
    var swapUsed: UInt64 = 0
    var diskFree: UInt64 = 0
    var diskTotal: UInt64 = 1
    var battery: Probes.Battery?
    var netDown = 0.0
    var netUp = 0.0
    var thermal: ProcessInfo.ThermalState = .nominal
    var now = Date()
    var topByCPU: [ProcessUsage] = []
    var topByMemory: [ProcessUsage] = []

    var chip = Probes.chipName()
    var bootTime = Probes.bootTime()

    @ObservationIgnored var onUpdate: (() -> Void)?
    @ObservationIgnored private let processes = ProcessSampler()
    @ObservationIgnored private var lastTicks: Probes.CPUTicks?
    @ObservationIgnored private var lastNet: (rx: UInt64, tx: UInt64, at: Date)?
    @ObservationIgnored private var timer: Timer?

    /// True while the panel is open: sample every 2 s and include the per-process scan.
    /// While closed, only the menu bar needs updating, so sample every 5 s and skip processes.
    @ObservationIgnored private(set) var detailed = false

    init() {
        sample()
        schedule()
    }

    func setDetailed(_ on: Bool) {
        guard on != detailed else { return }
        detailed = on
        if on {
            // Take a baseline now and a second reading shortly after, so per-app CPU shows up fast.
            _ = processes.sample()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self, self.detailed else { return }
                self.sample()
                self.schedule()
            }
        } else {
            schedule()
        }
    }

    private func schedule() {
        timer?.invalidate()
        let interval: TimeInterval = detailed ? 2 : 5
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        timer.tolerance = interval * 0.15
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func sample() {
        now = Date()

        if let ticks = Probes.cpuTicks() {
            if let last = lastTicks {
                let busy = Double((ticks.user &- last.user) &+ (ticks.system &- last.system) &+ (ticks.nice &- last.nice))
                let idle = Double(ticks.idle &- last.idle)
                if busy + idle > 0 { cpu = busy / (busy + idle) }
                cpuHistory.append(Sample(date: now, value: cpu))
                cpuHistory.removeAll { now.timeIntervalSince($0.date) > Self.historyWindow }
            }
            lastTicks = ticks
        }
        load = Probes.loadAverage()

        if let memory = Probes.memory() {
            memUsed = memory.used
            memTotal = max(memory.total, 1)
        }
        pressure = Probes.memoryPressure()
        swapUsed = Probes.swapUsed()

        if let disk = Probes.disk() {
            diskFree = disk.free
            diskTotal = max(disk.total, 1)
        }

        let net = Probes.networkBytes()
        if let last = lastNet {
            let dt = now.timeIntervalSince(last.at)
            if dt > 0 {
                netDown = net.rx >= last.rx ? Double(net.rx - last.rx) / dt : 0
                netUp = net.tx >= last.tx ? Double(net.tx - last.tx) / dt : 0
            }
        }
        lastNet = (net.rx, net.tx, now)

        battery = Probes.battery()
        thermal = ProcessInfo.processInfo.thermalState

        if detailed {
            let top = processes.sample()
            if top.byCPU != topByCPU { topByCPU = top.byCPU }
            if top.byMemory != topByMemory { topByMemory = top.byMemory }
        }
        onUpdate?()
    }

    /// Sample readings for screenshots, so they show nothing about the Mac that made them.
    func loadDemo() {
        timer?.invalidate()
        func gb(_ value: Double) -> UInt64 { UInt64(value * 1_073_741_824) }
        chip = "Apple M3 Pro"
        bootTime = now.addingTimeInterval(-3 * 86_400 - 4 * 3600)
        cpu = 0.28; load = 2.9
        memTotal = gb(36); memUsed = gb(21.4); pressure = 1; swapUsed = gb(0.8)
        diskTotal = gb(460); diskFree = gb(128)
        battery = Probes.Battery(percent: 84, charging: false, onPower: false, minutesRemaining: 372, cycles: 112, health: 0.96, temperature: 30)
        netDown = 2_450_000; netUp = 184_000
        thermal = .nominal
        func app(_ name: String, _ path: String, _ cpu: Double, _ memory: Double, _ count: Int) -> ProcessUsage {
            ProcessUsage(id: name, name: name, cpu: cpu, memory: gb(memory), processCount: count, iconPath: path)
        }
        topByMemory = [
            app("Safari", "/Applications/Safari.app", 14, 4.2, 18), app("Xcode", "/Applications/Xcode.app", 46, 3.6, 6),
            app("Music", "/System/Applications/Music.app", 2.4, 1.1, 2), app("Messages", "/System/Applications/Messages.app", 1.2, 0.9, 1),
            app("Notes", "/System/Applications/Notes.app", 0.4, 0.6, 1)]
        topByCPU = topByMemory.sorted { $0.cpu > $1.cpu }
    }

    // MARK: Derived values

    var memFraction: Double { Double(memUsed) / Double(memTotal) }
    var diskUsedFraction: Double { 1 - Double(diskFree) / Double(diskTotal) }
    var diskFreeGB: Double { Double(diskFree) / 1_073_741_824 }

    /// CPU only counts as a problem if it stays pegged, not for a momentary spike.
    var cpuLevel: Level {
        let recent = cpuHistory.suffix(15)
        guard recent.count >= 10 else { return .good }
        let average = recent.reduce(0) { $0 + $1.value } / Double(recent.count)
        return average > 0.9 ? .warn : .good
    }

    var memLevel: Level { pressure >= 4 ? .critical : pressure >= 2 ? .warn : .good }

    var diskLevel: Level {
        diskFreeGB < Self.diskCriticalGB ? .critical : diskFreeGB < Self.diskWarnGB ? .warn : .good
    }

    var thermalLevel: Level {
        switch thermal {
        case .critical: .critical
        case .serious: .warn
        default: .good
        }
    }

    var chargeLevel: Level {
        guard let b = battery, !b.onPower else { return .good }
        return b.percent <= 10 ? .critical : b.percent <= 20 ? .warn : .good
    }

    var diskNeedsSuggestions: Bool { diskFreeGB < Self.diskSuggestGB }

    var overall: Level { [cpuLevel, memLevel, diskLevel, thermalLevel, chargeLevel].max() ?? .good }

    var statusText: String {
        let checks: [(Level, String)] = [
            (diskLevel, "Disk space low"), (memLevel, "Memory pressure"),
            (thermalLevel, "Running hot"), (chargeLevel, "Battery low"), (cpuLevel, "CPU busy"),
        ]
        if let worst = checks.filter({ $0.0 == overall && overall != .good }).first { return worst.1 }
        return "All good"
    }

    var uptimeText: String {
        guard let bootTime else { return "" }
        let minutes = Int(now.timeIntervalSince(bootTime) / 60)
        let days = minutes / 1440, hours = (minutes % 1440) / 60, mins = minutes % 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(mins)m" }
        return "\(mins)m"
    }
}

// MARK: Formatting

enum Format {
    static func gb(_ bytes: UInt64) -> String {
        let value = Double(bytes) / 1_073_741_824
        return value >= 100 ? String(format: "%.0f GB", value) : String(format: "%.1f GB", value)
    }

    /// Like `gb`, but in MB below half a gigabyte.
    static func size(_ bytes: UInt64) -> String {
        bytes >= 536_870_912 ? gb(bytes) : "\(bytes / 1_048_576) MB"
    }

    static func percent(_ fraction: Double) -> String { "\(Int((fraction * 100).rounded()))%" }

    static func rate(_ bytesPerSecond: Double) -> String {
        switch bytesPerSecond {
        case ..<1_024: return "\(Int(bytesPerSecond)) B/s"
        case ..<1_048_576: return String(format: "%.0f KB/s", bytesPerSecond / 1_024)
        default: return String(format: "%.1f MB/s", bytesPerSecond / 1_048_576)
        }
    }

    static func duration(minutes: Int) -> String { "\(minutes / 60):" + String(format: "%02d", minutes % 60) }
}
