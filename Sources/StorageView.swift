import SwiftUI
import AppKit

// MARK: Main panel

/// Shown under the rings once free space drops below `diskSuggestGB`.
struct SuggestionRow: View {
    var monitor: SystemMonitor
    var storage: StorageModel

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(Format.gb(monitor.diskFree)) free")
                    .font(.system(size: 11.5, weight: .medium)).monospacedDigit()
                Detail(text: summary)
            }
            Spacer(minLength: 6)
            Button("See what") { storage.show(.cleanup) }
                .buttonStyle(FogButtonStyle(prominent: true))
        }
        .padding(12)
        .modifier(LitPane())
    }

    private var summary: String {
        if storage.items == nil { return "Looking for things to clear" }
        if storage.safeBytes > 0 { return "\(Format.size(storage.safeBytes)) is safe to clear" }
        return storage.checkItems.isEmpty ? "Nothing obvious to clear" : "Some large items are worth a look"
    }
}

/// A pane warmed by lamp light, for the thing to act on. Amber, not the warning orange.
private struct LitPane: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        content.background {
            shape.fill(LinearGradient(colors: [Fog.lamp.opacity(0.13), Fog.lamp.opacity(0.05)], startPoint: .top, endPoint: .bottom))
            shape.strokeBorder(Fog.lamp.opacity(0.36), lineWidth: 0.75)
        }
    }
}

/// Back button, title and an optional action at the top of a page.
private struct PageHeader<Trailing: View>: View {
    var title: String
    var subtitle: String
    var back: () -> Void
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 10) {
            Button(action: back) { Image(systemName: "chevron.left") }
                .buttonStyle(FogButtonStyle())
                .accessibilityLabel("Back")
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 15, weight: .semibold)).tracking(0.1)
                Text(subtitle).font(.system(size: 11)).monospacedDigit().foregroundStyle(Fog.dim)
            }
            Spacer()
            trailing
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 4)
    }
}

@MainActor private func freeText(_ monitor: SystemMonitor) -> String {
    "\(Format.gb(monitor.diskFree)) free of \(Format.gb(monitor.diskTotal))"
}

// MARK: Storage page

struct StoragePage: View {
    enum Sort: String { case size, growth }

    var monitor: SystemMonitor
    var storage: StorageModel
    @AppStorage("storageSort") private var sort: Sort = .size

    private static let rowCount = 8

    var body: some View {
        VStack(spacing: 8) {
            PageHeader(title: "Storage", subtitle: freeText(monitor), back: { storage.show(.main) }) {
                Button("Clean up") { storage.show(.cleanup) }
                    .buttonStyle(FogButtonStyle(prominent: true))
            }
            folders
            if let skipped = storage.scan?.skipped, !skipped.isEmpty { access(skipped) }
            HStack {
                Detail(text: status)
                Spacer()
                Button(storage.scanning ? "Scanning…" : "Scan again") { storage.scanNow() }
                    .buttonStyle(FogButtonStyle())
                    .disabled(storage.scanning)
            }
            .padding(.horizontal, 6)
            .padding(.top, 2)
        }
    }

