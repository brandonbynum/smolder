import SwiftUI
import Charts
import AppKit

// MARK: Palette

/// "Lamps in fog": smoky warm greys, pale sodium light for healthy readings,
/// hot orange / red only when something needs attention.
enum Fog {
    static let smoke = Color(red: 0.105, green: 0.100, blue: 0.094)
    static let text = Color(red: 0.95, green: 0.93, blue: 0.89)
    static let dim = Color(red: 0.71, green: 0.68, blue: 0.63)
    static let faint = Color(red: 0.52, green: 0.50, blue: 0.46)
    /// Pale lamp light: the colour of healthy rings and lines.
    static let lamp = Color(red: 1.0, green: 0.86, blue: 0.66)
    /// The amber bloom a lamp throws into the haze.
    static let ember = Color(red: 1.0, green: 0.64, blue: 0.28)
    static let warn = Color(red: 1.0, green: 0.47, blue: 0.10)
    static let critical = Color(red: 1.0, green: 0.27, blue: 0.29)
}

extension Level {
    /// Stroke / text colour for this level.
    var light: Color { color(accent: Fog.lamp) }
    /// Colour of the blurred bloom behind it.
    var bloom: Color { color(accent: Fog.ember) }
    var needsAttention: Bool { self != .good }
}

/// The fogged-glass panel shown under the menu bar item. Always dark.
struct PanelView: View {
    var monitor: SystemMonitor
    var storage: StorageModel
    /// Called when the content changes height, so the window can follow.
    var onResize: () -> Void = {}

    var body: some View {
        Group {
            switch storage.page {
            case .main: main
            case .storage: StoragePage(monitor: monitor, storage: storage)
            case .cleanup: CleanupPage(monitor: monitor, storage: storage)
            }
        }
        .padding(12)
        .frame(width: 360)
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(Fog.text)
        .background(Haze())
        .environment(\.colorScheme, .dark)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { _ in onResize() }
    }

    private var main: some View {
        VStack(spacing: 8) {
            header
            HStack(spacing: 8) {
                RingTile(title: "CPU", symbol: "cpu",
                         value: monitor.cpu, level: monitor.cpuLevel,
                         caption: String(format: "load %.1f", monitor.load))
                RingTile(title: "Memory", symbol: "memorychip",
                         value: monitor.memFraction, level: monitor.memLevel,
                         caption: "\(Format.gb(monitor.memUsed)) used")
                DiskRingButton(monitor: monitor) { storage.show(.storage) }
            }
            if monitor.diskNeedsSuggestions {
                SuggestionRow(monitor: monitor, storage: storage)
            }
            CPUChartTile(monitor: monitor)
            TopConsumersTile(monitor: monitor)
            HStack(spacing: 8) {
                BatteryTile(battery: monitor.battery, level: monitor.chargeLevel)
                NetworkTile(down: monitor.netDown, up: monitor.netUp)
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                ThermalTile(state: monitor.thermal, level: monitor.thermalLevel,
                            batteryTemp: monitor.battery?.temperature)
                PressureTile(pressure: monitor.pressure, level: monitor.memLevel, swap: monitor.swapUsed)
            }
            .fixedSize(horizontal: false, vertical: true)
            if let version = UpdateChecker.shared.available { UpdateRow(version: version) }
            FooterBar()
                .padding(.top, 2)
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text("System Health")
                    .font(.system(size: 15, weight: .semibold))
                    .tracking(0.1)
                Text("\(monitor.chip) · up \(monitor.uptimeText)")
                    .font(.system(size: 11))
                    .foregroundStyle(Fog.dim)
            }
            Spacer()
            StatusPill(text: monitor.statusText, level: monitor.overall)
        }
        .padding(.horizontal, 6)
        .padding(.top, 4)
        .padding(.bottom, 4)
    }
}

