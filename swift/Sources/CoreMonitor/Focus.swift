import Darwin
import notify
import Foundation

// MARK: - Pins

/// A pin is either a whole app ("app:Blender": every process in its bundle,
/// helpers included) or every process with one name ("name:dasd").
enum PinKey {
    static func app(_ name: String) -> String { "app:" + name }
    static func name(_ name: String) -> String { "name:" + name }
    static func parse(_ key: String) -> (isApp: Bool, name: String) {
        if key.hasPrefix("app:") { return (true, String(key.dropFirst(4))) }
        if key.hasPrefix("name:") { return (false, String(key.dropFirst(5))) }
        return (false, key)   // pins saved before app pins existed were plain names
    }
    static func normalized(_ key: String) -> String {
        let p = parse(key)
        return p.isApp ? app(p.name) : name(p.name)
    }
}

struct FocusPart: Identifiable, Hashable {
    let name: String
    let cpu: Double
    let watts: Double?
    let qos: QoS
    var id: String { name }
}

/// What a pinned app or process is doing. The split, power, energy and IPC are
/// measured from the kernel's per-process counters, summed over the processes
/// macOS lets us read (`measuredPids` of `pids`).
struct FocusStats: Identifiable {
    let key: String
    var id: String { key }
    var title: String
    var isApp: Bool
    var pids = 0
    var measuredPids = 0
    var cpu = 0.0
    var gpu = 0.0
    var superShare: Double?
    var watts: Double?
    var energyJ = 0.0
    var memoryMB: Double?
    var threads: Int?
    var ipc: Double?
    var mix: [QoS: Double] = [:]
    var parts: [FocusPart] = []
    var partsLabel = ""
    var measured: Bool { measuredPids > 0 }
    var running: Bool { pids > 0 }
    var scopeLabel: String {
        isApp ? "Whole app · \(pids) process\(pids == 1 ? "" : "es")" : "\(pids) process\(pids == 1 ? "" : "es") named \(title)"
    }
}

func threadCount(_ pid: pid_t) -> Int? {
    var ti = proc_taskinfo()
    let n = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &ti, Int32(MemoryLayout<proc_taskinfo>.size))
    return n == MemoryLayout<proc_taskinfo>.size ? Int(ti.pti_threadnum) : nil
}

// MARK: - Thermal pressure

/// macOS's own thermal pressure level, the signal it uses to slow the chip down.
enum ThermalLevel: Int {
    case nominal, moderate, heavy, trapping, sleeping, unknown

    var label: String {
        switch self {
        case .nominal: "Nominal"
        case .moderate: "Moderate"
        case .heavy: "Heavy"
        case .trapping: "Critical"
        case .sleeping: "Sleeping"
        case .unknown: "Unknown"
        }
    }
    var detail: String {
        switch self {
        case .nominal: "Plenty of thermal headroom. The chip can run at full clocks."
        case .moderate: "The chassis is warming up. macOS has started to trim clocks on sustained work."
        case .heavy: "Hot. macOS is holding clocks down to keep the chip within its limits."
        case .trapping, .sleeping: "Very hot. macOS is cutting performance hard to cool down."
        case .unknown: "macOS didn't report a thermal level."
        }
    }
}

final class ThermalReader {
    private var token: Int32 = 0
    private let ok: Bool
    init() { ok = notify_register_check("com.apple.system.thermalpressurelevel", &token) == NOTIFY_STATUS_OK }
    func level() -> ThermalLevel {
        guard ok else { return .unknown }
        var state: UInt64 = 0
        guard notify_get_state(token, &state) == NOTIFY_STATUS_OK else { return .unknown }
        return ThermalLevel(rawValue: Int(state)) ?? .unknown
    }
}
