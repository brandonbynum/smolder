import Foundation
import Darwin
import IOKit
import IOKit.ps

/// Low-level readers for system statistics. All calls are cheap and safe to run every couple of seconds.
enum Probes {
    static let host = mach_host_self()

    // MARK: CPU

    struct CPUTicks { var user, system, idle, nice: UInt32 }

    static func cpuTicks() -> CPUTicks? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let t = info.cpu_ticks
        return CPUTicks(user: t.0, system: t.1, idle: t.2, nice: t.3)
    }

    static func loadAverage() -> Double {
        var loads = [Double](repeating: 0, count: 3)
        return getloadavg(&loads, 3) > 0 ? loads[0] : 0
    }

    // MARK: Memory

    struct Memory { var used: UInt64; var total: UInt64 }

    /// "Memory Used" as Activity Monitor reports it: app memory + wired + compressed.
    static func memory() -> Memory? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let page = UInt64(vm_kernel_page_size)
        let internalPages = UInt64(stats.internal_page_count), purgeable = UInt64(stats.purgeable_count)
        let app = (internalPages > purgeable ? internalPages - purgeable : 0) * page
        let wired = UInt64(stats.wire_count) * page
        let compressed = UInt64(stats.compressor_page_count) * page
        return Memory(used: app + wired + compressed, total: ProcessInfo.processInfo.physicalMemory)
    }

    /// 1 = normal, 2 = warning, 4 = critical.
    static func memoryPressure() -> Int32 {
        var value: Int32 = 1
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.memorystatus_vm_pressure_level", &value, &size, nil, 0) == 0 ? value : 1
    }

    static func swapUsed() -> UInt64 {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        return sysctlbyname("vm.swapusage", &usage, &size, nil, 0) == 0 ? usage.xsu_used : 0
    }

    // MARK: Disk

    /// Free space on the Data volume, matching `df` (purgeable space not counted).
    static func disk() -> (free: UInt64, total: UInt64)? {
        var s = statfs()
        guard statfs("/System/Volumes/Data", &s) == 0 else { return nil }
        let block = UInt64(s.f_bsize)
        return (UInt64(s.f_bavail) * block, UInt64(s.f_blocks) * block)
    }

    // MARK: Network

    /// Total bytes received/sent on physical (en*) interfaces, using 64-bit counters.
    static func networkBytes() -> (rx: UInt64, tx: UInt64) {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, 6 /* NET_RT_IFLIST2 */, 0]
        var length = 0
        guard sysctl(&mib, 6, nil, &length, nil, 0) == 0, length > 0 else { return (0, 0) }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, 6, &buffer, &length, nil, 0) == 0 else { return (0, 0) }

        var rx: UInt64 = 0, tx: UInt64 = 0
        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= length {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                guard header.ifm_msglen > 0 else { break }
                if header.ifm_type == 0x12 /* RTM_IFINFO2 */ {
                    let msg = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                    if if_indextoname(UInt32(msg.ifm_index), &name) != nil,
                       String(cString: name).hasPrefix("en") {
                        rx += msg.ifm_data.ifi_ibytes
                        tx += msg.ifm_data.ifi_obytes
                    }
                }
                offset += Int(header.ifm_msglen)
            }
        }
        return (rx, tx)
    }

    // MARK: Battery

    struct Battery {
        var percent: Int
        var charging: Bool
        var onPower: Bool
        var minutesRemaining: Int?
        var cycles: Int?
        var health: Double?       // 0...1 of design capacity
        var temperature: Double?  // °C
    }

    static func battery() -> Battery? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let dict = props?.takeRetainedValue() as? [String: Any] else { return nil }
        func int(_ key: String) -> Int? { (dict[key] as? NSNumber)?.intValue }

        let charging = (dict["IsCharging"] as? Bool) ?? false
        let onPower = (dict["ExternalConnected"] as? Bool) ?? false

        var health: Double?
        if let design = int("DesignCapacity"), design > 0,
           let full = int("NominalChargeCapacity") ?? int("AppleRawMaxCapacity") {
            health = min(Double(full) / Double(design), 1)
        }

        // Same estimate the system battery menu uses.
        var minutes: Int?
        if let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef],
           let source = list.first,
           let desc = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any] {
            let key = charging ? "Time to Full Charge" : "Time to Empty"
            if let m = desc[key] as? Int, m > 0, (charging || !onPower) { minutes = m }
        }

        return Battery(
            percent: int("CurrentCapacity") ?? 0,
            charging: charging,
            onPower: onPower,
            minutesRemaining: minutes,
            cycles: int("CycleCount"),
            health: health,
            temperature: int("Temperature").map { Double($0) / 100 }
        )
    }

    // MARK: System

    static func bootTime() -> Date? {
        var tv = timeval()
        var size = MemoryLayout<timeval>.size
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&mib, 2, &tv, &size, nil, 0) == 0 else { return nil }
        return Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1_000_000)
    }

    static func chipName() -> String {
        var size = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 0 else { return "Mac" }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0) == 0 else { return "Mac" }
        return String(cString: buffer)
    }
}