/// Fog lying over the glass: diffuse window light from above, a couple of
/// lamp blooms low in the haze, and a darker floor.
private struct Haze: View {
    var body: some View {
        ZStack {
            Fog.smoke.opacity(0.42)
            LinearGradient(stops: [.init(color: .white.opacity(0.055), location: 0),
                                   .init(color: .clear, location: 0.45),
                                   .init(color: .black.opacity(0.22), location: 1)],
                           startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [Color(red: 0.86, green: 0.84, blue: 0.80).opacity(0.13), .clear],
                           center: UnitPoint(x: 0.88, y: 0.0), startRadius: 0, endRadius: 280)
            RadialGradient(colors: [Fog.ember.opacity(0.10), .clear],
                           center: UnitPoint(x: 0.12, y: 0.42), startRadius: 0, endRadius: 190)
            // A low bank of fog drifting across the middle.
            EllipticalGradient(colors: [Color(red: 0.90, green: 0.87, blue: 0.82).opacity(0.07), .clear],
                               center: UnitPoint(x: 0.5, y: 0.52), startRadiusFraction: 0, endRadiusFraction: 0.6)
            RadialGradient(colors: [Fog.ember.opacity(0.06), .clear],
                           center: UnitPoint(x: 0.95, y: 0.72), startRadius: 0, endRadius: 150)
        }
        .clipShape(.rect(cornerRadius: 28, style: .continuous))
        .allowsHitTesting(false)
    }
}

/// A small lamp: bright core with a soft bloom around it.
private struct Lamp: View {
    var color: Color
    var bloom: Color
    var size: CGFloat = 6

    var body: some View {
        ZStack {
            Circle().fill(bloom).frame(width: size * 2.6, height: size * 2.6).blur(radius: size * 0.9).opacity(0.75)
            Circle().fill(color).frame(width: size, height: size)
        }
        .frame(width: size, height: size)
    }
}

private struct StatusPill: View {
    var text: String
    var level: Level

    var body: some View {
        HStack(spacing: 7) {
            if level.needsAttention {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(level.light)
            } else {
                Lamp(color: Fog.lamp, bloom: Fog.ember)
            }
            Text(text)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(level.needsAttention ? level.light : Fog.text.opacity(0.9))
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .background {
            Capsule().fill(level.needsAttention ? AnyShapeStyle(level.light.opacity(0.16)) : AnyShapeStyle(Color.white.opacity(0.06)))
            Capsule().strokeBorder(level.needsAttention ? level.light.opacity(0.55) : Color.white.opacity(0.12), lineWidth: 0.75)
        }
        .animation(.smooth, value: level)
    }
}

// MARK: Tiles

/// Frosted pane: a faint haze fill with a hairline that catches light along the top edge.
/// Tinted and outlined in the level colour when the reading needs attention.
struct Pane: ViewModifier {
    var level: Level = .good
    var radius: CGFloat = 16

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content.background {
            shape.fill(LinearGradient(colors: [.white.opacity(0.075), .white.opacity(0.03)],
                                      startPoint: .top, endPoint: .bottom))
            if level.needsAttention {
                shape.fill(LinearGradient(colors: [level.light.opacity(0.20), level.light.opacity(0.09)],
                                          startPoint: .top, endPoint: .bottom))
                shape.strokeBorder(level.light.opacity(0.55), lineWidth: 1)
            } else {
                shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.17), .white.opacity(0.035)],
                                                  startPoint: .top, endPoint: .bottom), lineWidth: 0.75)
            }
        }
        .animation(.smooth, value: level)
    }
}

struct Tile<Content: View>: View {
    var level: Level = .good
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .modifier(Pane(level: level))
    }
}

/// Small tracked caps label used to title every tile.
struct TileHeader: View {
    var title: String
    var symbol: String
    var level: Level = .good

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: level.needsAttention ? "exclamationmark.triangle.fill" : symbol)
                .font(.system(size: 9.5, weight: .semibold))
            Text(title.uppercased())
                .font(.system(size: 9.5, weight: .semibold))
                .tracking(0.9)
                .lineLimit(1)
        }
        .foregroundStyle(level.needsAttention ? level.light : Fog.dim)
    }
}

