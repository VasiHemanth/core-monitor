import Charts
import SwiftUI

// MARK: - GPU popover

struct GPUPopover: View {
    @EnvironmentObject var m: Monitor
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let pal = Palette(scheme)
        let top = m.snap.procs.filter { $0.gpu >= 0.1 }.sorted { $0.gpu > $1.gpu }.prefix(6)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("GPU").font(.system(size: 15, weight: .semibold))
                Text([m.info.gpuCores.map { "\($0) cores" }, m.snap.gpuMHz.map { ghz($0) }].compactMap { $0 }.joined(separator: " · ")).font(.system(size: 12)).foregroundStyle(pal.mute)
                Spacer()
                Text(m.snap.gpuUtil.map { "\(Int($0))%" } ?? "–").font(.system(size: 26, weight: .bold, design: .rounded)).monospacedDigit()
            }
            Chart(m.histG) { p in
                AreaMark(x: .value("t", p.id), y: .value("GPU", p.load)).foregroundStyle(Palette.gpu.opacity(0.25))
                LineMark(x: .value("t", p.id), y: .value("GPU", p.load)).foregroundStyle(Palette.gpu)
            }
            .chartYScale(domain: 0...100)
            .chartXScale(domain: max(0, (m.histG.last?.id ?? 0) - 59)...max(60, (m.histG.last?.id ?? 0)))
            .chartXAxis(.hidden)
            .chartYAxis { AxisMarks(values: [0, 50, 100]) { _ in AxisGridLine().foregroundStyle(pal.line) } }
            .frame(height: 70)
            Text("Last 60 s, share of time the GPU was busy. Apps share the GPU at the same time, so their shares can add up to more than the total.")
                .font(.system(size: 11)).foregroundStyle(pal.mute).fixedSize(horizontal: false, vertical: true)
            Divider()
            Text(top.isEmpty ? "No app is using the GPU right now." : "Using the GPU").font(.system(size: 12, weight: .semibold))
            ForEach(Array(top)) { r in
                HStack {
                    Text(r.name).font(.system(size: 12)).lineLimit(1)
                    Spacer()
                    Text(String(format: "%.1f%%", r.gpu)).font(.system(size: 12, weight: .semibold)).monospacedDigit()
                }
            }
            if m.info.chip.contains("M5") {
                Text("Every GPU core on M5 chips has its own Neural Accelerator for AI work, so ML apps can show up here too.")
                    .font(.system(size: 11)).foregroundStyle(pal.mute).fixedSize(horizontal: false, vertical: true)
            }
            Button("Open chip view") { openWindow(id: "chip"); NSApp.activate(ignoringOtherApps: true) }
                .buttonStyle(Pill(tint: pal.ink))
        }
        .padding(16)
        .frame(width: 300)
    }
}

// MARK: - Chip window

/// One block of the stylized floor plan.
enum ChipBlock: Hashable {
    case level(Int), gpu, neural, cache, memory, media, io
}

struct ChipWindow: View {
    @EnvironmentObject var m: Monitor
    @Environment(\.colorScheme) private var scheme
    @State private var mode = ProcessInfo.processInfo.environment["CHIP"] == "3d" ? "3d" : "plan"
    @State private var selected: ChipBlock? = .level(0)
    @State private var preview = ProcessInfo.processInfo.environment["CHIPSIM"] ?? ""   // a catalog chip name, or "" for this Mac
    @State private var highlight = ProcessInfo.processInfo.environment["CHIPPIN"] ?? ""   // a pin key, or "" for the whole Mac
    @State private var tiltX = 52.0
    @State private var tiltZ = -28.0
    @State private var explode = 46.0
    @State private var dragStart: CGSize?

