import Foundation
import SwiftUI

struct HistoryPoint: Identifiable {
    let id: Int
    let load: Double
    let clock: Double   // percent of the cluster's top clock
}

enum Cluster { case perf, eff }

struct FocusPoint: Identifiable {
    let id: Int
    let cpu: Double
    let superShare: Double?
    let watts: Double?
}

struct CoolingStatus {
    var throttling = false
    var headline = "No sustained load"
    var detail = "Clocks are free to rise. Run a long job, like a Blender render, to see how long this Mac holds its clocks."
    var sustainedSeconds = 0
}

/// Owns the sampler and publishes readings to the UI. Sampling runs on a
/// background queue so `ps` and IOReport calls never block the window.
@MainActor
final class Monitor: ObservableObject {
    static let shared = Monitor()

    let info: ChipInfo
    @Published private(set) var snap = Snapshot()
    @Published private(set) var histLevels: [[HistoryPoint]] = []
    @Published private(set) var histG: [HistoryPoint] = []
    @Published private(set) var histT: [HistoryPoint] = []   // load = hottest die sensor, °C
    @Published var selected: Int32?
    @Published private(set) var loopsRunning = 0
    @Published private(set) var loopKind = ""
    @Published private(set) var loopLength = 60
    /// Pin keys ("app:Blender", "name:dasd"). Older plain-name pins become name pins.
    @Published private(set) var pins: [String] = {
        var seen = Set<String>()
        return (UserDefaults.standard.stringArray(forKey: "pins") ?? []).map(PinKey.normalized).filter { seen.insert($0).inserted }
    }()
    @Published var treeMode = UserDefaults.standard.string(forKey: "listMode") != "list" {
        didSet { UserDefaults.standard.set(treeMode ? "tree" : "list", forKey: "listMode") }
    }
    @Published private(set) var expanded = Set<String>()
    /// Process filter: "all", "mine", "system", "gpu", "awake".
    @Published var filter = "all"
    let myUID = Int32(getuid())
    @Published var selectedNode: String?
    @Published var search = "" { didSet { pushWatch() } }
    @Published private(set) var focusHistory: [String: [FocusPoint]] = [:]
    @Published private(set) var cooling = CoolingStatus()

    private let sampler: Sampler
    private let queue = DispatchQueue(label: "core-monitor.sampler", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var tickCount = 0
    private var loops: [Process] = []
    private var loopTimer: Timer?
    private var streakStart: [Cluster: Date] = [:]
    private var streakPeak: [Cluster: Double] = [:]

    init() {
        sampler = Sampler()
        info = sampler.info
        UserDefaults.standard.set(pins, forKey: "pins")
        pushWatch()
        sampler.setRowLimit(rowLimit)
    }

    private var interval: Double {
        let v = UserDefaults.standard.double(forKey: Pref.interval)
        return v > 0 ? v : 1
    }
    private var rowLimit: Int {
        let v = UserDefaults.standard.integer(forKey: Pref.rows)
        return v > 0 ? v : 25
    }

    /// Called when Settings change the update interval or list size.
    func applySettings() {
        sampler.setRowLimit(rowLimit)
        timer?.schedule(deadline: .now() + interval, repeating: interval)
    }

    // MARK: Pins and search

    func isPinned(_ key: String) -> Bool { pins.contains(key) }
    func isPinned(name: String) -> Bool { pins.contains(PinKey.name(name)) }

    func togglePin(_ key: String) {
        if let i = pins.firstIndex(of: key) {
            pins.remove(at: i)
            focusHistory[key] = nil
        } else {
            pins.append(key)
        }
        UserDefaults.standard.set(pins, forKey: "pins")
        pushWatch()
    }

    func togglePin(name: String) { togglePin(PinKey.name(name)) }

    func toggleExpanded(_ id: String) {
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
        pushWatch()
    }

    private func pushWatch() {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        let hits: Set<String> = q.isEmpty ? [] : Set(snap.procs.filter { $0.name.lowercased().contains(q) }.prefix(40).map(\.name))
        sampler.setWatch(pins: pins, extra: hits, expanded: expanded)
    }

    // MARK: Tree rows

    struct TreeRow: Identifiable {
        let node: TreeNode
        let depth: Int
        let isOpen: Bool
        let isMatch: Bool
        var id: String { node.id }
    }

    /// The tree flattened to the rows on screen. Pinned apps come first. When
    /// searching, every branch with a match opens and the rest are hidden.
    var treeRows: [TreeRow] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        func matches(_ n: TreeNode) -> Bool {
            n.name.lowercased().contains(q) || (n.pid.map { String($0) == q } ?? false) || n.children.contains(where: matches)
        }
        var out: [TreeRow] = []
        func add(_ n: TreeNode, _ depth: Int) {
            if !q.isEmpty && !matches(n) { return }
            if n.kind != .threads && !passes(n) { return }
            let open = q.isEmpty ? expanded.contains(n.id) : true
            out.append(TreeRow(node: n, depth: depth, isOpen: open && n.isExpandable, isMatch: !q.isEmpty && n.name.lowercased().contains(q)))
            if open { for c in n.children { add(c, depth + 1) } }
        }
        let pinnedApps = Set(pins.compactMap { k -> String? in let p = PinKey.parse(k); return p.isApp ? p.name : nil })
        let pinnedNames = Set(pins.compactMap { k -> String? in let p = PinKey.parse(k); return p.isApp ? nil : p.name })
        let roots = snap.tree.sorted { a, b in
            let pa = pinnedApps.contains(a.name) && a.kind == .app || pinnedNames.contains(a.name)
            let pb = pinnedApps.contains(b.name) && b.kind == .app || pinnedNames.contains(b.name)
            return pa != pb ? pa : a.cpu > b.cpu
        }
        let filtered = roots.filter(passes)
        for r in (q.isEmpty && filter == "all" ? Array(filtered.prefix(max(rowLimit, 40))) : filtered) { add(r, 0) }
        return out
    }

