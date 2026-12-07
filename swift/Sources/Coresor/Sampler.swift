import Darwin
import Foundation
import IOKit

// MARK: - Data types

enum QoS: Int, CaseIterable, Comparable {
    case background, utility, standard, initiated, interactive

    /// Base scheduling priority macOS gives each QoS class.
    init(priority p: Int) {
        switch p {
        case ...4: self = .background
        case ...30: self = .utility
        case ...36: self = .standard
        case ...46: self = .initiated
        default: self = .interactive
        }
    }

    static func < (a: QoS, b: QoS) -> Bool { a.rawValue < b.rawValue }

    var label: String {
        switch self {
        case .background: "Background"
        case .utility: "Utility"
        case .standard: "Default"
        case .initiated: "User-initiated"
        case .interactive: "User-interactive"
        }
    }

    var why: String {
        let hi = ChipNames.high, lo = ChipNames.low.lowercased()
        return switch self {
        case .background:
            "Kept on the \(lo) cores even when the \(hi) cores are idle, so it never costs you speed, heat or battery."
        case .utility:
            "Long-running work such as builds and exports. It can use any core but yields to work you're waiting on."
        case .standard:
            "No class was set. It lands on \(hi) cores when one is free and spills to \(lo) cores when not."
        case .initiated:
            "Something you clicked and are waiting on. It prefers \(hi) cores and can preempt lower classes."
        case .interactive:
            "UI, compositor and audio threads. Highest priority: they preempt everything below so scrolling and typing stay smooth."
        }
    }
}

/// Cluster names as macOS reports them: "Super" and "Efficiency" on M5,
/// "Super" and "Performance" on M5 Pro and Max, which have no efficiency cores.
enum ChipNames {
    static var high = "Performance"
    static var low = "Efficiency"
    static var lowIsEfficiency: Bool { low == "Efficiency" }
}

struct ProcRow: Identifiable, Hashable {
    let pid: Int32
    var ppid: Int32 = 0
    var uid: Int32 = -1
    var path = ""
    var gpu: Double = 0       // % of the GPU, from the driver's per-app counters
    let name: String
    let cpu: Double
    let mainPriority: Int
    var superShare: Double?   // measured, for processes you own
    /// CPU % per QoS band, summed over the process's threads.
    let mix: [QoS: Double]
    var id: Int32 { pid }

    var hasThreadData: Bool { !mix.isEmpty }

    var dominant: QoS {
        mix.filter { $0.value > 0 }.max { $0.value < $1.value }?.key ?? QoS(priority: mainPriority)
    }
    var isMixed: Bool {
        let total = mix.values.reduce(0, +)
        guard total > 0 else { return false }
        return mix.values.filter { $0 / total >= 0.2 }.count > 1
    }
    var mixDescription: String {
        let total = mix.values.reduce(0, +)
        guard total > 0.4 else { return "Idle right now, so this uses the main thread's priority (\(mainPriority))." }
        let parts = mix.filter { $0.value / total >= 0.005 }.sorted { $0.value > $1.value }
            .map { "\($0.key.label.lowercased()) \(Int(($0.value / total * 100).rounded()))%" }
        return "Busy threads by QoS: " + parts.joined(separator: ", ") + "."
    }
}

/// One core type as macOS reports it (hw.perflevelN): "Super", "Performance"
/// or "Efficiency". Index 0 is the fastest tier.
struct CoreLevel: Hashable {
    static let fastestAccentRGB: UInt32 = 0xFF7A1A
    static let efficiencyAccentRGB: UInt32 = 0x3D7BFF
    static let middleAccentRGB: UInt32 = 0xF2C14E

    let index: Int
    let name: String
    let cores: Int
    let clusters: Int
    let l2MB: Int?
    let firstCPU: Int          // kernel CPU numbers: slowest tier first
    var cpuIDs: Range<Int> { firstCPU..<(firstCPU + cores) }
    var isEfficiency: Bool { name == "Efficiency" }
    var accentRGB: UInt32 {
        if index == 0 { return Self.fastestAccentRGB }
        return isEfficiency ? Self.efficiencyAccentRGB : Self.middleAccentRGB
    }
}