    var body: some View {
        let pal = Palette(scheme)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Chip view").font(.system(size: 24, weight: .bold, design: .rounded))
                    Text(previewSpec.map { "Preview of \($0.name) with simulated load · this Mac is an \(m.info.chip)" } ?? "\(m.info.chip) · \(m.info.product)")
                        .font(.system(size: 12)).foregroundStyle(previewSpec == nil ? pal.mute : Color(hex: 0xF2C14E))
                }
                Spacer()
                Picker("Chip", selection: $preview) {
                    Text("This Mac").tag("")
                    ForEach(ChipCatalog.all.map(\.name), id: \.self) { Text("Preview \($0.replacingOccurrences(of: "Apple ", with: ""))").tag($0) }
                }
                .frame(width: 200)
                Picker("Show", selection: $highlight) {
                    Text("Whole Mac").tag("")
                    ForEach(m.snap.focus.filter(\.running)) { f in Text("Pinned: \(f.title)").tag(f.key) }
                }
                .frame(width: 220)
                Picker("View", selection: $mode) {
                    Text("Floor plan").tag("plan")
                    Text("3D").tag("3d")
                }
                .pickerStyle(.segmented)
                .frame(width: 160)
                .labelsHidden()
            }
            HStack(alignment: .top, spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 16, style: .continuous).fill(pal.well.opacity(0.5))
                    if mode == "3d" { exploded(pal) } else { packageView(values).padding(18) }
                }
                .overlay(alignment: .bottomLeading) { if mode == "3d" { controls3D(pal) } }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                side(pal).frame(width: 300)
            }
        }
        .padding(20)
        .frame(minWidth: 980, minHeight: 640)
        .background(pal.base)
        .foregroundStyle(pal.ink)
        .onChange(of: m.snap.focus.map(\.key)) { _, keys in if !highlight.isEmpty && !keys.contains(highlight) { highlight = "" } }
    }

    private var focus: FocusStats? { highlight.isEmpty ? nil : m.snap.focus.first { $0.key == highlight } }

    private var previewSpec: ChipSpec? { preview.isEmpty ? nil : ChipCatalog.spec(for: preview) }

    /// What each block shows: live readings for the whole Mac, one pinned app's
    /// share, or simulated load when previewing another chip.
    private var values: DieValues {
        if let s = previewSpec {
            let info = ChipCatalog.previewInfo(s)
            var v = DieValues(info: info, spec: s)
            let t = Double(m.histLevels.first?.last?.id ?? 0)
            v.loads = info.levels.map { l in (0..<l.cores).map { c in max(0, min(100, 55 + 40 * sin(t / 3 + Double(c) * 0.9 + Double(l.index) * 2))) } }
            v.mhz = info.levels.map { l in Array(repeating: nil, count: l.cores) }
            v.gpu = 45 + 35 * sin(t / 4)
            v.gpuActive = min(100, v.gpu + 12)
            v.simulated = true
            return v
        }
        var v = DieValues(info: m.info, spec: ChipCatalog.spec(for: m.info.chip))
        if let f = focus {
            let share = f.superShare ?? 0
            let rest = max(1, m.info.levels.dropFirst().reduce(0) { $0 + $1.cores })
            v.loads = m.info.levels.map { l in
                let per = l.index == 0 ? f.cpu * share / Double(max(1, l.cores)) : f.cpu * (1 - share) / Double(rest)
                return Array(repeating: min(100, per), count: l.cores)
            }
            v.mhz = m.info.levels.map { Array(repeating: nil, count: $0.cores) }
            v.gpu = min(100, f.gpu)
            v.spotlight = f.title
        } else {
            v.loads = m.info.levels.map { l in l.cpuIDs.map { $0 < m.snap.loads.count ? m.snap.loads[$0] : 0 } }
            v.mhz = m.info.levels.map { l in l.cpuIDs.map { $0 < m.snap.coreMHz.count ? m.snap.coreMHz[$0] : nil } }
            v.gpu = m.snap.gpuUtil ?? 0
        }
        v.gpuMHz = m.snap.gpuMHz
        v.gpuMaxMHz = m.info.gpuMaxMHz
        v.gpuActive = m.snap.gpuActive
        if let top = m.snap.procs.filter({ $0.gpu >= 0.5 }).max(by: { $0.gpu < $1.gpu }) { v.gpuTop = (top.name, top.gpu) }
        return v
    }

    /// One package, or two joined by UltraFusion for Ultra chips.
    @ViewBuilder private func packageView(_ v: DieValues) -> some View {
        let packages = v.spec?.packages ?? 1
        if packages > 1 {
            VStack(spacing: 0) {
                DieView(values: v.half(0, of: packages), selected: $selected, dense: true)
                HStack(spacing: 5) {
                    ForEach(0..<14, id: \.self) { _ in Rectangle().fill(Palette.memory.opacity(0.6)).frame(width: 3, height: 10) }
                    Text("UltraFusion · \(v.spec?.dies ?? 2) dies").font(.system(size: 9, weight: .semibold)).foregroundStyle(Color(hex: 0xD9C7F5))
                        .padding(.horizontal, 6)
                    ForEach(0..<14, id: \.self) { _ in Rectangle().fill(Palette.memory.opacity(0.6)).frame(width: 3, height: 10) }
                }
                .frame(height: 20)
                DieView(values: v.half(1, of: packages), selected: $selected, dense: true)
            }
        } else {
            DieView(values: v, selected: $selected)
        }
    }

    private func exploded(_ pal: Palette) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14).fill(Color.black.opacity(0.35)).frame(width: 560, height: 400)
                .offset(y: explode * 1.6).blur(radius: 6)
            RoundedRectangle(cornerRadius: 12).fill(Color(hex: 0x23272F)).frame(width: 560, height: 400)
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color(hex: 0x3A404C)))
                .offset(y: explode)
            DieView(values: values.half(0, of: values.spec?.packages ?? 1), selected: $selected, compact: true)
                .frame(width: 520, height: 360)
            DieView(values: values.half(0, of: values.spec?.packages ?? 1), selected: .constant(nil), compact: true, glowOnly: true)
                .frame(width: 520, height: 360)
                .offset(y: -explode)
                .allowsHitTesting(false)
        }
        .rotation3DEffect(.degrees(tiltX), axis: (x: 1, y: 0, z: 0), perspective: 0.45)
        .rotationEffect(.degrees(tiltZ))
        .scaleEffect(0.86)
        .gesture(DragGesture()
            .onChanged { g in
                let start = dragStart ?? CGSize(width: tiltZ, height: tiltX)
                dragStart = start
                tiltZ = start.width + g.translation.width / 4
                tiltX = min(75, max(0, start.height - g.translation.height / 4))
            }
            .onEnded { _ in dragStart = nil })
    }

    private func controls3D(_ pal: Palette) -> some View {
            HStack(spacing: 10) {
                Text("Layers").font(.system(size: 11)).foregroundStyle(pal.mute)
                Slider(value: $explode, in: 0...90).frame(width: 140)
                Button("Reset") { withAnimation(.easeInOut(duration: 0.5)) { tiltX = 52; tiltZ = -28; explode = 46 } }
                    .buttonStyle(Pill(tint: pal.mute))
                Text("Drag to rotate").font(.system(size: 11)).foregroundStyle(pal.mute)
            }
            .padding(14)
    }

    // MARK: Side panel

    @ViewBuilder private func side(_ pal: Palette) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Card {
                VStack(alignment: .leading, spacing: 8) {
                    if previewSpec != nil {
                        Text("Preview, simulated load").font(.system(size: 14, weight: .semibold))
                        Text("Layout and counts from Apple's published specs. Loads are made up to show how the plan behaves.")
                            .font(.system(size: 11)).foregroundStyle(pal.mute).fixedSize(horizontal: false, vertical: true)
                    } else if let f = focus {
                        Text("Showing \(f.title)").font(.system(size: 14, weight: .semibold))
                        Text("Its measured CPU time per core type, spread evenly over those cores, and its GPU share. macOS doesn't say which exact core a thread ran on.")
                            .font(.system(size: 11)).foregroundStyle(pal.mute).fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("Whole Mac, live").font(.system(size: 14, weight: .semibold))
                    }
                    HStack(spacing: 0) {
                        ForEach(values.info.levels, id: \.index) { l in
                            stat(l.name, "\(Int(avg(values.loads[l.index])))%", Palette.level(l), pal)
                        }
                        stat("GPU", "\(Int(values.gpu))%", Palette.gpu, pal)
                    }
                }
            }
            if previewSpec == nil, m.snap.temps.chipMax != nil {
                Card {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("Die temperature").font(.system(size: 13, weight: .semibold))
                            Spacer()
                            Text(celsius(m.snap.temps.chipMax)).font(.system(size: 18, weight: .bold, design: .rounded))
                                .foregroundStyle(heat(m.snap.temps.chipMax ?? 0))
                        }
                        Text("Hottest of \(m.snap.temps.chipSensors) on-die sensors, average \(celsius(m.snap.temps.chipAvg)). macOS doesn't say where on the die each sensor sits, so the plan isn't heat-mapped.")
                            .font(.system(size: 10.5)).foregroundStyle(pal.mute).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if let b = selected { blockCard(b, pal) }
            Card {
                VStack(alignment: .leading, spacing: 4) {
                    Text(previewSpec == nil ? "\(m.info.memGB) GB unified memory" : "Unified memory").font(.system(size: 13, weight: .semibold))
                    Text(bandwidthLine).font(.system(size: 11)).foregroundStyle(pal.mute).fixedSize(horizontal: false, vertical: true)
                }
            }
            Card {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(values.info.levels, id: \.index) { l in legend(Palette.level(l), "\(l.name) cores", pal) }
                    legend(Palette.gpu, "GPU cores", pal)
                    legend(Palette.neural, "Neural Engine", pal)
                    legend(Palette.memory, "Unified memory", pal)
                    Text("Shapes follow Apple's die schematics: tall blocks are the fastest cores, small wide blocks are efficiency cores, medium squares are a middle Performance tier. Each group of cores has its own L2 strip.")
                        .font(.system(size: 10.5)).foregroundStyle(pal.mute).fixedSize(horizontal: false, vertical: true)
                    Text("Stylized and original: built from this Mac's detected layout. Placement is illustrative; counts are real.")
                        .font(.system(size: 10.5)).foregroundStyle(pal.mute).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
    }

    /// Apple's published peak bandwidth; macOS gives apps no live reading.
    private var bandwidthLine: String {
        let s = values.spec
        let parts = [s.map { "Up to \($0.bandwidth) (Apple's spec)." }, s?.slcMB.map { "\($0) MB system level cache." },
                     s.map { $0.dies > 1 ? "\($0.dies) dies." : "One die." }]
        return parts.compactMap { $0 }.joined(separator: " ") + " Packets on the wiring show activity from the load, not measured bandwidth."
    }

    private func avg(_ a: [Double]) -> Double { a.isEmpty ? 0 : a.reduce(0, +) / Double(a.count) }

    private func stat(_ k: String, _ v: String, _ c: Color, _ pal: Palette) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(k).font(.system(size: 10.5)).foregroundStyle(c)
            Text(v).font(.system(size: 20, weight: .bold, design: .rounded)).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func legend(_ c: Color, _ t: String, _ pal: Palette) -> some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 10, height: 10)
            Text(t).font(.system(size: 12))
        }
    }

    private func blockCard(_ b: ChipBlock, _ pal: Palette) -> some View {
        let i = values.info
        let (title, reading, text): (String, String, String) = {
            switch b {
            case .level(let k):
                let levels = values.info.levels
                guard levels.indices.contains(k) else { return ("", "", "") }
                let l = levels[k]
                let last = k == levels.count - 1
                let what: String
                if k == 0 {
                    what = "The fastest cores. macOS sends user-interactive and user-initiated work here first."
                } else if l.isEfficiency {
                    what = "Small cores that do the most work per watt. Background QoS work runs only here, even when the faster cores are idle."
                } else if last {
                    what = "This chip has no efficiency cores. These are its second tier, so background work and overflow run here."
                } else {
                    what = "A middle tier between the fastest cores and the efficiency cores, for work that needs speed but not peak clocks."
                }
                let clocks = previewSpec == nil ? m.mhz(level: k).map { " · \(ghz($0))" } ?? "" : ""
                return ("\(l.cores) \(l.name) cores", "\(Int(avg(values.loads[k])))% busy" + clocks,
                        what + (l.clusters > 1 ? " In \(l.clusters) groups" + (l.l2MB.map { ", \($0) MB of L2 each" } ?? "") + "." : (l.l2MB.map { " \($0) MB of L2 shared." } ?? "")))
            case .gpu:
                return ("\(values.info.gpuCores.map(String.init) ?? "") GPU cores", "\(Int(values.gpu))% busy" + (values.gpuMHz.map { " · \(ghz($0))" } ?? "") + " (whole GPU)",
                        "Graphics, video effects and Metal compute. " + (values.spec?.gpuNeuralAccelerators == true ? "Each core has a Neural Accelerator for AI work. " : "") + "macOS reports one busy figure for the whole GPU, so every core shows the same level.")
            case .neural:
                return ("Neural Engine" + (values.spec.map { " · \($0.neuralCores) cores" } ?? ""), "No live reading", "Runs Core ML models, such as dictation and photo analysis. macOS gives apps no usage reading for it, so it stays unlit.")
            case .cache:
                return ("System level cache", "Shared", "A cache in front of unified memory, shared by the CPU, GPU and Neural Engine. Apple doesn't publish its size.")
            case .memory:
                return ("\(i.memGB) GB unified memory", "Shared by every block", "The CPU, GPU and Neural Engine read the same memory directly, so nothing is copied between them.")
            case .media:
                return ("Media engines", "No live reading", "Hardware video encode and decode, including ProRes. Exporting video here is fast and nearly free on battery.")
            case .io:
                return ("Thunderbolt and storage", "No live reading", "Thunderbolt controllers and the SSD controller.")
            }
        }()
        return Card {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.system(size: 15, weight: .semibold))
                Text(reading).font(.system(size: 12, weight: .medium)).foregroundStyle(pal.mute)
                Text(text).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Floor plan

struct DieValues {
    let info: ChipInfo
    let spec: ChipSpec?
    var loads: [[Double]] = []      // per core level, fastest first
    var mhz: [[Double?]] = []
    var gpu = 0.0
    var gpuMHz: Double?
    var gpuMaxMHz: Double?
    var gpuActive: Double?
    var gpuTop: (name: String, pct: Double)?
    var spotlight: String?
    var simulated = false
    var gpuCores: Int { max(1, (info.gpuCores ?? spec?.gpuCores ?? 10) / max(1, part.of)) }
    var part = (index: 0, of: 1)

    var allLoads: [Double] { loads.flatMap { $0 } }

    /// One of the packages of an Ultra chip: half the cores of each level and half the GPU.
    func half(_ k: Int, of n: Int) -> DieValues {
        guard n > 1 else { return self }
        var v = self
        v.part = (k, n)
        func slice<T>(_ a: [T]) -> [T] { let per = a.count / n; return Array(a.dropFirst(k * per).prefix(per)) }
        v.loads = loads.map(slice)
        v.mhz = mhz.map(slice)
        return v
    }
}

/// A stylized die, generated from the detected layout: one die when the second
/// cluster is efficiency cores (M5), a CPU die beside a GPU die otherwise (M5 Pro, Max).
struct DieView: View {
    let values: DieValues
    @Binding var selected: ChipBlock?
    var compact = false
    var glowOnly = false
    var dense = false          // half-height packages of an Ultra: no per-core text
    @Environment(\.colorScheme) private var scheme

    private var i: ChipInfo { values.info }
    private var keyPrefix: String { values.part.of > 1 ? "p\(values.part.index)-" : "" }
    private var twoDies: Bool { values.spec?.split ?? (i.levels.count == 2 && !(i.levels.last?.isEfficiency ?? true)) }
    private var levels: [CoreLevel] { i.levels }

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            if twoDies {
                HStack(spacing: w * 0.02) {
                    die { cpuSide(w: w * 0.44, h: h) }.frame(width: w * 0.44)
                    VStack(spacing: 6) { ForEach(0..<6, id: \.self) { _ in Capsule().fill(Palette.memory.opacity(glowOnly ? 0 : 0.5)).frame(width: 3, height: 14) } }
                    die { gpuSide(w: w * 0.5, h: h, withMemory: true) }
                }
            } else {
                die {
                    VStack(spacing: 6) {
                        memoryStrip(top: true)
                        HStack(spacing: 22) {
                            cpuSide(w: w * 0.41, h: h * 0.86).frame(width: w * 0.41)
                            gpuSide(w: w * 0.5, h: h * 0.86, withMemory: false)
                        }
                        .padding(.vertical, 8)
                        memoryStrip(top: false)
                    }
                }
            }
        }
        .overlayPreferenceValue(BlockAnchors.self) { anchors in
            if !glowOnly && !compact {
                GeometryReader { p in
                    RouteLayer(frames: Dictionary(uniqueKeysWithValues: anchors.filter { $0.key.hasPrefix(keyPrefix) || keyPrefix.isEmpty }
                        .map { (String($0.key.dropFirst(keyPrefix.count)), p[$0.value]) }), values: values)
                }
                .allowsHitTesting(false)
            }
        }
        .animation(.easeOut(duration: 0.5), value: values.allLoads)
        .animation(.easeOut(duration: 0.5), value: values.gpu)
    }

    @ViewBuilder private func die<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        c()
            .padding(10)
            .background {
                if !glowOnly {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10).fill(Color(hex: 0x12151A))
                        Canvas { ctx, size in
                            var p = Path()
                            stride(from: 0, through: size.width, by: 16).forEach { x in p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: size.height)) }
                            stride(from: 0, through: size.height, by: 16).forEach { y in p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y)) }
                            ctx.stroke(p, with: .color(Color.white.opacity(0.03)), lineWidth: 0.5)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(glowOnly ? Color.clear : Color(hex: 0x3A404C), lineWidth: 1))
    }

    /// Eight memory controllers along a die edge, wired to the bus by the route layer.
    private func memoryStrip(top: Bool) -> some View {
        let all = values.allLoads
        let activity = min(1, (values.gpu + all.reduce(0, +) / Double(max(1, all.count))) / 140)
        return HStack(spacing: 4) {
            ForEach(0..<8, id: \.self) { k in
                ZStack {
                    RoundedRectangle(cornerRadius: 3).fill(Palette.memory.opacity(glowOnly ? 0 : 0.18 + 0.45 * activity))
                    RoundedRectangle(cornerRadius: 3).strokeBorder(Palette.memory.opacity(glowOnly ? 0 : 0.6), lineWidth: 0.8)
                    if !glowOnly && !compact {
                        Text("MC \(top ? k + 1 : k + 9)").font(.system(size: 8, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color(hex: 0xD9C7F5))
                    }
                }
                .frame(height: compact ? 7 : 16)
            }
        }
        .anchorPreference(key: BlockAnchors.self, value: .bounds) { [keyPrefix + (top ? "memTop" : "memBot"): $0] }
        .onTapGesture { selected = .memory }
    }

    private func cpuSide(w: CGFloat, h: CGFloat) -> some View {
        let restShare = (twoDies ? 0.34 : levels.count > 2 ? 0.42 : 0.3) / Double(max(1, levels.count - 1))
        return VStack(alignment: .leading, spacing: 8) {
            if !glowOnly && !dense {
                Text(i.chip.replacingOccurrences(of: "Apple ", with: ""))
                    .font(.system(size: compact || dense ? 15 : 22, weight: .heavy, design: .rounded))
                    .foregroundStyle(Color(hex: 0xECEEF2))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(Color(hex: 0x1B1F26), in: RoundedRectangle(cornerRadius: 6))
            }
            ForEach(levels, id: \.index) { l in
                let loads = l.index < values.loads.count ? values.loads[l.index] : []
                let mhz = l.index < values.mhz.count ? values.mhz[l.index] : []
                block(.level(l.index), caption: (dense && l.index == 0 ? "\(i.chip.replacingOccurrences(of: "Apple ", with: "")) · package \(values.part.index + 1) · " : "") + "\(l.name) · \(loads.count) cores" + (l.l2MB.map { " · \($0) MB L2" } ?? "") + avgClock(mhz)) {
                    levelCores(l, loads, mhz)
                }
                .frame(height: h * (dense ? (l.index == 0 ? 0.36 : 0.26 / Double(max(1, levels.count - 1))) : (l.index == 0 ? (twoDies ? 0.24 : (levels.count > 2 ? 0.22 : 0.38)) : restShare)))
            }
            HStack(spacing: 8) {
                block(.neural, caption: "Neural Engine" + (values.spec.map { " · \($0.neuralCores / max(1, values.part.of)) cores" } ?? "")) {
                    let units = max(1, (values.spec?.neuralUnits ?? 1) / max(1, values.part.of))
                    HStack(spacing: 6) {
                        ForEach(0..<units, id: \.self) { _ in
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 8), spacing: 2) {
                                ForEach(0..<16, id: \.self) { _ in
                                    RoundedRectangle(cornerRadius: 1.5).fill(Palette.neural.opacity(glowOnly ? 0 : 0.35)).frame(height: compact || dense ? 6 : (units > 1 ? 10 : 14))
                                }
                            }
                        }
                    }
                }
                if twoDies {
                    block(.cache, caption: "Cache") { stripes(Color(hex: 0x8C93A1)) }.frame(width: w * 0.28)
                }
            }
            if twoDies { block(.io) { label("Thunderbolt · SSD") }.frame(height: 26) }
        }
    }

    /// How a core type is drawn, following Apple's die schematics: the fastest
    /// tier as tall narrow blocks, efficiency cores as small wide blocks, and a
    /// middle tier (M5 Pro, Max, M6) as medium squares.
    enum CoreShape { case tall, medium, small }

    private func shape(_ l: CoreLevel) -> CoreShape {
        l.index == 0 ? .tall : l.isEfficiency ? .small : .medium
    }

    /// Columns per row, like Apple's layouts: 4 Super on M5, 2 rows of 5 on M4 Pro, 3 rows of 4 on M4 Max.
    private func columns(_ shape: CoreShape, _ n: Int) -> Int {
        switch shape {
        case .tall:
            if n <= 6 { return max(1, n) }
            return [5, 4, 6, 3].first { n % $0 == 0 } ?? 4
        case .medium: return min(n, [4, 3, 6].first { n % $0 == 0 } ?? 3)
        case .small: return min(n, 2)
        }
    }

    /// A level's cores. When clusters fill whole rows, each cluster gets an
    /// outline and its own L2 strip.
    private func levelCores(_ l: CoreLevel, _ loads: [Double], _ mhz: [Double?]) -> some View {
        let sh = shape(l)
        let hue = Palette.level(l)
        let clusters = max(1, min(l.clusters / max(1, values.part.of), loads.count))
        let per = max(1, Int((Double(loads.count) / Double(clusters)).rounded(.up)))
        let cols = columns(sh, sh == .small ? per : loads.count <= 6 ? loads.count : per)
        let byCluster = per % cols == 0 || clusters == 1
        let groups: [[Int]] = byCluster
            ? (0..<clusters).map { c in Array((c * per)..<min(loads.count, (c + 1) * per)) }
            : [Array(0..<loads.count)]
        let stackClusters = sh == .tall && groups.count > 1
        return Group {
            if stackClusters {
                VStack(spacing: 6) { ForEach(Array(groups.enumerated()), id: \.offset) { _, g in clusterView(l, g, loads, mhz, cols, sh, hue, outlined: true) } }
            } else {
                HStack(alignment: .top, spacing: 8) { ForEach(Array(groups.enumerated()), id: \.offset) { _, g in clusterView(l, g, loads, mhz, cols, sh, hue, outlined: groups.count > 1) } }
            }
        }
    }

    private func clusterView(_ l: CoreLevel, _ idx: [Int], _ loads: [Double], _ mhz: [Double?], _ cols: Int,
                             _ sh: CoreShape, _ hue: Color, outlined: Bool) -> some View {
        let rows = Int((Double(idx.count) / Double(cols)).rounded(.up))
        return VStack(spacing: 3) {
            VStack(spacing: sh == .small ? 3 : 4) {
                ForEach(0..<rows, id: \.self) { r in
                    HStack(spacing: sh == .small ? 3 : 4) {
                        ForEach(0..<cols, id: \.self) { k in
                            let n = r * cols + k
                            if n < idx.count {
                                let i = idx[n]
                                core(loads[i], i < mhz.count ? mhz[i] : nil, hue, shape: sh)
                            } else { Color.clear }
                        }
                    }
                }
            }
            if !glowOnly, let l2 = l.l2MB {
                HStack(spacing: 4) {
                    HStack(spacing: 1.5) { ForEach(0..<18, id: \.self) { _ in Rectangle().fill(hue.opacity(0.22)) } }
                    if !compact && !dense { Text("\(l2) MB L2").font(.system(size: 8, weight: .semibold, design: .monospaced)).foregroundStyle(hue.opacity(0.9)).fixedSize() }
                }
                .frame(height: compact || dense ? 3 : 7)
            }
        }
        .padding(outlined ? 3 : 0)
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(outlined && !glowOnly ? hue.opacity(0.28) : .clear, lineWidth: 1))
    }

    private func gpuSide(w: CGFloat, h: CGFloat, withMemory: Bool) -> some View {
        let n = values.gpuCores
        let cols = n <= 12 ? (n % 6 == 0 ? 6 : 5) : n <= 20 ? (n == 19 ? 5 : 5) : n <= 32 ? 8 : 10
        return VStack(spacing: 8) {
            if withMemory { memoryStrip(top: true) }
            block(.gpu, caption: "GPU · \(n) cores · \(Int(values.gpu.rounded()))% busy" + (values.gpuMHz.map { " · \(ghz($0))" } ?? "")) {
                TimelineView(.periodic(from: .now, by: 0.25)) { ctx in
                    let phase = Int(ctx.date.timeIntervalSinceReferenceDate * 4)
                    VStack(spacing: 4) {
                        ForEach(0..<Int((Double(n) / Double(cols)).rounded(.up)), id: \.self) { r in
                            HStack(spacing: 4) {
                                ForEach(0..<cols, id: \.self) { k in
                                    if r * cols + k < n { gpuCell(r * cols + k, phase) } else { Color.clear }
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity)
            if !glowOnly && !compact { gpuStats }
            HStack(spacing: 8) {
                block(.media) { label("Media") }
                if !twoDies {
                    block(.io) { label("IO") }
                    block(.cache, caption: "System cache") { stripes(Color(hex: 0x8C93A1)) }.frame(width: w * 0.36)
                } else {
                    block(.media) { label("Display") }
                }
            }
            .frame(height: max(44, h * 0.14))
            if withMemory { memoryStrip(top: false) }
        }
    }

    /// One GPU core: execution lanes, a ray tracing unit and, on M5, its Neural
    /// Accelerator. macOS reports one busy figure for the whole GPU, so every core
    /// lights the same share of lanes; the pattern moves to show it's live.
    private func gpuCell(_ index: Int, _ phase: Int) -> some View {
        let v = values.gpu
        let lanes = 12
        let lit = Int((v / 100 * Double(lanes)).rounded())
        return ZStack {
            RoundedRectangle(cornerRadius: 4).fill(glowOnly ? Color.clear : Color.white.opacity(0.035))
            RoundedRectangle(cornerRadius: 4).strokeBorder(Color.white.opacity(glowOnly ? 0 : 0.16 + 0.2 * v / 100), lineWidth: 1)
            VStack(spacing: 3) {
                HStack {
                    Text(glowOnly || dense || values.gpuCores > 40 ? "" : "\(index)").font(.system(size: 8, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color(hex: 0x8C93A1))
                    Spacer()
                    RoundedRectangle(cornerRadius: 1).strokeBorder(Color.white.opacity(glowOnly ? 0 : 0.3), lineWidth: 1).frame(width: 7, height: 7)
                }
                VStack(spacing: 2) {
                    ForEach(0..<lanes / 3, id: \.self) { row in
                        HStack(spacing: 2) {
                            ForEach(0..<3, id: \.self) { col in
                                let l = row * 3 + col
                                let on = (l + phase + index * 5) % lanes < lit
                                RoundedRectangle(cornerRadius: 1.5)
                                    .fill(on ? Palette.gpu.opacity(glowOnly ? 0.5 : 0.3) : Color.white.opacity(glowOnly ? 0 : 0.025))
                                    .overlay(RoundedRectangle(cornerRadius: 1.5).strokeBorder(Color.white.opacity(glowOnly ? 0 : on ? 0.45 : 0.1), lineWidth: 0.8))
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                        }
                    }
                }
                if values.spec?.gpuNeuralAccelerators ?? i.chip.contains("M5") {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(Palette.neural.opacity(glowOnly ? 0 : 0.22))
                        .overlay(RoundedRectangle(cornerRadius: 1.5).strokeBorder(Palette.neural.opacity(glowOnly ? 0 : 0.5), lineWidth: 0.8))
                        .frame(height: compact ? 3 : 5)
                }
            }
            .padding(compact ? 3 : 5)
        }
        .shadow(color: Color.white.opacity(v > 30 ? 0.12 * v / 100 : 0), radius: 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The GPU's own numbers. macOS reports busy time and clock for the whole GPU,
    /// not per core, so they're shown once for the block rather than on each core.
    private var gpuStats: some View {
        HStack(spacing: 0) {
            gpuStat("Busy", "\(Int(values.gpu.rounded()))%", "of the time")
            gpuStat("Clock", values.gpuMHz.map { ghz($0) } ?? "–", values.gpuMaxMHz.map { "of \(ghz($0))" } ?? "")
            gpuStat("Active", values.gpuActive.map { "\(Int($0.rounded()))%" } ?? "–", "powered on")
            gpuStat("Top app", values.gpuTop.map { String(format: "%.0f%%", $0.pct) } ?? "–", values.gpuTop?.name ?? (values.simulated ? "preview" : "none"))
        }
        .padding(.horizontal, 6).padding(.vertical, 5)
        .background(Color(hex: 0x1A1D23), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.gpu.opacity(0.18), lineWidth: 1))
    }

    private func gpuStat(_ k: String, _ v: String, _ sub: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(k).font(.system(size: 9, weight: .medium)).foregroundStyle(Color(hex: 0x8C93A1))
            Text(v).font(.system(size: dense ? 11 : 14, weight: .bold, design: .rounded)).monospacedDigit().foregroundStyle(Color(hex: 0xECEEF2)).lineLimit(1)
            if !dense { Text(sub).font(.system(size: 9)).foregroundStyle(Color(hex: 0x8C93A1)).lineLimit(1).truncationMode(.tail) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func avgClock(_ m: [Double?]) -> String {
        let vals = m.compactMap { $0 }
        guard !vals.isEmpty else { return "" }
        return " · " + ghz(vals.reduce(0, +) / Double(vals.count))
    }

    @ViewBuilder private func core(_ v: Double, _ mhz: Double?, _ c: Color, shape sh: CoreShape) -> some View {
        if sh == .small { smallCore(v, mhz, c) } else { stackedCore(v, mhz, c, shape: sh) }
    }

    /// Efficiency cores are small, wide blocks, so their load fills from the left
    /// and the numbers sit in a row beside the core's inner square.
    private func smallCore(_ v: Double, _ mhz: Double?, _ c: Color) -> some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 3).fill(glowOnly ? Color.clear : Color(hex: 0x1F232B))
            GeometryReader { g in
                Rectangle().fill(c.opacity(glowOnly ? 0.55 * v / 100 : 0.22 + 0.5 * v / 100))
                    .frame(width: g.size.width * min(1, v / 100))
                    .overlay(alignment: .trailing) { Rectangle().fill(c).frame(width: glowOnly || v < 1 ? 0 : 1.5) }
            }
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .shadow(color: c.opacity(v > 60 ? 0.7 : 0), radius: glowOnly ? 10 : 5)
            if !glowOnly {
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 1).strokeBorder(Color.white.opacity(0.14), lineWidth: 1).frame(width: 9, height: 7)
                    Spacer(minLength: 2)
                    if !compact && !dense {
                        Text("\(Int(v.rounded()))%").font(.system(size: 11, weight: .bold, design: .rounded)).monospacedDigit()
                            .foregroundStyle(Color(hex: 0xECEEF2))
                        if let mhz {
                            Text(String(format: "%.2f GHz", mhz / 1000)).font(.system(size: 9)).monospacedDigit()
                                .foregroundStyle(Color(hex: 0xC5CAD3))
                        }
                    }
                }
                .lineLimit(1).minimumScaleFactor(0.7)
                .padding(.horizontal, 6)
            }
        }
        .frame(maxWidth: .infinity, minHeight: dense ? 8 : 18, maxHeight: .infinity)
    }

    private func stackedCore(_ v: Double, _ mhz: Double?, _ c: Color, shape sh: CoreShape) -> some View {
        let tall = sh == .tall
        return ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: sh == .small ? 3 : 4).fill(glowOnly ? Color.clear : Color(hex: 0x1F232B))
            GeometryReader { g in
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    Rectangle().fill(c.opacity(glowOnly ? 0.55 * v / 100 : 0.25 + 0.55 * v / 100))
                        .frame(height: g.size.height * min(1, v / 100))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: sh == .small ? 3 : 4))
            .shadow(color: c.opacity(v > 60 ? 0.7 : 0), radius: glowOnly ? 10 : 5)
            if !glowOnly { coreDetail(sh).allowsHitTesting(false) }
            if !glowOnly && !compact && !dense {
                VStack(spacing: 1) {
                    Spacer()
                    Text("\(Int(v.rounded()))%").font(.system(size: tall ? 13 : 10, weight: .bold, design: .rounded)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.6)
                    if tall, let mhz { Text(String(format: "%.2f GHz", mhz / 1000)).font(.system(size: 9)).foregroundStyle(Color(hex: 0xC5CAD3)).lineLimit(1).minimumScaleFactor(0.7) }
                }
                .padding(.bottom, sh == .small ? 2 : 4)
                .foregroundStyle(Color(hex: 0xECEEF2))
            }
        }
        .frame(maxWidth: .infinity, minHeight: dense ? 8 : (tall ? 40 : 18), maxHeight: .infinity)
    }

    /// Inner structure that tells core types apart at a glance, as on Apple's schematics.
    @ViewBuilder private func coreDetail(_ sh: CoreShape) -> some View {
        let line = Color.white.opacity(0.09)
        switch sh {
        case .tall:
            VStack(spacing: 3) {
                RoundedRectangle(cornerRadius: 1).fill(Color.white.opacity(0.11)).frame(height: 5)
                HStack(spacing: 4) { ForEach(0..<3, id: \.self) { _ in Rectangle().fill(line).frame(width: 1) } }
                    .frame(maxHeight: 40)
                RoundedRectangle(cornerRadius: 1).strokeBorder(line, lineWidth: 1).frame(width: 12, height: 10)
                Spacer(minLength: 0)
            }
            .padding(5)
        case .medium:
            VStack(spacing: 3) {
                HStack(spacing: 3) { ForEach(0..<2, id: \.self) { _ in RoundedRectangle(cornerRadius: 1).strokeBorder(line, lineWidth: 1) } }
                HStack(spacing: 3) { ForEach(0..<2, id: \.self) { _ in RoundedRectangle(cornerRadius: 1).strokeBorder(line, lineWidth: 1) } }
                Spacer(minLength: 0)
            }
            .frame(maxHeight: 26)
            .padding(4)
        case .small:
            HStack {
                RoundedRectangle(cornerRadius: 1).strokeBorder(line, lineWidth: 1).frame(width: 9, height: 7)
                Spacer(minLength: 0)
            }
            .padding(4)
        }
    }

    private func stripes(_ c: Color) -> some View {
        HStack(spacing: 2) { ForEach(0..<14, id: \.self) { _ in Rectangle().fill(c.opacity(glowOnly ? 0 : 0.25)) } }
    }

    private func label(_ t: String) -> some View {
        Text(glowOnly ? "" : t).font(.system(size: 10, weight: .medium)).foregroundStyle(Color(hex: 0x8C93A1))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(glowOnly ? Color.clear : Color(hex: 0x1B1F26), in: RoundedRectangle(cornerRadius: 4))
    }

    private func block<C: View>(_ b: ChipBlock, caption: String = "", @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if !caption.isEmpty && !glowOnly && !compact {
                Text(caption).font(.system(size: 10, weight: .medium)).foregroundStyle(Color(hex: 0xA7ADB9)).lineLimit(1)
            }
            c()
        }
            .padding(5)
            .anchorPreference(key: BlockAnchors.self, value: .bounds) { [keyPrefix + "\(b)": $0] }
            .overlay(RoundedRectangle(cornerRadius: 6)
                .strokeBorder(selected == b && !glowOnly ? Color(hex: 0xECEEF2) : Color.clear, lineWidth: 1.5))
            .contentShape(Rectangle())
            .onTapGesture { selected = b }
    }
}

