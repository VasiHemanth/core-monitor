import Darwin
import Foundation

// MARK: - Threads

/// The threads of one process that share a QoS class.
struct ThreadGroup: Hashable {
    let qos: QoS
    var count: Int
    var cpu: Double
    var names: [String]
}

/// Thread detail straight from the kernel: base priority, CPU and the name the
/// app gave each thread. macOS only allows this for processes you own.
func ownThreadGroups(_ pid: pid_t) -> [ThreadGroup]? {
    var tids = [UInt64](repeating: 0, count: 4096)
    let bytes = proc_pidinfo(pid, PROC_PIDLISTTHREADS, 0, &tids, Int32(tids.count * 8))
    guard bytes > 0 else { return nil }
    var groups: [QoS: ThreadGroup] = [:]
    for t in tids.prefix(Int(bytes) / 8) {
        var ti = proc_threadinfo()
        guard proc_pidinfo(pid, PROC_PIDTHREADINFO, t, &ti, Int32(MemoryLayout<proc_threadinfo>.size)) > 0 else { continue }
        let q = QoS(priority: Int(ti.pth_priority))   // base priority, not the boosted current one
        let raw = withUnsafeBytes(of: ti.pth_name) { Array($0) }
        let name = String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        var g = groups[q] ?? ThreadGroup(qos: q, count: 0, cpu: 0, names: [])
        g.count += 1
        g.cpu += Double(ti.pth_cpu_usage) / 10      // TH_USAGE_SCALE is 1000
        if !name.isEmpty && !g.names.contains(name) { g.names.append(name) }
        groups[q] = g
    }
    return groups.values.sorted { $0.cpu != $1.cpu ? $0.cpu > $1.cpu : $0.qos > $1.qos }
}

// MARK: - Per-process counters

/// Measured per-process counters (rusage v6): CPU time on each cluster, energy,
/// instructions and cycles. Only readable for processes you own.
struct PidStats {
    var startAbsoluteTime: UInt64 = 0
    var cpuNs = 0.0, superNs = 0.0, energyJ = 0.0, instr = 0.0, cycles = 0.0, wall = 0.0, memMB = 0.0
}

final class PidMeter {
    private struct Base { var start, cpu, pcpu, energy, instr, cycles, at: UInt64 }
    private var prev: [pid_t: Base] = [:]
    private let nsPerTick: Double

    init() {
        var tb = mach_timebase_info()
        mach_timebase_info(&tb)
        nsPerTick = Double(tb.numer) / Double(tb.denom)
    }

    func sample(_ pids: [pid_t]) -> [pid_t: PidStats] {
        var out: [pid_t: PidStats] = [:]
        var next: [pid_t: Base] = [:]
        let now = mach_absolute_time()
        for pid in pids {
            var ru = rusage_info_v6()
            let r = withUnsafeMutablePointer(to: &ru) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
            }
            guard r == 0 else { continue }
            let b = Base(start: ru.ri_proc_start_abstime, cpu: ru.ri_user_time + ru.ri_system_time,
                         pcpu: ru.ri_user_ptime + ru.ri_system_ptime, energy: ru.ri_energy_nj,
                         instr: ru.ri_instructions, cycles: ru.ri_cycles, at: now)
            next[pid] = b
            var s = PidStats(startAbsoluteTime: b.start, memMB: Double(ru.ri_phys_footprint) / 1_048_576)
            // A different start time means the PID was reused: start over rather than wrap.
            if let p = prev[pid], p.start == b.start, b.cpu >= p.cpu, b.pcpu >= p.pcpu,
               b.energy >= p.energy, b.instr >= p.instr, b.cycles >= p.cycles {
                s.cpuNs = Double(b.cpu - p.cpu) * nsPerTick
                s.superNs = Double(b.pcpu - p.pcpu) * nsPerTick
                s.energyJ = Double(b.energy - p.energy) / 1e9
                s.instr = Double(b.instr - p.instr)
                s.cycles = Double(b.cycles - p.cycles)
                s.wall = Double(b.at - p.at) * nsPerTick / 1e9
            }
            out[pid] = s
        }
        prev = next   // drops processes that exited
        return out
    }
}

/// Measured totals over a set of processes, counting only the ones we could read.
struct Measured {
    var total = 0, readable = 0
    var cpuNs = 0.0, superNs = 0.0, energyJ = 0.0, instr = 0.0, cycles = 0.0, wall = 0.0, memMB = 0.0

