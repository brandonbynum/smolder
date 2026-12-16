import Foundation
import Darwin
import AppKit

/// One app (or standalone process) and the resources it's using right now.
/// Helper processes are grouped under the app bundle that contains them.
struct ProcessUsage: Identifiable, Equatable {
    let id: String          // grouping key: outermost .app path, or the executable path
    let name: String
    let cpu: Double         // percent of one core, like Activity Monitor (can exceed 100)
    let memory: UInt64      // physical footprint in bytes
    let processCount: Int
    let iconPath: String?
}

/// Samples every process the user can inspect and ranks them by CPU and memory.
/// System processes owned by root (kernel_task, WindowServer…) can't be read without
/// admin rights, so they're left out.
final class ProcessSampler {
    private struct Identity { let key: String; let name: String; let iconPath: String? }

    private var lastCPU: [pid_t: UInt64] = [:]
    private var lastTime: UInt64 = 0
    private var identities: [pid_t: Identity] = [:]
    private static let ticksToNanos: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom)
    }()

    func sample(limit: Int = 5) -> (byCPU: [ProcessUsage], byMemory: [ProcessUsage]) {
        let capacity = Int(proc_listallpids(nil, 0)) + 64
        var pids = [pid_t](repeating: 0, count: capacity)
        let count = Int(proc_listallpids(&pids, Int32(capacity * MemoryLayout<pid_t>.size)))
        let now = mach_absolute_time()
        let elapsed = lastTime > 0 ? Double(now - lastTime) * Self.ticksToNanos : 0

        var totals: [String: (identity: Identity, cpu: Double, memory: UInt64, count: Int)] = [:]
        var seenCPU: [pid_t: UInt64] = [:]
        var seenIdentities: [pid_t: Identity] = [:]

        for pid in pids.prefix(max(count, 0)) where pid > 0 {
            var info = rusage_info_v4()
            let ok = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
                }
            } == 0
            guard ok else { continue }

            let cpuTime = info.ri_user_time + info.ri_system_time
            seenCPU[pid] = cpuTime
            var cpu = 0.0
            if elapsed > 0, let last = lastCPU[pid], cpuTime >= last {
                cpu = Double(cpuTime - last) * Self.ticksToNanos / elapsed * 100
            }

            let identity = identities[pid] ?? Self.identify(pid)
            seenIdentities[pid] = identity
            var entry = totals[identity.key] ?? (identity, 0, 0, 0)
            entry.cpu += cpu
            entry.memory += info.ri_phys_footprint
            entry.count += 1
            totals[identity.key] = entry
        }

        lastCPU = seenCPU
        lastTime = now
        identities = seenIdentities

        let all = totals.values.map {
            ProcessUsage(id: $0.identity.key, name: $0.identity.name, cpu: $0.cpu, memory: $0.memory,
                         processCount: $0.count, iconPath: $0.identity.iconPath)
        }
        let byCPU = all.filter { $0.cpu >= 0.1 }.sorted { $0.cpu > $1.cpu }.prefix(limit)
        let byMemory = all.sorted { $0.memory > $1.memory }.prefix(limit)
        return (Array(byCPU), Array(byMemory))
    }

    /// Readable names for common background processes.
    private static let friendlyNames = [
        "com.apple.Virtualization.VirtualMachine": "Virtual machine (Podman/Docker)",
        "com.apple.WebKit.WebContent": "Web content",
        "mds_stores": "Spotlight indexing",
        "mdworker_shared": "Spotlight indexing",
        "backupd": "Time Machine",
        "photoanalysisd": "Photos analysis",
    ]

    private static func identify(_ pid: pid_t) -> Identity {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        let path = length > 0 ? String(cString: buffer) : ""

        // Group helpers under the outermost app bundle, e.g. ".../Google Chrome.app".
        if let range = path.range(of: ".app/") ?? (path.hasSuffix(".app") ? path.range(of: ".app", options: .backwards) : nil) {
            let appPath = String(path[..<range.upperBound]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let bundlePath = "/" + appPath
            let name = FileManager.default.displayName(atPath: bundlePath)
                .replacingOccurrences(of: ".app", with: "")
            return Identity(key: bundlePath, name: name, iconPath: bundlePath)
        }

        var name = (path as NSString).lastPathComponent
        if name.isEmpty {
            var nameBuffer = [CChar](repeating: 0, count: 256)
            proc_name(pid, &nameBuffer, UInt32(nameBuffer.count))
            name = String(cString: nameBuffer)
        }
        if name.isEmpty { name = "pid \(pid)" }
        return Identity(key: path.isEmpty ? "pid:\(pid)" : path, name: friendlyNames[name] ?? name, iconPath: nil)
    }
}

/// App icons, loaded once per bundle.
@MainActor
enum IconCache {
    private static var cache: [String: NSImage] = [:]
    static let generic: NSImage = NSImage(systemSymbolName: "terminal", accessibilityDescription: nil) ?? NSImage()

    static func icon(for path: String?) -> NSImage? {
        guard let path else { return nil }
        if let image = cache[path] { return image }
        let image = NSWorkspace.shared.icon(forFile: path)
        image.size = NSSize(width: 32, height: 32)
        cache[path] = image
        return image
    }
}
