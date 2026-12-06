import AppKit
import Darwin
import SwiftUI

// MARK: - Data for one process

/// Live details for one process, read once a second while its inspector is open.
@MainActor
final class InspectorModel: ObservableObject {
    let pid: Int32
    @Published var name = ""
    @Published var path = ""
    @Published var user = ""
    @Published var started = ""
    @Published var rosetta = false
    @Published var exists = true
    @Published var owned = false
    @Published var superShare: Double?
    @Published var watts: Double?
    @Published var energyJ: Double?        // since the process started
    @Published var memoryMB: Double?
    @Published var diskRead: Double?       // bytes per second
    @Published var diskWrite: Double?
    @Published var wakeups: Double?        // idle wake-ups per second
    @Published var ipc: Double?
    @Published var threads: [ThreadGroup] = []
    @Published var files: [(kind: String, name: String)] = []
    @Published var filesNote = ""
    @Published var sampleText = ""
    @Published var sampling = false
    @Published var actionNote = ""

    private struct Prev { var cpu, pcpu, energy, rd, wr, wake, instr, cycles: UInt64; var at: Date }
    private var prev: Prev?
    private var timer: Timer?
    private let nsPerTick: Double

    init(pid: Int32) {
        self.pid = pid
        var tb = mach_timebase_info()
        mach_timebase_info(&tb)
        nsPerTick = Double(tb.numer) / Double(tb.denom)
        loadIdentity()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func stop() { timer?.invalidate(); timer = nil }

    private func loadIdentity() {
        let info = run("/bin/ps", ["-o", "user=,lstart=,comm=", "-p", String(pid)]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !info.isEmpty else { exists = false; return }
        let parts = info.split(separator: " ", maxSplits: 6, omittingEmptySubsequences: true)
        if parts.count >= 7 {
            user = String(parts[0])
            started = parts[1...5].joined(separator: " ")
            path = String(parts[6])
            name = (path as NSString).lastPathComponent
        }
        // Rosetta: the kernel flags translated (Intel) processes.
        var kp = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        if sysctl(&mib, 4, &kp, &size, nil, 0) == 0 { rosetta = (kp.kp_proc.p_flag & 0x0002_0000) != 0 }
    }

    func refresh() {
        guard exists else { return }
        if kill(pid, 0) != 0 && errno == ESRCH { exists = false; stop(); return }
        var ru = rusage_info_v6()
        let r = withUnsafeMutablePointer(to: &ru) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V6, $0) }
        }
        owned = r == 0
        if owned {
            memoryMB = Double(ru.ri_phys_footprint) / 1_048_576
            energyJ = Double(ru.ri_energy_nj) / 1e9
            let now = Prev(cpu: ru.ri_user_time + ru.ri_system_time, pcpu: ru.ri_user_ptime + ru.ri_system_ptime,
                           energy: ru.ri_energy_nj, rd: ru.ri_diskio_bytesread, wr: ru.ri_diskio_byteswritten,
                           wake: ru.ri_pkg_idle_wkups, instr: ru.ri_instructions, cycles: ru.ri_cycles, at: Date())
            if let p = prev, now.cpu >= p.cpu {
                let dt = now.at.timeIntervalSince(p.at)
                let dCPU = Double(now.cpu - p.cpu)
                superShare = dCPU > 0 ? min(1, Double(now.pcpu &- p.pcpu) / dCPU) : superShare
                if dt > 0 {
                    watts = Double(now.energy &- p.energy) / 1e9 / dt
                    diskRead = Double(now.rd &- p.rd) / dt
                    diskWrite = Double(now.wr &- p.wr) / dt
                    wakeups = Double(now.wake &- p.wake) / dt
                }
                let dC = Double(now.cycles &- p.cycles)
                ipc = dC > 0 ? Double(now.instr &- p.instr) / dC : ipc
            }
            prev = now
            threads = ownThreadGroups(pid) ?? threads
        } else {
            threads = psThreadGroups()
        }
    }

    private func psThreadGroups() -> [ThreadGroup] {
        var g: [QoS: ThreadGroup] = [:]
        for line in run("/bin/ps", ["-M", "-o", "pri=,pcpu=", "-p", String(pid)]).split(separator: "\n").dropFirst() {
            let f = line.split(separator: " ", omittingEmptySubsequences: true)
            guard f.count >= 2, let cpu = Double(f[f.count - 1]),
                  let pri = Int(f[f.count - 2].trimmingCharacters(in: CharacterSet(charactersIn: "T"))) else { continue }
            let q = QoS(priority: pri)
            var e = g[q] ?? ThreadGroup(qos: q, count: 0, cpu: 0, names: [])
            e.count += 1; e.cpu += cpu
            g[q] = e
        }
        return g.values.sorted { $0.cpu > $1.cpu }
    }

    func loadFiles() {
        let pid = self.pid
        Task.detached {
            let out = run("/usr/sbin/lsof", ["-n", "-P", "-p", String(pid), "-F", "tn"])
            var items: [(String, String)] = []
            var type = ""
            for line in out.split(separator: "\n") {
                guard let c = line.first else { continue }
                if c == "t" { type = String(line.dropFirst()) }
                if c == "n" { items.append((type, String(line.dropFirst()))) }
            }
            await MainActor.run {
                self.files = items.map { (kind: $0.0, name: $0.1) }
                self.filesNote = items.isEmpty
                    ? "macOS only lists open files for apps you run. This one needs admin rights."
                    : "\(items.filter { !$0.0.hasPrefix("IP") }.count) open files · \(items.filter { $0.0.hasPrefix("IP") }.count) network connections"
            }
        }
    }

    func runSample() {
        guard !sampling else { return }
        sampling = true
        sampleText = ""
        let pid = self.pid
        Task.detached {
            let file = NSTemporaryDirectory() + "coremonitor-sample-\(pid).txt"
            _ = run("/usr/bin/sample", [String(pid), "3", "-mayDie", "-file", file])
            let text = (try? String(contentsOfFile: file, encoding: .utf8)) ?? ""
            try? FileManager.default.removeItem(atPath: file)
            var body = ""
            if let r = text.range(of: "Call graph:") {
                body = text[r.upperBound...].split(separator: "\n", omittingEmptySubsequences: false)
                    .prefix(90).joined(separator: "\n")
            }
            await MainActor.run {
                self.sampling = false
                self.sampleText = body.isEmpty ? "macOS only allows sampling apps you run. This one needs admin rights." : body
            }
        }
    }

    /// Quit asks the app to close the normal way; force quit ends it at once.
    func quit(force: Bool) {
        if !force, let app = NSRunningApplication(processIdentifier: pid), app.terminate() {
            actionNote = "Asked \(name) to quit."
            return
        }
        if kill(pid, force ? SIGKILL : SIGTERM) == 0 {
            actionNote = force ? "Force quit \(name)." : "Asked \(name) to quit."
        } else {
            actionNote = errno == EPERM ? "macOS only lets you quit your own processes. This one needs admin rights." : "Couldn't quit: \(String(cString: strerror(errno)))."
        }
    }
}