    init(_ pids: [Int32], _ stats: [Int32: PidStats]) {
        total = pids.count
        for p in pids {
            guard let s = stats[p] else { continue }
            readable += 1
            cpuNs += s.cpuNs; superNs += s.superNs; energyJ += s.energyJ
            instr += s.instr; cycles += s.cycles; memMB += s.memMB
            wall = max(wall, s.wall)
        }
    }

    var superShare: Double? { cpuNs > 0 ? min(1, superNs / cpuNs) : nil }
    var watts: Double? { readable > 0 && wall > 0 ? energyJ / wall : nil }
    var ipc: Double? { cycles > 0 ? instr / cycles : nil }
}

// MARK: - Tree

struct TreeNode: Identifiable {
    enum Kind { case app, proc, group, threads }

    let id: String          // stable: app:<bundle>, pid:<n>, group:<parent>/<name>, thr:<pid>/<qos>
    let kind: Kind
    var name: String
    var pid: Int32?
    var pids: [Int32] = []  // every process in this subtree
    var cpu = 0.0
    var gpu = 0.0
    var uids = Set<Int32>()
    var mix: [QoS: Double] = [:]
    var countLabel = ""
    var note = ""
    var superShare: Double? // measured, when we can read the processes
    var watts: Double?
    var children: [TreeNode] = []
    var canLoadThreads = false

    var dominant: QoS {
        mix.max { $0.value != $1.value ? $0.value < $1.value : $0.key < $1.key }?.key ?? .standard
    }
    var isExpandable: Bool { !children.isEmpty || canLoadThreads }

    func find(_ id: String) -> TreeNode? {
        if self.id == id { return self }
        for c in children { if let f = c.find(id) { return f } }
        return nil
    }
}

/// The outermost `X.app` in a path, so helpers nested inside an app's
/// Frameworks still count as that app.
func appBundle(_ path: String) -> String? {
    guard path.hasPrefix("/"), let r = path.range(of: ".app/") else { return nil }
    return String(path[..<r.lowerBound]) + ".app"
}

func bundleName(_ bundle: String) -> String {
    String((bundle as NSString).lastPathComponent.dropLast(4))
}