struct ChipInfo {
    var levels: [CoreLevel] = []
    var chip = "Apple Silicon"
    var nPerf = 0
    var nEff = 0
    var perfName = "Performance"
    var lowName = "Efficiency"     // "Performance" on M5 Pro and Max
    var pClusters = 1
    var lowClusters = 1
    var memGB = 0
    var model = ""
    var product = "Mac"           // e.g. "MacBook Air (13-inch, M5)"
    var os = ""
    var gpuCores: Int?
    var pL2MB: Int?
    var eL2MB: Int?
    var isFanless: Bool { product.hasPrefix("MacBook Air") }
    var cpuCores: Int { levels.isEmpty ? nPerf + nEff : levels.reduce(0) { $0 + $1.cores } }
    var cpuSummary: String { levels.map { "\($0.cores) \($0.index == 0 ? $0.name : $0.name.lowercased())" }.joined(separator: " + ") }
    var eMaxMHz: Double?
    var pMaxMHz: Double?
    var gpuMaxMHz: Double?
}

struct Snapshot {
    var loads: [Double] = []          // per CPU id, measured
    var coreMHz: [Double?] = []       // per CPU id, from IOReport residency
    var eMHz: Double?
    var pMHz: Double?
    var gpuUtil: Double?
    var gpuActive: Double?
    var gpuMHz: Double?
    var procs: [ProcRow] = []         // every process, busiest first
    var tree: [TreeNode] = []         // processes grouped by app and parent
    var awake: [AwakeHold] = []       // apps holding the Mac or display awake
    var temps = Temps()
    var battery: BatteryInfo?
    var focus: [FocusStats] = []      // one per pin, in pin order
    var thermal: ThermalLevel = .unknown
    var clocksAvailable = false
}

// MARK: - Helpers

func sysctlString(_ name: String) -> String? {
    var size = 0
    guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
    var buf = [CChar](repeating: 0, count: size)
    guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
    return String(cString: buf)
}

func sysctlInt(_ name: String) -> Int? {
    var v: Int64 = 0
    var size = MemoryLayout<Int64>.size
    guard sysctlbyname(name, &v, &size, nil, 0) == 0 else { return nil }
    return size == 4 ? Int(Int32(truncatingIfNeeded: v)) : Int(v)
}

/// Runs a command and returns stdout. Reads the pipe to the end before waiting,
/// so large output can't fill the pipe and hang the process.
func run(_ path: String, _ args: [String]) -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return "" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
}

// MARK: - Per-core load (host_processor_info)

final class CPULoad {
    private var prev: [[UInt32]] = []

    private func ticks() -> [[UInt32]] {
        var n: natural_t = 0
        var info: processor_info_array_t?
        var count: mach_msg_type_number_t = 0
        guard host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &n, &info, &count) == KERN_SUCCESS,
              let info else { return [] }
        let states = Int(CPU_STATE_MAX)
        let out = (0..<Int(n)).map { cpu in
            (0..<states).map { UInt32(bitPattern: info[cpu * states + $0]) }
        }
        vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info),
                      vm_size_t(Int(count) * MemoryLayout<integer_t>.stride))
        return out
    }

    func sample() -> [Double] {
        let cur = ticks()
        defer { prev = cur }
        guard prev.count == cur.count else { return cur.map { _ in 0 } }
        return zip(prev, cur).map { a, b in
            let d = zip(a, b).map { Double($1 &- $0) }
            let total = d.reduce(0, +)
            return total > 0 ? 100 * (total - d[Int(CPU_STATE_IDLE)]) / total : 0
        }
    }
}

// MARK: - Clock states (IOReport, private; loaded at run time so a change can't stop the app)