// MARK: - Window

struct InspectorView: View {
    @StateObject private var d: InspectorModel
    @EnvironmentObject var m: Monitor
    @Environment(\.colorScheme) private var scheme
    @State private var tab = "Overview"
    @State private var confirming = false

    init(pid: Int32) { _d = StateObject(wrappedValue: InspectorModel(pid: pid)) }
    init(model: InspectorModel, tab: String) { _d = StateObject(wrappedValue: model); _tab = State(initialValue: tab) }

    var body: some View {
        let pal = Palette(scheme)
        VStack(alignment: .leading, spacing: 0) {
            header(pal)
            if confirming { confirmBar(pal) }
            if !d.actionNote.isEmpty {
                Text(d.actionNote).font(.system(size: 12)).foregroundStyle(pal.mute).padding(.horizontal, 18).padding(.vertical, 6)
            }
            HStack(spacing: 4) {
                ForEach(["Overview", "Threads", "Files and ports", "Energy", "Sample"], id: \.self) { t in
                    Button { tab = t; if t == "Files and ports" && d.files.isEmpty { d.loadFiles() } } label: {
                        Text(t).font(.system(size: 13, weight: tab == t ? .semibold : .medium))
                            .foregroundStyle(tab == t ? pal.ink : pal.mute)
                            .padding(.horizontal, 10).padding(.vertical, 8)
                            .overlay(alignment: .bottom) { Rectangle().fill(tab == t ? Palette.perf : .clear).frame(height: 2) }
                    }
                    .buttonStyle(.plain).focusEffectDisabled()
                }
            }
            .padding(.horizontal, 12)
            Divider().overlay(pal.line)
            if RenderMode.snapshot { content(pal) } else { ScrollView { content(pal) } }
        }
        .frame(minWidth: 640, maxWidth: .infinity, minHeight: 520, maxHeight: .infinity, alignment: .top)
        .background(pal.card)
        .foregroundStyle(pal.ink)
        .onDisappear { d.stop() }
    }