/// Primary reading inside a tile.
private struct Reading: View {
    var text: String
    var size: CGFloat = 16
    var level: Level = .good

    var body: some View {
        Text(text)
            .font(.system(size: size, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(level.needsAttention ? level.light : Fog.text)
    }
}

struct Detail: View {
    var text: String
    var body: some View {
        Text(text)
            .font(.system(size: 10.5))
            .monospacedDigit()
            .foregroundStyle(Fog.dim)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }
}

/// The Disk ring, which opens the storage breakdown.
private struct DiskRingButton: View {
    var monitor: SystemMonitor
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            RingTile(title: "Disk", symbol: "internaldrive",
                     value: monitor.diskUsedFraction, level: monitor.diskLevel,
                     caption: "\(Format.gb(monitor.diskFree)) free", opens: true)
                .overlay {
                    if hovering {
                        RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Fog.lamp.opacity(0.45), lineWidth: 1)
                    }
                }
                .contentShape(.rect(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .help("See what's using your storage")
        .accessibilityLabel("Disk, \(Format.gb(monitor.diskFree)) free. Show storage")
    }
}

private struct RingTile: View {
    var title: String
    var symbol: String
    var value: Double
    var level: Level
    var caption: String
    /// Shows a small chevron: clicking the tile leads somewhere.
    var opens = false

    var body: some View {
        VStack(spacing: 9) {
            ZStack {
                Ring(value: value, level: level)
                Text(Format.percent(value))
                    .font(.system(size: 16, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Fog.text)
            }
            .frame(width: 66, height: 66)
            VStack(spacing: 3) {
                HStack(spacing: 3) {
                    TileHeader(title: title, symbol: symbol, level: level)
                    if opens {
                        Image(systemName: "chevron.right").font(.system(size: 7.5, weight: .bold)).foregroundStyle(Fog.faint)
                    }
                }
                Detail(text: caption)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 14)
        .padding(.bottom, 11)
        .padding(.horizontal, 6)
        .modifier(Pane(level: level))
    }
}

/// A ring of lamp light: the arc blooms into the haze, brightest at its leading end.
private struct Ring: View {
    var value: Double
    var level: Level

    private let width: CGFloat = 5.5

    var body: some View {
        let fraction = min(max(value, 0.005), 1)
        let light = level.light, bloom = level.bloom
        let arc = Circle()
            .trim(from: 0, to: fraction)
            .rotation(.degrees(-90))
        ZStack {
            // Haze the light falls into; fuller rings glow further.
            Circle()
                .fill(RadialGradient(colors: [bloom.opacity(0.10 + 0.14 * fraction), .clear],
                                     center: .center, startRadius: 4, endRadius: 46))
                .padding(-12)
            Circle().stroke(Color.white.opacity(0.085), lineWidth: width)
            arc.stroke(bloom, style: StrokeStyle(lineWidth: width + 3, lineCap: .round))
                .blur(radius: 7)
                .opacity(0.6)
            arc.stroke(AngularGradient(colors: [light.opacity(0.5), light],
                                       center: .center, startAngle: .degrees(-90),
                                       endAngle: .degrees(-90 + 360 * fraction)),
                       style: StrokeStyle(lineWidth: width, lineCap: .round))
            // The lamp itself, at the head of the arc.
            GeometryReader { geo in
                let r = min(geo.size.width, geo.size.height) / 2
                let angle = Angle.degrees(-90 + 360 * fraction).radians
                ZStack {
                    Circle().fill(bloom).frame(width: 16, height: 16).blur(radius: 6)
                    Circle().fill(Color.white.opacity(0.9)).frame(width: 3, height: 3).blur(radius: 0.6)
                }
                .position(x: geo.size.width / 2 + r * cos(angle), y: geo.size.height / 2 + r * sin(angle))
            }
        }
    }
}

private struct CPUChartTile: View {
    var monitor: SystemMonitor

    var body: some View {
        let level = monitor.cpuLevel
        let light = level.light, bloom = level.bloom
        Tile(level: level) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    TileHeader(title: "CPU activity", symbol: "waveform.path.ecg", level: level)
                    Spacer()
                    Text("last 2 min")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Fog.faint)
                }
                Chart {
                    ForEach(monitor.cpuHistory) { sample in
                        AreaMark(x: .value("Time", sample.date), y: .value("CPU", sample.value))
                            .foregroundStyle(LinearGradient(colors: [bloom.opacity(0.30), bloom.opacity(0.0)],
                                                            startPoint: .top, endPoint: .bottom))
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Time", sample.date), y: .value("CPU", sample.value))
                            .foregroundStyle(light)
                            .lineStyle(StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                            .interpolationMethod(.monotone)
                    }
                    if let last = monitor.cpuHistory.last {
                        PointMark(x: .value("Time", last.date), y: .value("CPU", last.value))
                            .symbolSize(22)
                            .foregroundStyle(Color.white.opacity(0.95))
                    }
                }
                .chartYScale(domain: 0...1)
                .chartXScale(domain: monitor.now.addingTimeInterval(-SystemMonitor.historyWindow)...monitor.now)
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .chartLegend(.hidden)
                .frame(height: 50)
                .shadow(color: bloom.opacity(0.55), radius: 5)
                .background(alignment: .bottom) {
                    Rectangle().fill(Color.white.opacity(0.08)).frame(height: 0.5)
                }
            }
        }
    }
}

/// The apps using the most CPU or memory right now.
private struct TopConsumersTile: View {
    enum Sort: String { case cpu, memory }