final class ClockReader {
    private typealias CopyChannels = @convention(c) (CFString?, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFMutableDictionary>?
    private typealias MergeChannels = @convention(c) (CFMutableDictionary, CFMutableDictionary, CFTypeRef?) -> Void
    private typealias CreateSub = @convention(c) (UnsafeMutableRawPointer?, CFMutableDictionary,
                                                  UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>, UInt64, CFTypeRef?) -> OpaquePointer?
    private typealias CreateSamples = @convention(c) (OpaquePointer, CFMutableDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias SamplesDelta = @convention(c) (CFDictionary, CFDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias GetString = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    private typealias StateCount = @convention(c) (CFDictionary) -> Int32
    private typealias StateName = @convention(c) (CFDictionary, Int32) -> Unmanaged<CFString>?
    private typealias StateResidency = @convention(c) (CFDictionary, Int32) -> Int64

    private let createSamples: CreateSamples
    private let samplesDelta: SamplesDelta
    private let getSubGroup: GetString
    private let getName: GetString
    private let stateCount: StateCount
    private let stateName: StateName
    private let stateResidency: StateResidency
    private let sub: OpaquePointer
    private let subChannels: CFMutableDictionary
    private var prev: CFDictionary
    let eTable: [Double]
    let pTable: [Double]
    let gpuTable: [Double]

    init?() {
        guard let h = dlopen("/usr/lib/libIOReport.dylib", RTLD_NOW) else { return nil }
        func sym<T>(_ name: String, _: T.Type) -> T? {
            guard let p = dlsym(h, name) else { return nil }
            return unsafeBitCast(p, to: T.self)
        }
        guard let copy = sym("IOReportCopyChannelsInGroup", CopyChannels.self),
              let merge = sym("IOReportMergeChannels", MergeChannels.self),
              let create = sym("IOReportCreateSubscription", CreateSub.self),
              let samples = sym("IOReportCreateSamples", CreateSamples.self),
              let delta = sym("IOReportCreateSamplesDelta", SamplesDelta.self),
              let subGroup = sym("IOReportChannelGetSubGroup", GetString.self),
              let name = sym("IOReportChannelGetChannelName", GetString.self),
              let count = sym("IOReportStateGetCount", StateCount.self),
              let sname = sym("IOReportStateGetNameForIndex", StateName.self),
              let res = sym("IOReportStateGetResidency", StateResidency.self),
              let channels = copy("CPU Stats" as CFString, nil, 0, 0, 0)?.takeRetainedValue()
        else { return nil }
        if let gpu = copy("GPU Stats" as CFString, nil, 0, 0, 0)?.takeRetainedValue() {
            merge(channels, gpu, nil)
        }
        var subOut: Unmanaged<CFMutableDictionary>?
        guard let s = create(nil, channels, &subOut, 0, nil), let sc = subOut?.takeRetainedValue(),
              let first = samples(s, sc, nil)?.takeRetainedValue() else { return nil }
        createSamples = samples; samplesDelta = delta; getSubGroup = subGroup; getName = name
        stateCount = count; stateName = sname; stateResidency = res
        sub = s; subChannels = sc; prev = first
        let tables = ClockReader.frequencyTables()
        eTable = tables.e; pTable = tables.p; gpuTable = tables.gpu
    }

    /// Frequency tables (MHz) from the power manager node in the I/O registry.
    /// Each entry is a (frequency, voltage) pair of UInt32s.
    private static func frequencyTables() -> (e: [Double], p: [Double], gpu: [Double]) {
        var found: [String: [Double]] = [:]
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceNameMatching("pmgr"), &it) == KERN_SUCCESS else { return ([], [], []) }
        defer { IOObjectRelease(it) }
        while case let s = IOIteratorNext(it), s != 0 {
            defer { IOObjectRelease(s) }
            var props: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(s, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                  let d = props?.takeRetainedValue() as? [String: Any] else { continue }
            for (k, v) in d where k.hasPrefix("voltage-states") {
                guard let data = v as? Data, data.count >= 8 else { continue }
                let raw: [Double] = stride(from: 0, to: data.count - 7, by: 8).map { i in
                    Double(data.subdata(in: i..<i + 4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
                }
                // CPU tables are in kHz, GPU tables in Hz.
                found[k] = raw.map { $0 > 1e8 ? $0 / 1e6 : $0 / 1e3 }
            }
        }
        // The GPU table starts with an "off" entry of 0 and is stored in Hz (checked on M5:
        // states P1-P12 map to 338-1578 MHz, and a Metal render runs at P7-P12).
        let gpu = found["voltage-states9-sram"] ?? found["voltage-states9"] ?? []
        return (found["voltage-states1-sram"] ?? [], found["voltage-states5-sram"] ?? [], gpu)
    }

    private static let idleNames: Set<String> = ["IDLE", "OFF", "DOWN"]

    struct Reading {
        var coreMHz: [String: Double] = [:]   // "ECPU0" -> MHz while active
        var eMHz: Double?
        var pMHz: Double?
        var gpuActive: Double?
        var gpuMHz: Double?
    }

    func sample() -> Reading {
        var r = Reading()
        guard let cur = createSamples(sub, subChannels, nil)?.takeRetainedValue() else { return r }
        defer { prev = cur }
        guard let delta = samplesDelta(prev, cur, nil)?.takeRetainedValue() as NSDictionary?,
              let items = delta["IOReportChannels"] as? [NSDictionary] else { return r }
        for item in items {
            let ch = item as CFDictionary
            let sg = getSubGroup(ch)?.takeUnretainedValue() as String? ?? ""
            let name = getName(ch)?.takeUnretainedValue() as String? ?? ""
            let n = stateCount(ch)
            var states: [(String, Double)] = []
            guard n > 0 else { continue }
            for i in 0..<n {
                let sn = stateName(ch, i)?.takeUnretainedValue() as String? ?? ""
                states.append((sn, Double(stateResidency(ch, i))))
            }
            if sg == "GPU Performance States" && name == "GPUPH" {
                let total = states.reduce(0) { $0 + $1.1 }
                let idle = states.filter { Self.idleNames.contains($0.0) }.reduce(0) { $0 + $1.1 }
                if total > 0 { r.gpuActive = 100 * (total - idle) / total }
                // State "Pn" runs at table entry n.
                var weighted = 0.0, active = 0.0
                for (sn, res) in states where sn.hasPrefix("P") {
                    if let n = Int(sn.dropFirst()), n < gpuTable.count, gpuTable[n] > 0 { weighted += res * gpuTable[n]; active += res }
                }
                if active > 0 { r.gpuMHz = weighted / active }
                continue
            }
            let isCore = sg == "CPU Core Performance States"
            let isCluster = sg == "CPU Complex Performance States" && (name == "ECPU" || name == "PCPU")
            guard isCore || isCluster else { continue }
            let table = name.hasPrefix("E") ? eTable : pTable
            // Non-idle state k runs at table entry k (states are listed slowest first).
            var weighted = 0.0, active = 0.0, k = 0
            for (sn, res) in states where !Self.idleNames.contains(sn) {
                if k < table.count { weighted += res * table[k]; active += res }
                k += 1
            }
            let mhz: Double? = active > 0 ? weighted / active : nil
            if isCore { if let mhz { r.coreMHz[name] = mhz } }
            else if name == "ECPU" { r.eMHz = mhz } else { r.pMHz = mhz }
        }
        return r
    }
}

// MARK: - I/O registry lookups

func registryValue(matching: CFDictionary, key: String) -> Any? {
    let s = IOServiceGetMatchingService(kIOMainPortDefault, matching)
    guard s != 0 else { return nil }
    defer { IOObjectRelease(s) }
    return IORegistryEntryCreateCFProperty(s, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
}

func registryPathValue(_ path: String, key: String) -> Any? {
    let e = IORegistryEntryFromPath(kIOMainPortDefault, path)
    guard e != 0 else { return nil }
    defer { IOObjectRelease(e) }
    return IORegistryEntryCreateCFProperty(e, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
}

// MARK: - GPU utilization (IOKit)

func gpuUtilization() -> Double? {
    var it: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it) == KERN_SUCCESS else { return nil }
    defer { IOObjectRelease(it) }
    while case let s = IOIteratorNext(it), s != 0 {
        defer { IOObjectRelease(s) }
        if let stats = IORegistryEntryCreateCFProperty(s, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? [String: Any],
           let u = stats["Device Utilization %"] as? NSNumber {
            return u.doubleValue
        }
    }
    return nil
}

// MARK: - Processes and thread QoS (via ps, which has the entitlement to read root-owned processes)

struct ProcessSample {
    var rows: [ProcRow] = []
    var bandCounts: [Int32: [QoS: Int]] = [:]
}

func listProcesses() -> [ProcRow] {
    let out = run("/bin/ps", ["-axo", "pid=,ppid=,uid=,pri=,pcpu=,comm=", "-r"])
    var all: [ProcRow] = []
    var seen = Set<Int32>()
    for line in out.split(separator: "\n") {
        let f = line.split(separator: " ", maxSplits: 5, omittingEmptySubsequences: true)
        guard f.count == 6, let pid = Int32(f[0]), let ppid = Int32(f[1]), let uid = Int32(f[2]), let cpu = Double(f[4]),
              seen.insert(pid).inserted else { continue }
        let pri = Int(f[3].trimmingCharacters(in: CharacterSet(charactersIn: "T"))) ?? 31
        let path = String(f[5])
        all.append(ProcRow(pid: pid, ppid: ppid, uid: uid, path: path, name: path.components(separatedBy: "/").last ?? path,
                           cpu: cpu, mainPriority: pri, mix: [:]))
    }
    return all
}

/// Every running process, busiest first. Thread QoS is read for the busiest
/// `limit` processes, any whose name is in `watch`, and every pid in `detail`.
func sampleProcesses(watch: Set<String>, detail: Set<Int32>, limit: Int) -> ProcessSample {
    let all = listProcesses()
    guard !all.isEmpty else { return ProcessSample() }
    var want = Set(all.prefix(limit).map(\.pid))
    for r in all.dropFirst(limit) where watch.contains(r.name) && want.count < limit + 120 { want.insert(r.pid) }
    want.formUnion(detail.prefix(120))
    var mix: [Int32: [QoS: Double]] = [:]
    var counts: [Int32: [QoS: Int]] = [:]
    let threads = run("/bin/ps", ["-M", "-o", "pid=,pri=,pcpu=", "-p", want.map { String($0) }.joined(separator: ",")])
    for line in threads.split(separator: "\n").dropFirst() {
        // -M prints its own columns first; the -o columns are the last three.
        let f = line.split(separator: " ", omittingEmptySubsequences: true)
        guard f.count >= 3, let pid = Int32(f[f.count - 3]), let cpu = Double(f[f.count - 1]),
              let pri = Int(f[f.count - 2].trimmingCharacters(in: CharacterSet(charactersIn: "T"))) else { continue }
        let q = QoS(priority: pri)
        mix[pid, default: [:]][q, default: 0] += cpu
        counts[pid, default: [:]][q, default: 0] += 1
    }
    let rows = all.map { r -> ProcRow in
        var r2 = ProcRow(pid: r.pid, ppid: r.ppid, uid: r.uid, path: r.path, name: r.name, cpu: r.cpu, mainPriority: r.mainPriority, mix: mix[r.pid] ?? [:])
        r2.superShare = nil
        return r2
    }
    return ProcessSample(rows: rows, bandCounts: counts)
}

// MARK: - Sampler

final class Sampler {
    let info: ChipInfo
    private let cpu = CPULoad()
    private let clocks: ClockReader?
    private let meter = PidMeter()
    private let gpuReader = GPUReader()
    private let tempReader = TempReader()
    private var appleHealth: (percent: Int?, condition: String?) = (nil, nil)
    private var appleHealthAt = Date.distantPast
    private let thermal = ThermalReader()
    private let lock = NSLock()
    private var pins: [String] = []
    private var extraWatch = Set<String>()
    private var expanded = Set<String>()
    private var rowLimit = 25
    private var energyTotals: [String: Double] = [:]
    private var lastTree: [TreeNode] = []

    init() {
        let clocks = ClockReader()
        self.clocks = clocks
        var i = ChipInfo()
        i.chip = sysctlString("machdep.cpu.brand_string") ?? i.chip
        // Every core type, fastest first. The kernel numbers CPUs slowest tier first
        // (checked on M5: efficiency cores are cpu0-5).
        let nLevels = max(1, sysctlInt("hw.nperflevels") ?? 2)
        var raw: [(String, Int, Int, Int?)] = []
        for k in 0..<nLevels {
            let cores = sysctlInt("hw.perflevel\(k).physicalcpu") ?? 0
            guard cores > 0 else { continue }
            let per = max(1, sysctlInt("hw.perflevel\(k).cpusperl2") ?? cores)
            raw.append((sysctlString("hw.perflevel\(k).name") ?? "Level \(k)", cores, max(1, cores / per),
                        sysctlInt("hw.perflevel\(k).l2cachesize").map { $0 / 1_048_576 }))
        }
        var first = raw.reduce(0) { $0 + $1.1 }
        i.levels = raw.enumerated().map { k, r in
            first -= r.1
            return CoreLevel(index: k, name: r.0, cores: r.1, clusters: r.2, l2MB: r.3, firstCPU: first)
        }
        i.nPerf = sysctlInt("hw.perflevel0.physicalcpu") ?? 0
        i.nEff = i.levels.last?.cores ?? (sysctlInt("hw.perflevel1.physicalcpu") ?? 0)
        i.perfName = sysctlString("hw.perflevel0.name") ?? i.perfName
        i.lowName = i.levels.count > 1 ? i.levels.last!.name : i.lowName
        i.pClusters = max(1, i.nPerf / max(1, sysctlInt("hw.perflevel0.cpusperl2") ?? i.nPerf))
        i.lowClusters = i.levels.last?.clusters ?? 1
        ChipNames.high = i.perfName
        ChipNames.low = i.lowName
        i.memGB = Int((Double(sysctlInt("hw.memsize") ?? 0) / 1_073_741_824).rounded())
        i.model = sysctlString("hw.model") ?? ""
        i.os = sysctlString("kern.osproductversion") ?? ""
        i.pL2MB = sysctlInt("hw.perflevel0.l2cachesize").map { $0 / 1_048_576 }
        i.eL2MB = i.levels.last?.l2MB
        i.gpuCores = registryValue(matching: IOServiceMatching("AGXAccelerator"), key: "gpu-core-count") as? Int
        if let d = registryPathValue("IODeviceTree:/product", key: "product-name") as? Data {
            i.product = String(decoding: d, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\0 "))
        }
        i.eMaxMHz = clocks?.eTable.max()
        i.pMaxMHz = clocks?.pTable.max()
        i.gpuMaxMHz = clocks?.gpuTable.max()
        info = i
        _ = cpu.sample()
    }

    func setRowLimit(_ n: Int) { lock.lock(); rowLimit = n; lock.unlock() }

    /// `pins` get measured details; `extra` names (search hits) get thread QoS;
    /// `expanded` tree nodes get their threads read.
    func setWatch(pins: [String], extra: Set<String>, expanded: Set<String>) {
        lock.lock(); defer { lock.unlock() }
        for gone in Set(self.pins).subtracting(pins) { energyTotals[gone] = nil }
        self.pins = pins
        extraWatch = extra
        self.expanded = expanded
    }

    private func appNodes(_ name: String, in tree: [TreeNode]) -> [TreeNode] {
        tree.filter { $0.kind == .app && $0.name == name }
    }

    /// Chip-only reading for callers that do not need process or battery polling.
    func hardwareSnapshot() -> Snapshot {
        var s = Snapshot()
        s.loads = cpu.sample()
        if let c = clocks {
            let r = c.sample()
            s.clocksAvailable = !c.eTable.isEmpty && !c.pTable.isEmpty
            s.eMHz = r.eMHz; s.pMHz = r.pMHz; s.gpuActive = r.gpuActive; s.gpuMHz = r.gpuMHz
            // The kernel numbers efficiency cores first, then performance cores.
            s.coreMHz = (0..<s.loads.count).map { id in
                id < info.nEff ? r.coreMHz["ECPU\(id)"] : r.coreMHz["PCPU\(id - info.nEff)"]
            }
        }
        s.gpuUtil = gpuUtilization()
        s.thermal = thermal.level()
        if let t = tempReader { s.temps = t.read() }
        return s
    }

    /// One reading. Call about once a second, off the main thread.
    func tick() -> Snapshot {
        lock.lock()
        let pins = self.pins, extra = extraWatch, expanded = self.expanded, limit = rowLimit, prevTree = lastTree
        lock.unlock()
        var s = hardwareSnapshot()

        // Which processes need their threads read: expanded rows and pinned ones.
        var detail = Set<Int32>()
        for id in expanded {
            if id.hasPrefix("pid:"), let p = Int32(id.dropFirst(4)) { detail.insert(p) }
            for top in prevTree { if let n = top.find(id), let p = n.pid { detail.insert(p) } }
        }
        let pinParsed = pins.map(PinKey.parse)
        var pinNames = Set<String>()
        for p in pinParsed {
            if p.isApp { for a in appNodes(p.name, in: prevTree) { detail.formUnion(a.pids.prefix(8)) } }
            else { pinNames.insert(p.name) }
        }
        let sample = sampleProcesses(watch: pinNames.union(extra), detail: detail, limit: limit)
        for r in sample.rows where pinNames.contains(r.name) { detail.insert(r.pid) }

        let stats = meter.sample(sample.rows.map(\.pid))
        var threads: [Int32: [ThreadGroup]] = [:]
        for pid in detail.prefix(160) {
            if let own = ownThreadGroups(pid) { threads[pid] = own; continue }
            if let c = sample.bandCounts[pid], let r = sample.rows.first(where: { $0.pid == pid }) {
                threads[pid] = c.map { ThreadGroup(qos: $0.key, count: $0.value, cpu: r.mix[$0.key] ?? 0, names: []) }
                    .sorted { $0.cpu > $1.cpu }
            }
        }
        let gpuByPid = gpuReader.sample()
        s.procs = sample.rows.map { r in
            var r2 = r
            r2.gpu = gpuByPid[r.pid] ?? 0
            if let st = stats[r.pid], st.cpuNs > 0 { r2.superShare = min(1, st.superNs / st.cpuNs) }
            return r2
        }
        s.tree = buildTree(rows: s.procs, threads: threads, stats: stats)
        var names: [Int32: String] = [:]
        for r in s.procs { names[r.pid] = r.name }
        s.awake = awakeHolds(names: names)
        s.battery = readBattery()
        if s.battery != nil {
            if Date().timeIntervalSince(appleHealthAt) > 600 { appleHealth = appleBatteryHealth(); appleHealthAt = Date() }
            s.battery?.healthPercent = appleHealth.percent
            s.battery?.condition = appleHealth.condition
        }

        lock.lock()
        s.focus = zip(pins, pinParsed).map { key, p in focusStats(key: key, isApp: p.isApp, name: p.name, s: s, stats: stats, threads: threads) }
        lastTree = s.tree
        lock.unlock()
        return s
    }

    /// Called with `lock` held.
    private func focusStats(key: String, isApp: Bool, name: String, s: Snapshot,
                            stats: [Int32: PidStats], threads: [Int32: [ThreadGroup]]) -> FocusStats {
        var f = FocusStats(key: key, title: name, isApp: isApp)
        var pids: [Int32] = []
        var parts: [FocusPart] = []
        if isApp {
            let apps = appNodes(name, in: s.tree)
            pids = apps.flatMap(\.pids)
            for a in apps { for (q, v) in a.mix { f.mix[q, default: 0] += v } }
            let kids = apps.flatMap(\.children).sorted { $0.cpu > $1.cpu }
            parts = kids.prefix(5).map { k in
                FocusPart(name: k.countLabel.isEmpty || k.kind == .proc ? k.name : "\(k.name) · \(k.countLabel)",
                          cpu: k.cpu, watts: k.kind == .threads ? nil : Measured(k.pids, stats).watts, qos: k.dominant)
            }
            f.partsLabel = kids.first?.kind == .threads ? "Threads by QoS" : "Processes inside"
        } else {
            let rows = s.procs.filter { $0.name == name }
            pids = rows.map(\.pid)
            for r in rows { for (q, v) in r.mix { f.mix[q, default: 0] += v } }
            var byQ: [QoS: ThreadGroup] = [:]
            for p in pids { for g in threads[p] ?? [] {
                var e = byQ[g.qos] ?? ThreadGroup(qos: g.qos, count: 0, cpu: 0, names: [])
                e.count += g.count; e.cpu += g.cpu
                for n in g.names where !e.names.contains(n) { e.names.append(n) }
                byQ[g.qos] = e
            } }
            parts = byQ.values.sorted { $0.cpu > $1.cpu }.prefix(5).map {
                FocusPart(name: "\($0.qos.label) · \($0.count) thread\($0.count == 1 ? "" : "s")", cpu: $0.cpu, watts: nil, qos: $0.qos)
            }
            f.partsLabel = "Threads by QoS"
        }
        f.pids = pids.count
        let mine = s.procs.filter { pids.contains($0.pid) }
        f.cpu = mine.reduce(0) { $0 + $1.cpu }
        f.gpu = mine.reduce(0) { $0 + $1.gpu }
        f.parts = parts
        let m = Measured(pids, stats)
        f.measuredPids = m.readable
        guard m.readable > 0 else { return f }
        f.superShare = m.superShare
        f.watts = m.watts
        f.ipc = m.ipc
        f.memoryMB = m.memMB
        f.threads = pids.compactMap { threadCount($0) }.reduce(0, +)
        energyTotals[key, default: 0] += m.energyJ
        f.energyJ = energyTotals[key] ?? 0
        return f
    }
}