    private var folders: some View {
        let growth = storage.growth
        let rows = rows(growth)
        let peak = rows.map { value($0, growth) }.max() ?? 1
        return Tile {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    TileHeader(title: sort == .size ? "Biggest folders" : "Grew the most", symbol: "folder")
                    Spacer()
                    HStack(spacing: 2) {
                        Segment(title: "Size", selected: sort == .size) { sort = .size }
                        Segment(title: "Growth", selected: sort == .growth) { sort = .growth }
                    }
                    .modifier(SegmentTrack())
                }
                if storage.scan == nil {
                    note(storage.scanning ? "Measuring your folders. The first scan takes a few minutes, and you can close this."
                                          : "Nothing measured yet. Choose Scan again to start.")
                } else if sort == .growth && growth == nil {
                    note("Smolder needs a scan from another day to compare with. It scans once a day.")
                } else if rows.isEmpty {
                    note("Nothing has grown since \(since(growth)).")
                } else {
                    VStack(spacing: 7) {
                        ForEach(rows) { row in
                            FolderRow(folder: row, share: peak > 0 ? value(row, growth) / peak : 0,
                                      change: growth?.bytes[row.path], leadsWithChange: sort == .growth, hasHistory: growth != nil)
                        }
                    }
                    if sort == .size {
                        Detail(text: "Everything else, including macOS: \(Format.gb(storage.otherBytes(shown: rows)))")
                    }
                    if growth != nil {
                        Detail(text: "Growth is since \(since(growth))")
                    }
                }
            }
        }
    }

    private func rows(_ growth: StorageModel.Growth?) -> [FolderSize] {
        let all = storage.scan?.folders ?? []
        guard sort == .growth else { return Array(all.prefix(Self.rowCount)) }
        return Array(all.filter { (growth?.bytes[$0.path] ?? 0) >= FolderRow.smallestChange }
            .sorted { (growth?.bytes[$0.path] ?? 0) > (growth?.bytes[$1.path] ?? 0) }
            .prefix(Self.rowCount))
    }

    private func value(_ folder: FolderSize, _ growth: StorageModel.Growth?) -> Double {
        sort == .size ? Double(folder.bytes) : Double(growth?.bytes[folder.path] ?? 0)
    }

    private func since(_ growth: StorageModel.Growth?) -> String {
        guard let date = growth?.since else { return "the last scan" }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    private var status: String {
        guard let scan = storage.scan else { return "" }
        let minutes = Int(Date().timeIntervalSince(scan.date) / 60)
        if minutes < 2 { return "Scanned just now" }
        if minutes < 60 { return "Scanned \(minutes) minutes ago" }
        if minutes < 1440 { return minutes < 120 ? "Scanned 1 hour ago" : "Scanned \(minutes / 60) hours ago" }
        return "Scanned " + scan.date.formatted(.dateTime.month(.abbreviated).day())
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11)).foregroundStyle(Fog.dim)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
    }

    private func access(_ skipped: [String]) -> some View {
        Tile {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Some folders aren't counted").font(.system(size: 11.5, weight: .medium))
                    Text("Turn on Full Disk Access for Smolder, then scan again to include \(Self.list(skipped)).")
                        .font(.system(size: 10.5)).foregroundStyle(Fog.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Button("Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(FogButtonStyle())
            }
        }
    }

    private static func list(_ names: [String]) -> String {
        // Name the ones people recognise first.
        let known = ["Messages", "Pictures", "Music", "Movies", "Documents", "Desktop", "Downloads"]
        let ordered = known.filter(names.contains) + names.filter { !known.contains($0) }
        guard ordered.count > 4 else { return ordered.formatted(.list(type: .and)) }
        return ordered.prefix(3).joined(separator: ", ") + " and \(ordered.count - 3) others"
    }
}

private struct FolderRow: View {
    /// Changes under 0.1 GB are noise.
    static let smallestChange: Int64 = 107_374_182

    var folder: FolderSize
    var share: Double
    var change: Int64?
    var leadsWithChange: Bool
    /// Without an earlier scan there is no second column.
    var hasHistory: Bool
    @State private var hovering = false

    var body: some View {
        Button {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder.path)])
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(folder.name)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(hovering ? Fog.lamp : Fog.text)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 6)
                    Text(leadsWithChange ? changeText : Format.gb(folder.bytes))
                        .font(.system(size: 11, weight: .medium)).monospacedDigit()
                        .foregroundStyle(Fog.text.opacity(0.92))
                    if hasHistory {
                        Text(leadsWithChange ? Format.gb(folder.bytes) : changeText)
                            .font(.system(size: 10.5)).monospacedDigit()
                            .foregroundStyle(leadsWithChange ? Fog.dim : Fog.lamp)
                            .frame(width: 56, alignment: .trailing)
                    }
                }
                LampStrip(share: share)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Show in Finder: \((folder.path as NSString).abbreviatingWithTildeInPath)")
    }

    private var changeText: String {
        guard let change, abs(change) >= Self.smallestChange else { return "" }
        return (change > 0 ? "+" : "−") + Format.gb(change.magnitude)
    }
}

// MARK: Clean up page

struct CleanupPage: View {
    var monitor: SystemMonitor
    var storage: StorageModel

    var body: some View {
        VStack(spacing: 8) {
            PageHeader(title: "Clean up", subtitle: freeText(monitor), back: { storage.show(.storage) }) { EmptyView() }
            switch storage.step {
            case .choosing: safe
            case .confirming: confirm
            case .clearing: clearing
            case .done(let result): done(result)
            }
            if storage.step == .choosing && !storage.checkItems.isEmpty { check }
        }
    }

    private func heading(_ title: String, _ note: String) -> some View {
        HStack {
            TileHeader(title: title, symbol: title == "Safe" ? "checkmark.circle" : "eye")
            Spacer()
            Text(note).font(.system(size: 10.5)).foregroundStyle(Fog.faint)
        }
    }