    var monitor: SystemMonitor
    @AppStorage("topSort") private var sort: Sort = .cpu

    var body: some View {
        let rows = sort == .cpu ? monitor.topByCPU : monitor.topByMemory
        let peak = rows.map(value).max() ?? 1
        Tile {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    TileHeader(title: "Top consumers", symbol: "list.bullet")
                    Spacer()
                    HStack(spacing: 2) {
                        Segment(title: "CPU", selected: sort == .cpu) { sort = .cpu }
                        Segment(title: "Memory", selected: sort == .memory) { sort = .memory }
                    }
                    .modifier(SegmentTrack())
                }
                if rows.isEmpty {
                    Detail(text: "Measuring…")
                        .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                } else {
                    VStack(spacing: 7) {
                        ForEach(rows) { row in
                            ConsumerRow(usage: row, text: label(row), share: peak > 0 ? value(row) / peak : 0)
                        }
                    }
                }
            }
        }
    }

    private func value(_ usage: ProcessUsage) -> Double {
        sort == .cpu ? usage.cpu : Double(usage.memory)
    }

    private func label(_ usage: ProcessUsage) -> String {
        if sort == .cpu { return usage.cpu >= 10 ? String(format: "%.0f%%", usage.cpu) : String(format: "%.1f%%", usage.cpu) }
        return usage.memory >= 1_073_741_824 ? Format.gb(usage.memory) : "\(usage.memory / 1_048_576) MB"
    }
}

/// One half of a small two-way switch.
struct Segment: View {
    var title: String
    var selected: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(selected ? Fog.text : Fog.faint)
                .padding(.horizontal, 8)
                .frame(height: 18)
                .background {
                    if selected {
                        Capsule().fill(Fog.lamp.opacity(0.16))
                        Capsule().strokeBorder(Fog.lamp.opacity(0.35), lineWidth: 0.75)
                    }
                }
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct SegmentTrack: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(2).background {
            Capsule().fill(Color.white.opacity(0.05))
            Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.75)
        }
    }
}

/// A share of the largest row, as a strip of lamp light.
struct LampStrip: View {
    var share: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.06))
                Capsule()
                    .fill(LinearGradient(colors: [Fog.ember.opacity(0.55), Fog.lamp.opacity(0.9)],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(3, geo.size.width * min(max(share, 0), 1)))
            }
        }
        .frame(height: 2.5)
    }
}