/// Where each block sits on screen, so routes connect to real edges.
struct BlockAnchors: PreferenceKey {
    static var defaultValue: [String: Anchor<CGRect>] = [:]
    static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

/// Wiring from the memory controllers to each block: stubs into a bus along the
/// top and bottom, a spine between the CPU and GPU, and right-angle routes into
/// each block. A route brightens with its block's live load and carries packets
/// in proportion to it. This shows activity, not measured memory bandwidth.
struct RouteLayer: View {
    let frames: [String: CGRect]
    let values: DieValues

    private struct Route { let points: [CGPoint]; let color: Color; let level: Double; let starts: [CGFloat]; let busY: CGFloat }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            Canvas { gc, _ in
                guard let top = frames["memTop"], let bot = frames["memBot"],
                      let gpu = frames["gpu"], let hi = frames["level(0)"] else { return }
                let wire = Color(hex: 0x3A404C)
                let spineX = (hi.maxX + gpu.minX) / 2
                let busTop = top.maxY + 6, busBot = bot.minY - 6
                func mcX(_ strip: CGRect) -> [CGFloat] { (0..<8).map { strip.minX + (CGFloat($0) + 0.5) * strip.width / 8 } }
                let topX = mcX(top), botX = mcX(bot)

                // Static wiring: controller stubs, the two buses and the spine.
                var w = Path()
                for x in topX { w.move(to: CGPoint(x: x, y: top.maxY)); w.addLine(to: CGPoint(x: x, y: busTop)) }
                for x in botX { w.move(to: CGPoint(x: x, y: bot.minY)); w.addLine(to: CGPoint(x: x, y: busBot)) }
                w.move(to: CGPoint(x: min(spineX, top.minX), y: busTop)); w.addLine(to: CGPoint(x: max(spineX, top.maxX), y: busTop))
                w.move(to: CGPoint(x: min(spineX, bot.minX), y: busBot)); w.addLine(to: CGPoint(x: max(spineX, bot.maxX), y: busBot))
                w.move(to: CGPoint(x: spineX, y: busTop)); w.addLine(to: CGPoint(x: spineX, y: busBot))
                gc.stroke(w, with: .color(wire), lineWidth: 1)