func buildTree(rows: [ProcRow], threads: [Int32: [ThreadGroup]], stats: [Int32: PidStats]) -> [TreeNode] {
    var byPid: [Int32: ProcRow] = [:]
    for r in rows where byPid[r.pid] == nil { byPid[r.pid] = r }
    var bundleOf: [Int32: String] = [:]
    var mains: [String: [Int32]] = [:]
    for r in rows {
        guard let b = appBundle(r.path) else { continue }
        bundleOf[r.pid] = b
        if r.path.hasPrefix(b + "/Contents/MacOS/") { mains[b, default: []].append(r.pid) }
    }

    // One parent per process, decided in a fixed order.
    var parentOf: [Int32: Int32] = [:]
    for r in rows {
        if let b = bundleOf[r.pid], let m = mains[b] {
            if m.contains(r.pid) { continue }                                      // sits under the app node
            if r.ppid > 1, byPid[r.ppid] != nil, bundleOf[r.ppid] == b { parentOf[r.pid] = r.ppid }
            else if let first = m.first { parentOf[r.pid] = first }                // e.g. started by launchd
            continue
        }
        if r.ppid > 1, r.ppid != r.pid, byPid[r.ppid] != nil { parentOf[r.pid] = r.ppid }
    }
    var kidsOf: [Int32: [Int32]] = [:]
    for (child, parent) in parentOf { kidsOf[parent, default: []].append(child) }

    var placed = Set<Int32>()

    func threadNodes(_ pid: Int32) -> [TreeNode] {
        (threads[pid] ?? []).map { g in
            var n = TreeNode(id: "thr:\(pid)/\(g.qos.rawValue)", kind: .threads, name: g.names.first ?? "Unnamed")
            n.cpu = g.cpu
            n.mix = [g.qos: g.cpu]
            n.countLabel = "\(g.count) thread\(g.count == 1 ? "" : "s")"
            if g.names.count > 1 { n.note = "+\(g.names.count - 1) more names" }
            else if g.names.isEmpty && g.count > 1 { n.note = "" }
            return n
        }
    }

    func finish(_ n: inout TreeNode) {
        let m = Measured(n.pids, stats)
        n.superShare = m.readable > 0 ? m.superShare : nil
        n.watts = m.watts
    }

    func procNode(_ pid: Int32, includeChildProcs: Bool = true) -> TreeNode? {
        guard let r = byPid[pid], placed.insert(pid).inserted else { return nil }   // visited set: no cycles
        var n = TreeNode(id: "pid:\(pid)", kind: .proc, name: r.name, pid: pid)
        n.pids = [pid]
        n.cpu = r.cpu
        n.gpu = r.gpu
        n.uids = [r.uid]
        n.mix = r.mix.isEmpty ? [QoS(priority: r.mainPriority): r.cpu] : r.mix
        n.countLabel = "\(pid)"
        n.children = threadNodes(pid)
        n.canLoadThreads = threads[pid] == nil
        if includeChildProcs {
            let kids = (kidsOf[pid] ?? []).compactMap { procNode($0) }
            for k in kids { n.pids += k.pids; n.cpu += k.cpu; n.gpu += k.gpu; n.uids.formUnion(k.uids); for (q, v) in k.mix { n.mix[q, default: 0] += v } }
            n.children += grouped(kids, parentId: n.id)
        }
        finish(&n)
        return n
    }

    func grouped(_ nodes: [TreeNode], parentId: String) -> [TreeNode] {
        var order: [String] = []
        var byName: [String: [TreeNode]] = [:]
        for n in nodes {
            if byName[n.name] == nil { order.append(n.name) }
            byName[n.name, default: []].append(n)
        }
        let out: [TreeNode] = order.map { name in
            let same = byName[name]!
            guard same.count > 1 else { return same[0] }
            var g = TreeNode(id: "group:\(parentId)/\(name)", kind: .group, name: name)
            g.children = same.sorted { $0.cpu > $1.cpu }
            for s in same { g.pids += s.pids; g.cpu += s.cpu; g.gpu += s.gpu; g.uids.formUnion(s.uids); for (q, v) in s.mix { g.mix[q, default: 0] += v } }
            g.countLabel = "\(same.count) processes"
            finish(&g)
            return g
        }
        return out.sorted { $0.cpu > $1.cpu }
    }

    var top: [TreeNode] = []
    for (b, mainPids) in mains {
        var app = TreeNode(id: "app:\(b)", kind: .app, name: bundleName(b))
        if mainPids.count == 1, let main = procNode(mainPids[0], includeChildProcs: false) {
            let kids = (kidsOf[mainPids[0]] ?? []).compactMap { procNode($0) }
            if kids.isEmpty {
                // One process: show its thread groups straight under the app.
                app.children = main.children
                app.canLoadThreads = main.canLoadThreads
                app.pid = main.pid
            } else {
                app.children = [main] + grouped(kids, parentId: app.id)
            }
            app.pids = main.pids + kids.flatMap(\.pids)
            app.cpu = main.cpu + kids.reduce(0) { $0 + $1.cpu }
            app.gpu = main.gpu + kids.reduce(0) { $0 + $1.gpu }
            app.uids = main.uids.union(kids.flatMap(\.uids))
            app.mix = main.mix
            for k in kids { for (q, v) in k.mix { app.mix[q, default: 0] += v } }
        } else {
            let mainsNodes = mainPids.compactMap { procNode($0) }
            let g = grouped(mainsNodes, parentId: app.id)
            // Several copies of the same app: list them straight under it, not in a group of one.
            app.children = g.count == 1 && g[0].kind == .group ? g[0].children : g
            for k in mainsNodes { app.pids += k.pids; app.cpu += k.cpu; app.gpu += k.gpu; app.uids.formUnion(k.uids); for (q, v) in k.mix { app.mix[q, default: 0] += v } }
        }
        app.countLabel = "\(app.pids.count) process\(app.pids.count == 1 ? "" : "es")"
        finish(&app)
        top.append(app)
    }
    for r in rows where parentOf[r.pid] == nil && !placed.contains(r.pid) {
        if let n = procNode(r.pid) { top.append(n) }
    }
    // Anything left (only possible with a parent loop) still shows, at the top level.
    for r in rows where !placed.contains(r.pid) {
        if let n = procNode(r.pid, includeChildProcs: false) { top.append(n) }
    }
    return top.sorted { $0.cpu > $1.cpu }
}

func countPids(_ nodes: [TreeNode]) -> Int {
    nodes.reduce(0) { total, n in
        total + (n.kind == .proc ? 1 : 0) + countPids(n.children)
    } + nodes.filter { $0.kind == .app && $0.pid != nil }.count
}
