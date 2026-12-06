import Foundation
import IOKit
import IOKit.ps
import IOKit.pwr_mgt

// MARK: - GPU time per app

/// GPU time each process has submitted, from the GPU driver's per-client
/// counters (the same ones Activity Monitor's GPU tab uses). Readable for every process.
final class GPUReader {
    private var prev: [Int32: Double] = [:]
    private var prevAt = Date()

    /// GPU busy share per pid over the last interval, in percent of the whole GPU.
    func sample() -> [Int32: Double] {
        guard let now = Self.readCounters(for: nil) else { return [:] }
        let t = Date()
        let wallNs = t.timeIntervalSince(prevAt) * 1e9
        var out: [Int32: Double] = [:]
        if wallNs > 0 {
            for (pid, v) in now { if let p = prev[pid], v >= p, v > p { out[pid] = min(100, (v - p) / wallNs * 100) } }
        }
        prev = now
        prevAt = t
        return out
    }

    static func cumulativeTimeNanoseconds(for pid: Int32) -> Double? {
        readCounters(for: pid)?[pid]
    }

    private static func readCounters(for target: Int32?) -> [Int32: Double]? {
        var now: [Int32: Double] = [:]
        let acc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AGXAccelerator"))
        guard acc != 0 else { return nil }
        defer { IOObjectRelease(acc) }
        var it: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(acc, kIOServicePlane, &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            guard let creator = IORegistryEntryCreateCFProperty(s, "IOUserClientCreator" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? String,
                  creator.hasPrefix("pid "), let comma = creator.firstIndex(of: ","),
                  let pid = Int32(creator[creator.index(creator.startIndex, offsetBy: 4)..<comma]),
                  target == nil || pid == target else { continue }
            let usage = IORegistryEntryCreateCFProperty(s, "AppUsage" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [[String: Any]] ?? []
            let counters = usage.compactMap { ($0["accumulatedGPUTime"] as? NSNumber)?.doubleValue }
                .filter { $0.isFinite && $0 >= 0 }
            if !counters.isEmpty { now[pid, default: 0] += counters.reduce(0, +) }
        }
        return now
    }
}

// MARK: - Apps holding the Mac awake

struct AwakeHold: Identifiable, Hashable {
    let pid: Int32
    let name: String
    let kinds: [String]     // e.g. "No idle sleep"
    let reasons: [String]   // the app's own label, e.g. "Electron"
    var id: Int32 { pid }
}

/// Power assertions by process: who is stopping the Mac or its display from sleeping.
func awakeHolds(names: [Int32: String]) -> [AwakeHold] {
    var d: Unmanaged<CFDictionary>?
    guard IOPMCopyAssertionsByProcess(&d) == kIOReturnSuccess,
          let dict = d?.takeRetainedValue() as? [NSNumber: [[String: Any]]] else { return [] }
    func kind(_ t: String) -> String? {
        switch t {
        case "NoIdleSleepAssertion", "PreventUserIdleSystemSleep": "Prevents sleep"
        case "NoDisplaySleepAssertion", "PreventUserIdleDisplaySleep": "Keeps display on"
        case "PreventSystemSleep": "Prevents sleep, even with the lid closed"
        case "UserIsActive": nil          // input and system bookkeeping, not an app holding the Mac awake
        default: nil
        }
    }
    var out: [AwakeHold] = []
    for (pidNum, list) in dict {
        let pid = pidNum.int32Value
        let kinds = Set(list.compactMap { kind($0["AssertType"] as? String ?? "") })
        guard !kinds.isEmpty else { continue }
        let reasons = list.filter { kind($0["AssertType"] as? String ?? "") != nil }
            .compactMap { $0["AssertName"] as? String }
        out.append(AwakeHold(pid: pid, name: names[pid] ?? "pid \(pid)", kinds: kinds.sorted(), reasons: Array(Set(reasons)).sorted()))
    }
    return out.sorted { $0.name < $1.name }
}

// MARK: - Battery

/// Apple's own battery health ("Maximum Capacity" and condition), as System
/// Information reports it. macOS computes this from its battery model; it isn't
/// in the battery's public registers, so we ask system_profiler (about 0.1 s).
func appleBatteryHealth() -> (percent: Int?, condition: String?) {
    let out = run("/usr/sbin/system_profiler", ["SPPowerDataType", "-json"])
    guard let data = out.data(using: .utf8),
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let items = root["SPPowerDataType"] as? [[String: Any]] else { return (nil, nil) }
    for item in items {
        guard let h = item["sppower_battery_health_info"] as? [String: Any] else { continue }
        let pct = (h["sppower_battery_health_maximum_capacity"] as? String).flatMap { Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "% "))) }
        return (pct, h["sppower_battery_health"] as? String)
    }
    return (nil, nil)
}

struct BatteryInfo {
    var percent: Int
    var charging: Bool
    var onAC: Bool
    var minutesLeft: Int?       // to empty, or to full while charging
    var watts: Double?          // positive while discharging
    var cycles: Int?
    var healthPercent: Int?     // Apple's "Maximum Capacity", as System Information shows it
    var condition: String?      // Apple's condition, e.g. "Good"
    var rawPercent: Int?        // full-charge capacity against design capacity, from the battery's own registers
    var designMAh: Int?
    var fullMAh: Int?
}

func readBattery() -> BatteryInfo? {
    let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
    let list = IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef]
    guard let ps = list.first,
          let desc = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
          (desc[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { return nil }
    let cur = desc[kIOPSCurrentCapacityKey] as? Int ?? 0
    let max = desc[kIOPSMaxCapacityKey] as? Int ?? 100
    let charging = desc[kIOPSIsChargingKey] as? Bool ?? false
    let onAC = (desc[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
    let minutes = charging ? desc[kIOPSTimeToFullChargeKey] as? Int : desc[kIOPSTimeToEmptyKey] as? Int
    var b = BatteryInfo(percent: max > 0 ? cur * 100 / max : cur, charging: charging, onAC: onAC,
                        minutesLeft: (minutes ?? -1) > 0 ? minutes : nil)
    let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
    if svc != 0 {
        defer { IOObjectRelease(svc) }
        var props: Unmanaged<CFMutableDictionary>?
        if IORegistryEntryCreateCFProperties(svc, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
           let p = props?.takeRetainedValue() as? [String: Any] {
            b.cycles = p["CycleCount"] as? Int
            if let mv = (p["Voltage"] as? NSNumber)?.doubleValue,
               let ma = (p["InstantAmperage"] as? NSNumber)?.int64Value {
                let signed = Double(Int16(truncatingIfNeeded: ma))   // the register is a signed 16-bit value
                if signed != 0 { b.watts = -signed * mv / 1e6 }
            }
            if let bd = p["BatteryData"] as? [String: Any] {
                b.designMAh = bd["DesignCapacity"] as? Int
                b.fullMAh = (bd["FullChargeCapacity"] as? Int) ?? (bd["NominalChargeCapacity"] as? Int)
                if let d = b.designMAh, let f = b.fullMAh, d > 0 { b.rawPercent = min(100, Int((Double(f) / Double(d) * 100).rounded())) }
            }
        }
    }
    return b
}