private struct ConsumerRow: View {
    var usage: ProcessUsage
    var text: String
    var share: Double

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if let icon = IconCache.icon(for: usage.iconPath) {
                    Image(nsImage: icon).resizable().interpolation(.high)
                } else {
                    Image(systemName: "gearshape").font(.system(size: 10)).foregroundStyle(Fog.faint)
                }
            }
            .frame(width: 16, height: 16)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(usage.name)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Fog.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if usage.processCount > 1 {
                        Text("×\(usage.processCount)")
                            .font(.system(size: 9.5))
                            .monospacedDigit()
                            .foregroundStyle(Fog.faint)
                    }
                    Spacer(minLength: 6)
                    Text(text)
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Fog.text.opacity(0.92))
                }
                LampStrip(share: share)
            }
        }
        .help(usage.processCount > 1 ? "\(usage.name) · \(usage.processCount) processes" : usage.name)
    }
}

private struct BatteryTile: View {
    var battery: Probes.Battery?
    var level: Level

    var body: some View {
        Tile(level: level) {
            VStack(alignment: .leading, spacing: 5) {
                TileHeader(title: "Battery", symbol: symbol, level: level)
                if let b = battery {
                    Reading(text: "\(b.percent)%", size: 24, level: level)
                        .padding(.top, 1)
                    Detail(text: statusLine(b))
                    if let health = b.health {
                        let worn = health < 0.8
                        Text("Health \(Format.percent(health))" + (b.cycles.map { " · \($0) cycles" } ?? ""))
                            .font(.system(size: 10.5, weight: worn ? .medium : .regular))
                            .monospacedDigit()
                            .foregroundStyle(worn ? Fog.warn.opacity(0.9) : Fog.dim)
                            .help(worn ? "Below 80% of original capacity. Apple recommends a battery service." : "")
                    }
                } else {
                    Reading(text: "No battery").foregroundStyle(Fog.dim)
                }
            }
        }
    }

    private var symbol: String {
        guard let b = battery else { return "powerplug" }
        if b.charging { return "battery.100percent.bolt" }
        switch b.percent {
        case 88...: return "battery.100percent"
        case 63...: return "battery.75percent"
        case 38...: return "battery.50percent"
        case 13...: return "battery.25percent"
        default: return "battery.0percent"
        }
    }

    private func statusLine(_ b: Probes.Battery) -> String {
        if b.charging { return b.minutesRemaining.map { "Charging · full in \(Format.duration(minutes: $0))" } ?? "Charging" }
        if b.onPower { return "On power adapter" }
        return b.minutesRemaining.map { "\(Format.duration(minutes: $0)) remaining" } ?? "Estimating…"
    }
}

private struct NetworkTile: View {
    var down: Double
    var up: Double

    var body: some View {
        Tile {
            VStack(alignment: .leading, spacing: 8) {
                TileHeader(title: "Network", symbol: "network")
                row("arrow.down", Format.rate(down), Fog.lamp)
                row("arrow.up", Format.rate(up), Fog.faint)
            }
        }
    }

    private func row(_ symbol: String, _ text: String, _ color: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(color)
                .frame(width: 12)
            Reading(text: text)
        }
    }
}

private struct ThermalTile: View {
    var state: ProcessInfo.ThermalState
    var level: Level
    var batteryTemp: Double?

    var body: some View {
        Tile(level: level) {
            VStack(alignment: .leading, spacing: 6) {
                TileHeader(title: "Thermals", symbol: "thermometer.medium", level: level)
                Reading(text: label, level: level)
                if let batteryTemp {
                    Detail(text: String(format: "Battery %.0f °C", batteryTemp))
                }
            }
        }
    }

    private var label: String {
        switch state {
        case .nominal: "Cool"
        case .fair: "Warm"
        case .serious: "Hot · throttling"
        case .critical: "Critical"
        @unknown default: "Unknown"
        }
    }
}