                func avg(_ a: [Double]) -> Double { a.isEmpty ? 0 : a.reduce(0, +) / Double(a.count) }
                func route(_ key: String, fromTop: Bool, _ color: Color, _ level: Double, offset: CGFloat) -> Route? {
                    guard let r = frames[key] else { return nil }
                    let busY = fromTop ? busTop : busBot
                    let y = min(max(r.midY + offset, r.minY + 8), r.maxY - 8)
                    let edgeX = r.midX > spineX ? r.minX : r.maxX
                    let x = spineX + (r.midX > spineX ? 4 : -4) + offset * 0.2
                    return Route(points: [CGPoint(x: x, y: busY), CGPoint(x: x, y: y), CGPoint(x: edgeX, y: y)],
                                 color: color, level: min(1, level / 100), starts: fromTop ? topX : botX, busY: busY)
                }
                var routes = [route("gpu", fromTop: true, Palette.gpu, values.gpu, offset: -10)]
                for l in values.info.levels {
                    let loads = l.index < values.loads.count ? values.loads[l.index] : []
                    routes.append(route("level(\(l.index))", fromTop: l.index == 0, Palette.level(l), avg(loads), offset: CGFloat(l.index) * 6))
                }
                routes.append(route("neural", fromTop: false, Palette.neural, 0, offset: 0))
                let drawn = routes.compactMap { $0 }