    var selectedTreeNode: TreeNode? {
        guard let id = selectedNode else { return nil }
        for t in snap.tree { if let n = t.find(id) { return n } }
        return nil
    }

    private var awakePids: Set<Int32> { Set(snap.awake.map(\.pid)) }

    func passes(_ r: ProcRow) -> Bool {
        switch filter {
        case "mine": r.uid == myUID
        case "system": r.uid != myUID
        case "gpu": r.gpu >= 0.1
        case "awake": awakePids.contains(r.pid)
        default: true
        }
    }

    func passes(_ n: TreeNode) -> Bool {
        switch filter {
        case "mine": n.uids.contains(myUID)
        case "system": n.uids.contains { $0 != myUID }
        case "gpu": n.gpu >= 0.1
        case "awake": n.pids.contains { awakePids.contains($0) }
        default: true
        }
    }

    /// Rows for the process list: the busiest ones, or every match for the search.
    var visibleRows: [ProcRow] {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        let rows = snap.procs.filter(passes)
        if q.isEmpty { return Array(rows.prefix(filter == "all" ? rowLimit : 200)) }
        return rows.filter { $0.name.lowercased().contains(q) || String($0.pid) == q }.prefix(80).map { $0 }
    }

    func start() {
        guard timer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + interval, repeating: interval)
        let sampler = self.sampler
        t.setEventHandler { [weak self] in
            let s = sampler.tick()
            DispatchQueue.main.async { self?.apply(s) }
        }
        t.resume()
        timer = t
    }

    /// Takes readings on the calling thread. Used for snapshots and tests.
    func sampleNow(times: Int) {
        for _ in 0..<times {
            Thread.sleep(forTimeInterval: 1)
            apply(sampler.tick())
        }
    }

    private func apply(_ s: Snapshot) {
        snap = s
        tickCount += 1
        if histLevels.count != info.levels.count { histLevels = Array(repeating: [], count: info.levels.count) }
        for k in info.levels.indices {
            histLevels[k].append(HistoryPoint(id: tickCount, load: load(level: k), clock: clockPercent(level: k)))
            if histLevels[k].count > 90 { histLevels[k].removeFirst(histLevels[k].count - 90) }
        }
        histG.append(HistoryPoint(id: tickCount, load: s.gpuUtil ?? 0, clock: s.gpuActive ?? 0))
        if histG.count > 90 { histG.removeFirst(histG.count - 90) }
        if let t = s.temps.chipMax { histT.append(HistoryPoint(id: tickCount, load: t, clock: s.temps.chipAvg ?? t)) }
        if histT.count > 180 { histT.removeFirst(histT.count - 180) }
        if selected == nil || !s.procs.contains(where: { $0.pid == selected }) {
            selected = s.procs.first?.pid
        }
        for f in s.focus {
            var h = focusHistory[f.key] ?? []
            h.append(FocusPoint(id: tickCount, cpu: f.cpu, superShare: f.superShare, watts: f.watts))
            if h.count > 90 { h.removeFirst(h.count - 90) }
            focusHistory[f.key] = h
        }
        if !search.isEmpty { pushWatch() }
        updateCooling()
    }

    // MARK: Derived values

    func ids(_ c: Cluster) -> Range<Int> { ids(level: c == .perf ? 0 : max(0, info.levels.count - 1)) }

    func ids(level k: Int) -> Range<Int> {
        guard info.levels.indices.contains(k) else { return 0..<0 }
        return info.levels[k].cpuIDs
    }

    func load(level k: Int) -> Double {
        let r = ids(level: k).filter { $0 < snap.loads.count }
        guard !r.isEmpty else { return 0 }
        return r.map { snap.loads[$0] }.reduce(0, +) / Double(r.count)
    }

    /// Cluster clocks are read for the fastest and slowest tiers; a middle tier has none yet.
    func mhz(level k: Int) -> Double? {
        k == 0 ? snap.pMHz : k == info.levels.count - 1 ? snap.eMHz : nil
    }
    func maxMHz(level k: Int) -> Double? {
        k == 0 ? info.pMaxMHz : k == info.levels.count - 1 ? info.eMaxMHz : nil
    }
    func clockPercent(level k: Int) -> Double {
        guard let m = mhz(level: k), let top = maxMHz(level: k), top > 0 else { return 0 }
        return min(100, m / top * 100)
    }

    func load(_ c: Cluster) -> Double {
        let r = ids(c).filter { $0 < snap.loads.count }
        guard !r.isEmpty else { return 0 }
        return r.map { snap.loads[$0] }.reduce(0, +) / Double(r.count)
    }

    func mhz(_ c: Cluster) -> Double? { c == .eff ? snap.eMHz : snap.pMHz }
    func maxMHz(_ c: Cluster) -> Double? { c == .eff ? info.eMaxMHz : info.pMaxMHz }

    func clockPercent(_ c: Cluster) -> Double {
        guard let m = mhz(c), let top = maxMHz(c), top > 0 else { return 0 }
        return min(100, m / top * 100)
    }

    var selectedProc: ProcRow? { snap.procs.first { $0.pid == selected } }

    /// One line on what the clusters are doing right now, from the readings.
    var insight: (title: String, body: String) {
        let e = load(.eff), p = load(.perf)
        let ec = clockPercent(.eff), pc = clockPercent(.perf)
        if e > 70 && ec < 60 && ec > 0 {
            return ("Busy but clocked low",
                    "The \(info.lowName.lowercased()) cores are at \(Int(e))% load yet only \(Int(ec))% of their top clock. That's background work: macOS runs it at its most power-efficient frequency, not its fastest.")
        }
        if p > 85 && pc < 85 && pc > 0 {
            return ("All-core clock",
                    "Every \(info.perfName) core is busy, so the cluster runs below its single-core peak to stay within its power budget.")
        }
        if p > 40 && e > 40 {
            return ("Both clusters working",
                    "More threads want to run than the \(info.perfName) cores can hold, so the scheduler spills them onto \(info.lowName.lowercased()) cores instead of making them wait.")
        }
        if p < 15 && e > 25 {
            return ("Background hum",
                    "Your \(info.perfName) cores are mostly asleep while system daemons run on the \(info.lowName.lowercased()) cores. This is what an idle Mac looks like.")
        }
        return ("Waiting for work",
                "Start a load test to see where macOS puts each kind of thread and how the clocks respond.")
    }

    // MARK: Cooling

    /// A cluster under sustained load (over 80% for 20 s or more) whose clock has
    /// fallen more than 10% below the best it reached early in that stretch is
    /// being held back by heat or power limits.
    private func updateCooling() {
        let now = Date()
        var c = CoolingStatus()
        c.detail = info.isFanless
            ? "Clocks are free to rise. Run a long job, like a Blender render, to see how this fanless Mac handles heat."
            : "Clocks are free to rise. Run a long job, like a Blender render, to see how long this Mac holds its clocks."
        var lines: [(Cluster, Int, Int)] = []   // cluster, seconds, drop %
        for cl in [Cluster.perf, .eff] {
            guard load(cl) > 80, let mhz = mhz(cl) else {
                streakStart[cl] = nil; streakPeak[cl] = nil; continue
            }
            let start = streakStart[cl] ?? now
            streakStart[cl] = start
            let secs = Int(now.timeIntervalSince(start))
            if secs <= 15 { streakPeak[cl] = max(streakPeak[cl] ?? 0, mhz) }
            let peak = streakPeak[cl] ?? mhz
            let drop = peak > 0 ? Int(((peak - mhz) / peak * 100).rounded()) : 0
            lines.append((cl, secs, drop))
        }
        if let worst = lines.max(by: { $0.2 < $1.2 }) {
            let name = worst.0 == .perf ? info.perfName : info.lowName.lowercased()
            c.sustainedSeconds = worst.1
            if worst.1 >= 20 && worst.2 >= 10 {
                c.throttling = true
                c.headline = "Throttling: \(name) clock down \(worst.2)%"
                c.detail = "After \(Self.duration(worst.1)) of heavy load the \(name) cores have slowed from their early peak. " + (info.isFanless
                    ? "With no fan, the chip trades speed for temperature."
                    : "Even with the fans running, macOS is trading some speed to keep the chip within its limits.")
            } else {
                c.headline = "Sustained load, \(Self.duration(worst.1))"
                c.detail = "The \(name) cores are busy and still holding their clock. A long render will show whether that lasts."
            }
        }
        if snap.thermal.rawValue >= ThermalLevel.moderate.rawValue && snap.thermal != .unknown && !c.throttling {
            c.headline = "Warming up"
            c.detail = snap.thermal.detail
        }
        cooling = c
    }

    static func duration(_ s: Int) -> String { s < 60 ? "\(s) s" : "\(s / 60) min \(s % 60) s" }

    // MARK: Load test

    enum LoopKind { case background, normal, fill }

    func startLoops(_ kind: LoopKind) {
        stopLoops()
        // Each loop ends by itself after 60 s, even if the app is force-quit.
        let secs = max(10, UserDefaults.standard.integer(forKey: Pref.loopSeconds) > 0 ? UserDefaults.standard.integer(forKey: Pref.loopSeconds) : 60)
        loopLength = secs
        let script = "end=$((SECONDS+\(secs))); while [ $SECONDS -lt $end ]; do :; done"
        let count: Int
        switch kind {
        case .background: count = info.nEff; loopKind = "\(count) background loops"
        case .normal: count = max(1, info.nPerf - 1); loopKind = "\(count) normal loops"
        case .fill: count = info.nEff + info.nPerf; loopKind = "\(count) normal loops"
        }
        for _ in 0..<count {
            let p = Process()
            if kind == .background {
                p.executableURL = URL(fileURLWithPath: "/usr/sbin/taskpolicy")
                p.arguments = ["-b", "/bin/sh", "-c", script]
            } else {
                p.executableURL = URL(fileURLWithPath: "/bin/sh")
                p.arguments = ["-c", script]
            }
            if (try? p.run()) != nil { loops.append(p) }
        }
        loopsRunning = loops.count
        loopTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(secs), repeats: false) { [weak self] _ in
            Task { @MainActor in self?.stopLoops() }
        }
    }

    func stopLoops() {
        loopTimer?.invalidate()
        loopTimer = nil
        for p in loops where p.isRunning { p.terminate() }
        loops.removeAll()
        loopsRunning = 0
    }
}