private struct PressureTile: View {
    var pressure: Int32
    var level: Level
    var swap: UInt64

    var body: some View {
        Tile(level: level) {
            VStack(alignment: .leading, spacing: 6) {
                TileHeader(title: "Memory pressure", symbol: "gauge.with.dots.needle.67percent", level: level)
                Reading(text: level == .critical ? "Critical" : level == .warn ? "Elevated" : "Normal", level: level)
                Detail(text: "Swap \(Format.gb(swap))")
            }
        }
    }
}

// MARK: Footer

/// Says there's a newer release. Quiet on purpose: nothing is wrong.
private struct UpdateRow: View {
    var version: String

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Smolder \(version) is available")
                    .font(.system(size: 11.5, weight: .medium))
                Detail(text: "You have \(UpdateChecker.current)")
            }
            Spacer(minLength: 6)
            Button("See what's new") { UpdateChecker.shared.openReleasePage() }
                .buttonStyle(FogButtonStyle(prominent: true))
        }
        .padding(12)
        .modifier(Pane())
    }
}

private struct FooterBar: View {
    @AppStorage("labelMode") private var labelMode: LabelMode = .disk
    @State private var openAtLogin = LoginItem.isEnabled
    @AppStorage(LowSpaceNotifier.enabledKey) private var notify = true
    @AppStorage(UpdateChecker.enabledKey) private var checkForUpdates = true

    var body: some View {
        HStack(spacing: 8) {
            Button {
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
            } label: {
                Label("Activity Monitor", systemImage: "chart.bar.xaxis")
            }
            Button {
                if let url = URL(string: "x-apple.systempreferences:com.apple.settings.Storage") {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                Label("Storage", systemImage: "internaldrive")
            }
            Spacer()
            Menu {
                Picker("Menu bar shows", selection: $labelMode) {
                    ForEach(LabelMode.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Open at login", isOn: $openAtLogin)
                    .onChange(of: openAtLogin) { _, on in
                        LoginItem.set(on)
                        openAtLogin = LoginItem.isEnabled
                    }
                Toggle("Notify when space is low", isOn: $notify)
                    .onChange(of: notify) { _, on in if on { LowSpaceNotifier.shared.askPermission() } }
                Toggle("Check for updates", isOn: $checkForUpdates)
                    .onChange(of: checkForUpdates) { _, on in UpdateChecker.shared.setEnabled(on) }
                Divider()
                Text("Version \(UpdateChecker.current)")
                Button("Quit Smolder") { NSApp.terminate(nil) }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Fog.dim)
                    .frame(width: 30, height: 26)
                    .contentShape(.capsule)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .background {
                Capsule().fill(Color.white.opacity(0.06))
                Capsule().strokeBorder(Color.white.opacity(0.11), lineWidth: 0.75)
            }
        }
        .buttonStyle(FogButtonStyle())
        .labelStyle(.titleAndIcon)
    }
}

/// Quiet capsule button that brightens like a lamp warming up when pressed.
struct FogButtonStyle: ButtonStyle {
    /// The main action on a page: lit all the time.
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        Inner(configuration: configuration, prominent: prominent)
    }

    private struct Inner: View {
        let configuration: Configuration
        let prominent: Bool
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            let lit = enabled && (prominent || hovering || configuration.isPressed)
            configuration.label
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(lit ? Fog.text : Fog.dim)
                .padding(.horizontal, 11)
                .frame(height: 26)
                .background {
                    Capsule().fill(Color.white.opacity(configuration.isPressed ? 0.15 : hovering && enabled ? 0.10 : 0.06))
                    if prominent && enabled { Capsule().fill(Fog.lamp.opacity(0.14)) }
                    Capsule().strokeBorder(lit ? Fog.lamp.opacity(0.35) : Color.white.opacity(0.11), lineWidth: 0.75)
                }
                .contentShape(.capsule)
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.15), value: lit)
        }
    }
}