    private var safe: some View {
        Tile {
            VStack(alignment: .leading, spacing: 10) {
                heading("Safe", "space you'd get back")
                if storage.items == nil {
                    Detail(text: "Measuring…").frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                } else if storage.safeItems.isEmpty {
                    Detail(text: "Nothing worth clearing right now.").frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                } else {
                    ForEach(storage.safeItems) { SafeRow(item: $0, storage: storage) }
                    Button { storage.askToClear() } label: {
                        Text(storage.selectedBytes > 0 ? "Clear \(Format.size(storage.selectedBytes))…" : "Nothing selected")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(FogButtonStyle(prominent: true))
                    .disabled(storage.selectedBytes == 0)
                }
            }
        }
    }

    private var check: some View {
        Tile {
            VStack(alignment: .leading, spacing: 10) {
                heading("Check first", "space in use")
                ForEach(storage.checkItems) { item in
                    HStack(spacing: 8) {
                        RowText(title: item.title, detail: item.detail)
                        Spacer(minLength: 4)
                        Amount(bytes: item.bytes)
                        Button("Open") { storage.open(item) }
                            .buttonStyle(FogButtonStyle())
                            .accessibilityLabel("Open \(item.title)")
                    }
                }
            }
        }
    }

    private var confirm: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Clear \(Format.size(storage.selectedBytes))?").font(.system(size: 13, weight: .semibold))
            VStack(alignment: .leading, spacing: 4) {
                Text("These folders will be emptied:").foregroundStyle(Fog.dim)
                ForEach(storage.selectedTargets, id: \.path) { target in
                    HStack(spacing: 8) {
                        Text(Self.shortPath(target.path)).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 6)
                        Text(Format.size(target.bytes)).monospacedDigit().fixedSize()
                    }
                    .help(target.path)
                }
            }
            .font(.system(size: 10.5)).foregroundStyle(Fog.text.opacity(0.9))
            Text("This skips the Trash, so you can't undo it.")
                .font(.system(size: 10.5)).foregroundStyle(Fog.dim)
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { storage.backToChoosing() }.buttonStyle(FogButtonStyle())
                Button("Clear \(Format.size(storage.selectedBytes))") { storage.clearConfirmed() }
                    .buttonStyle(FogButtonStyle(prominent: true))
            }
        }
        .padding(12)
        .modifier(LitPane())
    }

    private static func shortPath(_ path: String) -> String {
        // Sample data uses a made-up home folder.
        path.hasPrefix("/Users/you/") ? "~" + path.dropFirst("/Users/you".count) : (path as NSString).abbreviatingWithTildeInPath
    }

    private var clearing: some View {
        Tile {
            VStack(alignment: .leading, spacing: 4) {
                Text("Clearing…").font(.system(size: 13, weight: .semibold))
                Detail(text: "You can close this. The result will be here when you come back.")
            }
        }
    }

    private func done(_ result: StorageModel.ClearResult) -> some View {
        Tile {
            VStack(alignment: .leading, spacing: 8) {
                Text(result.freed > 0 ? "Freed \(Format.size(result.freed))" : "No space freed yet")
                    .font(.system(size: 13, weight: .semibold)).monospacedDigit()
                ForEach(Self.notes(result), id: \.self) { text in
                    Text(text)
                        .font(.system(size: 10.5)).foregroundStyle(Fog.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Spacer()
                    Button("Done") { storage.backToChoosing() }.buttonStyle(FogButtonStyle(prominent: true))
                }
            }
        }
    }

    private static func notes(_ result: StorageModel.ClearResult) -> [String] {
        var notes: [String] = []
        if !result.inUse.isEmpty { notes.append("Left alone because it was in use: \(result.inUse.formatted(.list(type: .and))).") }
        if !result.failed.isEmpty { notes.append("Couldn't clear all of: \(result.failed.formatted(.list(type: .and))).") }
        if notes.isEmpty && Double(result.freed) < Double(result.expected) * 0.5 {
            notes.append("macOS can take a few minutes to release the rest, and other apps may have used some meanwhile.")
        }
        return notes
    }
}

private struct SafeRow: View {
    var item: CleanupItem
    var storage: StorageModel

    var body: some View {
        let bytes = storage.availableBytes(item)
        let usable = bytes >= StorageModel.worthShowing
        let ticked = usable && !storage.unticked.contains(item.kind)
        Button { storage.toggle(item) } label: {
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                        .fill(ticked ? Fog.lamp : Color.white.opacity(0.05))
                    RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                        .strokeBorder(Fog.lamp.opacity(usable ? 0.6 : 0.2), lineWidth: 0.75)
                    if ticked {
                        Image(systemName: "checkmark").font(.system(size: 8, weight: .heavy)).foregroundStyle(Fog.smoke)
                    }
                }
                .frame(width: 15, height: 15)
                RowText(title: item.title, detail: detail)
                Spacer(minLength: 4)
                if usable { Amount(bytes: bytes) }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!usable)
        .help(storage.available(item).map(\.label).joined(separator: ", "))
        .accessibilityAddTraits(ticked ? .isSelected : [])
    }

    private var detail: String {
        let blockers = storage.blockers(item)
        guard !blockers.isEmpty else { return item.detail }
        return blockers.count <= 2 ? "Skipping \(blockers.joined(separator: " and ")), in use" : "Skipping \(blockers.count) that are in use"
    }
}

private struct RowText: View {
    var title: String
    var detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
            Detail(text: detail)
        }
    }
}

private struct Amount: View {
    var bytes: UInt64
    var body: some View {
        Text(Format.size(bytes)).font(.system(size: 11, weight: .medium)).monospacedDigit().fixedSize()
    }
}