                for r in drawn {
                    var p = Path()
                    p.addLines(r.points)
                    gc.stroke(p, with: .color(r.color.opacity(0.22 + 0.6 * r.level)), style: StrokeStyle(lineWidth: 1.2 + 1.6 * r.level, lineCap: .round, lineJoin: .round))
                    guard r.level > 0.02 else { continue }
                    let n = 2 + Int(r.level * 7)
                    for k in 0..<n {
                        // Each packet leaves a controller, runs along the bus to the spine, then into the block.
                        let start = CGPoint(x: r.starts[(k * 3 + Int(r.points[0].x)) % r.starts.count], y: r.busY)
                        let path = [start] + r.points
                        let phase = (t * (0.25 + 0.35 * r.level) + Double(k) / Double(n)).truncatingRemainder(dividingBy: 1)
                        let pt = Self.point(on: path, at: phase)
                        let fade = min(1, sin(phase * .pi) * 1.6)
                        gc.fill(Path(ellipseIn: CGRect(x: pt.x - 5, y: pt.y - 5, width: 10, height: 10)), with: .color(r.color.opacity(0.22 * fade)))
                        gc.fill(Path(ellipseIn: CGRect(x: pt.x - 2.2, y: pt.y - 2.2, width: 4.4, height: 4.4)), with: .color(r.color.opacity(0.95 * fade)))
                    }
                }
            }
        }
    }

    static func point(on pts: [CGPoint], at f: Double) -> CGPoint {
        let segs = zip(pts, pts.dropFirst()).map { hypot($1.x - $0.x, $1.y - $0.y) }
        let total = segs.reduce(0, +)
        guard total > 0 else { return pts.first ?? .zero }
        var d = CGFloat(f) * total
        for (i, len) in segs.enumerated() {
            if d <= len || i == segs.count - 1 {
                let a = pts[i], b = pts[i + 1], u = len > 0 ? min(1, d / len) : 0
                return CGPoint(x: a.x + (b.x - a.x) * u, y: a.y + (b.y - a.y) * u)
            }
            d -= len
        }
        return pts.last ?? .zero
    }
}
