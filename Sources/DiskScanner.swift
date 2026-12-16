import Foundation
import Darwin

/// Size of one folder (or a few folders shown as one row).
struct FolderSize: Codable, Equatable, Identifiable {
    var name: String
    var path: String
    var bytes: UInt64
    var id: String { path }
}

/// Everything one full scan found. Saved to disk so the panel opens with the last results.
struct ScanResult: Codable {
    var date: Date
    var folders: [FolderSize]
    /// Folders left out because Smolder doesn't have Full Disk Access.
    var skipped: [String]
}

/// Folder totals for one day, kept to work out growth.
struct DayTotals: Codable {
    var date: Date
    var bytes: [String: UInt64]
}

/// Walks folders and adds up what they hold. Slow: only ever call it off the main thread.
enum DiskScanner {
    struct Root { var name: String; var paths: [String] }

    // MARK: Measuring

    struct Measure {
        var allocated: UInt64 = 0
        /// Bytes that deleting the folder would really give back: blocks shared with APFS clones
        /// and files hard-linked from somewhere else don't count.
        var reclaimable: UInt64 = 0
    }

    /// `seen` holds hard-linked files already counted, so a file with two names counts once.
    static func measure(_ path: String, wantReclaimable: Bool, seen: inout Set<UInt64>) -> Measure {
        var total = Measure()
        var links: [UInt64: (found: UInt32, needed: UInt32, bytes: UInt64)] = [:]
        walk(path) { file, info in
            let size = UInt64(max(info.st_blocks, 0)) * 512
            let linked = info.st_nlink > 1 && (info.st_mode & S_IFMT) == S_IFREG
            if !linked || seen.insert(info.st_ino).inserted { total.allocated += size }
            guard wantReclaimable else { return }
            if linked {
                var entry = links[info.st_ino] ?? (0, UInt32(info.st_nlink), privateSize(file))
                entry.found += 1
                links[info.st_ino] = entry
            } else if (info.st_mode & S_IFMT) == S_IFREG {
                total.reclaimable += privateSize(file)
            }
        }
        for entry in links.values where entry.found >= entry.needed { total.reclaimable += entry.bytes }
        return total
    }

    static func measure(_ path: String) -> Measure {
        var seen = Set<UInt64>()
        return measure(path, wantReclaimable: true, seen: &seen)
    }