    private func content(_ pal: Palette) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            switch tab {
            case "Threads": threadsTab(pal)
            case "Files and ports": filesTab(pal)
            case "Energy": energyTab(pal)
            case "Sample": sampleTab(pal)
            default: overviewTab(pal)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var row: ProcRow? { m.snap.procs.first { $0.pid == d.pid } }

    private func header(_ pal: Palette) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(d.name.isEmpty ? "pid \(d.pid)" : d.name).font(.system(size: 20, weight: .bold))
                Text([ "pid \(d.pid)", d.user.isEmpty ? nil : d.user, d.rosetta ? "Intel (Rosetta)" : "Apple silicon",
                       d.exists ? nil : "not running" ].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 12)).foregroundStyle(pal.mute)
                Text(d.path).font(.system(size: 11)).foregroundStyle(pal.mute).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            }
            Spacer()
            Button("Sample 3 s") { tab = "Sample"; d.runSample() }.buttonStyle(Pill(tint: Palette.eff))
            Button(m.isPinned(name: d.name) ? "Unpin" : "Pin") { m.togglePin(name: d.name) }.buttonStyle(Pill(tint: Palette.perf))
            Button("Quit…") { confirming = true }.buttonStyle(Pill(tint: Color(hex: 0xE5484D))).disabled(!d.exists)
        }
        .padding(18)
    }

    private func confirmBar(_ pal: Palette) -> some View {
        HStack(spacing: 10) {
            Text("Quit \(d.name)? Unsaved work may be lost. Force quit skips the app's own save prompt.")
                .font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Cancel") { confirming = false }.buttonStyle(Pill(tint: pal.mute))
            Button("Quit") { d.quit(force: false); confirming = false }.buttonStyle(Pill(tint: pal.ink))
            Button("Force quit") { d.quit(force: true); confirming = false }.buttonStyle(Pill(tint: Color(hex: 0xE5484D)))
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
        .background(Color(hex: 0xE5484D).opacity(0.1))
    }

    private func stat(_ k: String, _ v: String, _ sub: String, _ pal: Palette) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(k).font(.system(size: 11)).foregroundStyle(pal.mute)
            Text(v).font(.system(size: 18, weight: .bold, design: .rounded)).monospacedDigit()
            Text(sub).font(.system(size: 10.5)).foregroundStyle(pal.mute)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(pal.well, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func rate(_ b: Double?) -> String {
        guard let b else { return "–" }
        if b >= 1_048_576 { return String(format: "%.1f MB/s", b / 1_048_576) }
        if b >= 1024 { return String(format: "%.0f KB/s", b / 1024) }
        return String(format: "%.0f B/s", b)
    }

    @ViewBuilder private func overviewTab(_ pal: Palette) -> some View {
        let measured = d.owned ? "measured" : "needs your own app"
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
            stat("CPU", row.map { String(format: "%.1f%%", $0.cpu) } ?? "–", "of \(m.info.cpuCores * 100)% (\(m.info.cpuCores) cores)", pal)
            stat("Power", d.watts.map { String(format: "%.2f W", $0) } ?? "–", measured, pal)
            stat("Memory", d.memoryMB.map { $0 >= 1024 ? String(format: "%.1f GB", $0 / 1024) : "\(Int($0)) MB" } ?? "–", d.owned ? "footprint" : "needs your own app", pal)
            stat("Threads", "\(d.threads.reduce(0) { $0 + $1.count })", "\(d.threads.filter { $0.cpu > 1 }.reduce(0) { $0 + $1.count }) busy", pal)
            stat("GPU", row.map { String(format: "%.1f%%", $0.gpu) } ?? "–", "of the whole GPU", pal)
            stat("Disk read", rate(d.diskRead), measured, pal)
            stat("Disk write", rate(d.diskWrite), measured, pal)
            stat("IPC", d.ipc.map { String(format: "%.2f", $0) } ?? "–", "instructions per cycle", pal)
        }
        if let share = d.superShare {
            VStack(alignment: .leading, spacing: 5) {
                GeometryReader { g in
                    HStack(spacing: 2) {
                        Rectangle().fill(Palette.perf).frame(width: max(0, (g.size.width - 2) * share))
                        Rectangle().fill(Palette.eff)
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 10)
                HStack {
                    Text("\(m.info.perfName) \(Int((share * 100).rounded()))% of CPU time").foregroundStyle(Palette.perf)
                    Spacer()
                    Text("\(m.info.lowName) \(Int(((1 - share) * 100).rounded()))%").foregroundStyle(Palette.eff)
                }
                .font(.system(size: 12, weight: .semibold))
            }
        }
        if let r = row {
            QoSTag(q: r.dominant)
            Text(r.mixDescription + " " + r.dominant.why).font(.system(size: 13)).foregroundStyle(pal.ink.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
        }
        Text("Started \(d.started)").font(.system(size: 11)).foregroundStyle(pal.mute)
    }

    @ViewBuilder private func threadsTab(_ pal: Palette) -> some View {
        Text(d.owned ? "Read from the kernel, with the names the app gave its threads." : "From ps: QoS and CPU only, since macOS hides thread names for processes you don't own.")
            .font(.system(size: 12)).foregroundStyle(pal.mute)
        ForEach(d.threads, id: \.qos) { g in
            HStack(spacing: 12) {
                QoSTag(q: g.qos).frame(width: 130, alignment: .leading)
                Text(g.names.isEmpty ? "Unnamed" : g.names.prefix(4).joined(separator: ", ") + (g.names.count > 4 ? " +\(g.names.count - 4)" : ""))
                    .font(.system(size: 12.5)).lineLimit(2)
                Spacer()
                Text("\(g.count) thread\(g.count == 1 ? "" : "s")").font(.system(size: 12)).foregroundStyle(pal.mute)
                Text(String(format: "%.1f%%", g.cpu)).font(.system(size: 12.5, weight: .semibold)).monospacedDigit().frame(width: 64, alignment: .trailing)
            }
            .padding(.vertical, 5)
            Divider().overlay(pal.line)
        }
    }

    @ViewBuilder private func filesTab(_ pal: Palette) -> some View {
        HStack {
            Text(d.filesNote.isEmpty ? "Reading…" : d.filesNote).font(.system(size: 12)).foregroundStyle(pal.mute)
            Spacer()
            Button("Refresh") { d.loadFiles() }.buttonStyle(Pill(tint: pal.mute))
        }
        let sorted = d.files.sorted { a, b in a.kind.hasPrefix("IP") != b.kind.hasPrefix("IP") ? a.kind.hasPrefix("IP") : a.name < b.name }
        ForEach(Array(sorted.prefix(300).enumerated()), id: \.offset) { _, f in
            HStack(alignment: .top, spacing: 12) {
                Text(f.kind.hasPrefix("IP") ? "Network" : f.kind == "DIR" ? "Folder" : f.kind == "REG" ? "File" : f.kind)
                    .font(.system(size: 11)).foregroundStyle(f.kind.hasPrefix("IP") ? Palette.eff : pal.mute).frame(width: 64, alignment: .leading)
                Text(f.name).font(.system(size: 11.5, design: .monospaced)).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            }
        }
    }

    @ViewBuilder private func energyTab(_ pal: Palette) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
            stat("Power now", d.watts.map { String(format: "%.2f W", $0) } ?? "–", d.owned ? "measured" : "needs your own app", pal)
            stat("Since it started", d.energyJ.map { $0 >= 3600 ? String(format: "%.1f Wh", $0 / 3600) : String(format: "%.0f J", $0) } ?? "–", "total energy", pal)
            stat("Idle wake-ups", d.wakeups.map { String(format: "%.0f /s", $0) } ?? "–", "times it woke the chip", pal)
        }
        let holds = m.snap.awake.filter { $0.pid == d.pid }
        if holds.isEmpty {
            Text("Not holding the Mac awake.").font(.system(size: 13))
        } else {
            ForEach(holds) { h in
                Text("Holding the Mac awake: \(h.kinds.joined(separator: ", "))" + (h.reasons.isEmpty ? "" : " (\(h.reasons.joined(separator: ", ")))"))
                    .font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            }
        }
        Text("Activity Monitor's Energy Impact is a relative score. These are the kernel's own energy counters, in watts and joules.")
            .font(.system(size: 11)).foregroundStyle(pal.mute).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func sampleTab(_ pal: Palette) -> some View {
        HStack {
            Text(d.sampling ? "Sampling for 3 seconds…" : "Where the threads spend their time, from macOS's sample tool.")
                .font(.system(size: 12)).foregroundStyle(pal.mute)
            Spacer()
            Button(d.sampling ? "Sampling…" : "Sample 3 s") { d.runSample() }.buttonStyle(Pill(tint: Palette.eff)).disabled(d.sampling)
        }
        if !d.sampleText.isEmpty {
            Text(d.sampleText).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(pal.well, in: RoundedRectangle(cornerRadius: 10))
        }
    }
}
