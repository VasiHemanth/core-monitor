import Foundation

/// `CoreMonitor --selftest [seconds]`: prints one line per tick so readings can be checked from a terminal.
enum SelfTest {
    static func run(seconds: Int) {
        let s = Sampler()
        let i = s.info
        print("product=\(i.product) os=\(i.os) gpuCores=\(i.gpuCores ?? -1) L2 S=\(i.pL2MB ?? -1)MB E=\(i.eL2MB ?? -1)MB fanless=\(i.isFanless)")
        let env = ProcessInfo.processInfo.environment
        if let pin = env["PIN"] { s.setWatch(pins: [pin], extra: [], expanded: Set((env["EXPAND"] ?? "").split(separator: ",").map(String.init))) }
        print("chip=\(i.chip) perf=\(i.nPerf) eff=\(i.nEff) mem=\(i.memGB)GB eMax=\(i.eMaxMHz ?? 0) pMax=\(i.pMaxMHz ?? 0)")
        for _ in 0..<seconds {
            Thread.sleep(forTimeInterval: 1)
            let t = s.tick()
            let e = t.loads.prefix(i.nEff), p = t.loads.dropFirst(i.nEff)
            func avg<C: Collection>(_ c: C) -> Int where C.Element == Double { c.isEmpty ? 0 : Int((c.reduce(0, +) / Double(c.count)).rounded()) }
            let mhz = t.coreMHz.map { $0.map { String(Int($0)) } ?? "-" }.joined(separator: " ")
            print("E load \(avg(e))% @ \(Int(t.eMHz ?? 0)) MHz | S load \(avg(p))% @ \(Int(t.pMHz ?? 0)) MHz | cores MHz [\(mhz)] | gpu util \(t.gpuUtil.map { Int($0) } ?? -1)% active \(t.gpuActive.map { Int($0) } ?? -1)% @ \(Int(t.gpuMHz ?? 0)) MHz (max \(Int(i.gpuMaxMHz ?? 0)))")
            print("   thermal=\(t.thermal.label) chip max=\(t.temps.chipMax.map { String(format: "%.1f", $0) } ?? "-")C avg=\(t.temps.chipAvg.map { String(format: "%.1f", $0) } ?? "-")C (\(t.temps.chipSensors) sensors) ssd=\(t.temps.ssd.map { String(format: "%.1f", $0) } ?? "-")C battery=\(t.temps.battery.map { String(format: "%.1f", $0) } ?? "-")C")
            for f in t.focus {
                print("   PIN \(f.key) [\(f.measuredPids)/\(f.pids) measured]: pids=\(f.pids) cpu=\(Int(f.cpu))% super=\(f.superShare.map { Int($0 * 100) } ?? -1)% watts=\(f.watts.map { String(format: "%.2f", $0) } ?? "-") J=\(String(format: "%.1f", f.energyJ)) mem=\(Int(f.memoryMB ?? -1))MB threads=\(f.threads ?? -1) ipc=\(f.ipc.map { String(format: "%.2f", $0) } ?? "-") measured=\(f.measured)")
            }
            func all(_ n: [TreeNode]) -> [TreeNode] { n.flatMap { [$0] + all($0.children) } }
            let placed = all(t.tree).compactMap { $0.kind == .proc || ($0.kind == .app && $0.pid != nil && !$0.children.contains { $0.kind == .proc && $0.pid == $0.pid }) ? $0.pid : nil }
            print("   tree: \(t.tree.count) roots, \(Set(placed).count) unique pids placed, \(placed.count) placements, ps rows \(t.procs.count)")
            if let want = env["TREE"] {
                func dump(_ n: TreeNode, _ d: Int) {
                    guard d < 4 else { return }
                    print("   " + String(repeating: "  ", count: d) + "[\(n.kind)] \(n.name) \(n.countLabel) cpu=\(String(format: "%.1f", n.cpu)) qos=\(n.dominant.label) split=\(n.superShare.map { String(Int($0 * 100)) } ?? "-") \(n.note)")
                    for c in n.children.prefix(6) { dump(c, d + 1) }
                }
                for n in t.tree where want.split(separator: ",").contains(where: { n.name == $0 }) { dump(n, 0) }
            }
            for r in t.procs.prefix(4) { print("   \(r.pid) \(r.name) \(r.cpu)% \(r.dominant.label)\(r.isMixed ? " +mix" : "")") }
        }
    }
}