    /// Visits everything under `path` without following links or leaving the volume.
    private static func walk(_ path: String, _ visit: (UnsafePointer<CChar>, stat) -> Void) {
        guard let cPath = strdup(path) else { return }
        defer { free(cPath) }
        var argv: [UnsafeMutablePointer<CChar>?] = [cPath, nil]
        guard let tree = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return }
        defer { fts_close(tree) }
        while let entry = fts_read(tree) {
            switch Int32(entry.pointee.fts_info) {
            case FTS_F, FTS_SL, FTS_SLNONE, FTS_DEFAULT, FTS_D:
                if let info = entry.pointee.fts_statp { visit(entry.pointee.fts_accpath, info.pointee) }
            default: break
            }
        }
    }

    private static func privateSize(_ path: UnsafePointer<CChar>) -> UInt64 {
        var request = attrlist()
        request.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        request.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE)
        var reply = [UInt8](repeating: 0, count: 16)
        let options = UInt32(FSOPT_NOFOLLOW) | UInt32(FSOPT_ATTR_CMN_EXTENDED)
        guard getattrlist(path, &request, &reply, reply.count, options) == 0 else { return 0 }
        let bytes = reply.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: Int64.self) }
        return UInt64(max(bytes, 0))
    }

    // MARK: Full scan

    /// Reading these without Full Disk Access either fails or makes macOS ask about each one.
    static let protectedHome = ["Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures"]
    static let protectedLibrary = ["Messages", "Mail", "Safari", "Containers", "Group Containers", "Photos",
                                   "Mobile Documents", "CloudStorage", "Calendars", "Reminders", "Biome"]

    private static let libraryNames = [
        "Application Support": "App data", "Containers": "App containers", "Group Containers": "Shared app data",
        "Developer": "Xcode and simulators", "Mobile Documents": "iCloud Drive", "CloudStorage": "Cloud storage",
        "Metadata": "Spotlight index", "Photos": "Photos data",
    ]

    static func hasFullDiskAccess(home: String = NSHomeDirectory()) -> Bool {
        let fd = open(home + "/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
        guard fd >= 0 else { return false }
        close(fd)
        return true
    }

    /// The folders that make up the breakdown, and the ones that had to be left out.
    static func roots(home: String, fullAccess: Bool) -> (roots: [Root], skipped: [String]) {
        var roots = [Root(name: "Applications", paths: ["/Applications", home + "/Applications"]),
                     Root(name: "System library", paths: ["/Library"]),
                     Root(name: "Homebrew", paths: ["/opt/homebrew"])]
        var skipped: [String] = []
        for name in children(of: home) where name != "Library" && name != "Applications" {
            if !fullAccess && (protectedHome.contains(name) || name == ".Trash") { skipped.append(name == ".Trash" ? "Trash" : name); continue }
            roots.append(Root(name: name == ".Trash" ? "Trash" : name, paths: [home + "/" + name]))
        }
        for name in children(of: home + "/Library") {
            let title = libraryNames[name] ?? name
            if !fullAccess && protectedLibrary.contains(name) { skipped.append(title); continue }
            roots.append(Root(name: title, paths: [home + "/Library/" + name]))
        }
        return (roots, skipped)
    }

    static func scan(home: String = NSHomeDirectory()) -> ScanResult {
        let (roots, skipped) = roots(home: home, fullAccess: hasFullDiskAccess(home: home))
        var seen = Set<UInt64>()
        let folders = roots.compactMap { root -> FolderSize? in
            let bytes = root.paths.reduce(UInt64(0)) { $0 + measure($1, wantReclaimable: false, seen: &seen).allocated }
            return bytes > 0 ? FolderSize(name: root.name, path: root.paths[0], bytes: bytes) : nil
        }
        return ScanResult(date: Date(), folders: folders.sorted { $0.bytes > $1.bytes }, skipped: skipped)
    }

    /// Real folders only: a link would count something that lives elsewhere.
    static func children(of path: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).filter {
            var info = stat()
            return lstat(path + "/" + $0, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
        }.sorted()
    }

    /// Runs work on its own low-priority thread with throttled disk access, and never
    /// downloads files that only exist in iCloud.
    static func inBackground<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { continuation in
            let thread = Thread {
                setiopolicy_np(IOPOL_TYPE_DISK, IOPOL_SCOPE_THREAD, IOPOL_THROTTLE)
                setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
                continuation.resume(returning: work())
            }
            thread.name = "Smolder disk scan"
            thread.qualityOfService = .utility
            thread.stackSize = 1 << 20
            thread.start()
        }
    }
}

/// Keeps the last scan and 35 days of folder totals in ~/Library/Application Support/Smolder.
struct ScanStore {
    var folder: URL
    static let keepDays = 35.0

    static var standard: ScanStore {
        ScanStore(folder: URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Smolder"))
    }

    func loadScan() -> ScanResult? { load("scan.json") }
    func loadHistory() -> [DayTotals] { load("history.json") ?? [] }

    func save(_ scan: ScanResult) -> [DayTotals] {
        // One entry per day: a second scan today replaces the first.
        var history = loadHistory().filter {
            scan.date.timeIntervalSince($0.date) < Self.keepDays * 86_400 && !Calendar.current.isDate($0.date, inSameDayAs: scan.date)
        }
        history.append(DayTotals(date: scan.date, bytes: Dictionary(scan.folders.map { ($0.path, $0.bytes) }, uniquingKeysWith: +)))
        write(scan, "scan.json")
        write(history, "history.json")
        return history
    }

    /// The totals to compare against: the newest that are at least a week old, or the oldest there are.
    static func baseline(for date: Date, in history: [DayTotals]) -> DayTotals? {
        let earlier = history.filter { !Calendar.current.isDate($0.date, inSameDayAs: date) && $0.date < date }
            .sorted { $0.date < $1.date }
        return earlier.last { date.timeIntervalSince($0.date) >= 6.5 * 86_400 } ?? earlier.first
    }

    private func load<T: Decodable>(_ name: String) -> T? {
        (try? Data(contentsOf: folder.appendingPathComponent(name))).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private func write<T: Encodable>(_ value: T, _ name: String) {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(value).write(to: folder.appendingPathComponent(name), options: .atomic)
        } catch {
            NSLog("Smolder: could not save \(name): \(error)")
        }
    }
}
