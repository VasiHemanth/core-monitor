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
                Text(m.info.gpuCores.map { "\($0) cores" } ?? "").font(.system(size: 12)).foregroundStyle(pal.mute)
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
    case high, low, gpu, neural, cache, memory, media, io
}

struct ChipWindow: View {
    @EnvironmentObject var m: Monitor
    @Environment(\.colorScheme) private var scheme
    @State private var mode = ProcessInfo.processInfo.environment["CHIP"] == "3d" ? "3d" : "plan"
    @State private var selected: ChipBlock? = .high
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
                    Text("\(m.info.chip) · \(m.info.product)").font(.system(size: 12)).foregroundStyle(pal.mute)
                }
                Spacer()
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
                    if mode == "3d" { exploded(pal) } else { DieView(values: values, selected: $selected).padding(18) }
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

    /// What each block shows: live readings for the whole Mac, or one pinned app's share.
    private var values: DieValues {
        var v = DieValues(info: m.info)
        if let f = focus {
            let share = f.superShare ?? 0
            let hi = f.cpu * share / Double(max(1, m.info.nPerf))
            let lo = f.cpu * (1 - share) / Double(max(1, m.info.nEff))
            v.high = Array(repeating: min(100, hi), count: m.info.nPerf)
            v.low = Array(repeating: min(100, lo), count: m.info.nEff)
            v.gpu = min(100, f.gpu)
            v.spotlight = f.title
        } else {
            v.high = Array(m.ids(.perf)).map { $0 < m.snap.loads.count ? m.snap.loads[$0] : 0 }
            v.low = Array(m.ids(.eff)).map { $0 < m.snap.loads.count ? m.snap.loads[$0] : 0 }
            v.highMHz = Array(m.ids(.perf)).map { $0 < m.snap.coreMHz.count ? m.snap.coreMHz[$0] : nil }
            v.lowMHz = Array(m.ids(.eff)).map { $0 < m.snap.coreMHz.count ? m.snap.coreMHz[$0] : nil }
            v.gpu = m.snap.gpuUtil ?? 0
        }
        return v
    }

    private func exploded(_ pal: Palette) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14).fill(Color.black.opacity(0.35)).frame(width: 560, height: 400)
                .offset(y: explode * 1.6).blur(radius: 6)
            RoundedRectangle(cornerRadius: 12).fill(Color(hex: 0x23272F)).frame(width: 560, height: 400)
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color(hex: 0x3A404C)))
                .offset(y: explode)
            DieView(values: values, selected: $selected, compact: true)
                .frame(width: 520, height: 360)
            DieView(values: values, selected: .constant(nil), compact: true, glowOnly: true)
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
                    if let f = focus {
                        Text("Showing \(f.title)").font(.system(size: 14, weight: .semibold))
                        Text("Its measured CPU time per cluster, spread evenly over that cluster's cores, and its GPU share. macOS doesn't say which exact core a thread ran on.")
                            .font(.system(size: 11)).foregroundStyle(pal.mute).fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text("Whole Mac, live").font(.system(size: 14, weight: .semibold))
                    }
                    HStack(spacing: 0) {
                        stat(m.info.perfName, "\(Int(avg(values.high)))%", Palette.perf, pal)
                        stat(m.info.lowName, "\(Int(avg(values.low)))%", Palette.eff, pal)
                        stat("GPU", "\(Int(values.gpu))%", Palette.gpu, pal)
                    }
                }
            }
            if let b = selected { blockCard(b, pal) }
            Card {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(m.info.memGB) GB unified memory").font(.system(size: 13, weight: .semibold))
                    Text(bandwidthLine).font(.system(size: 11)).foregroundStyle(pal.mute).fixedSize(horizontal: false, vertical: true)
                }
            }
            Card {
                VStack(alignment: .leading, spacing: 6) {
                    legend(Palette.perf, "\(m.info.perfName) cores", pal)
                    legend(Palette.eff, "\(m.info.lowName) cores", pal)
                    legend(Palette.gpu, "GPU cores", pal)
                    legend(Palette.neural, "Neural Engine", pal)
                    legend(Palette.memory, "Unified memory", pal)
                    Text("A stylized floor plan built from this Mac's detected layout. Apple doesn't publish block positions, so placement is illustrative; counts are real.")
                        .font(.system(size: 10.5)).foregroundStyle(pal.mute).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
    }

    /// Apple's published peak bandwidth for the M5 family; macOS gives apps no live reading.
    private var bandwidthLine: String {
        let c = m.info.chip
        let peak: String? = c.hasSuffix("M5 Max") ? "614 GB/s" : c.hasSuffix("M5 Pro") ? "307 GB/s" : c.hasSuffix("M5") ? "153 GB/s" : nil
        return (peak.map { "Up to \($0) (Apple's spec). " } ?? "") + "Dots on the plan show activity from the live load, not measured bandwidth."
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
        let i = m.info
        let (title, reading, text): (String, String, String) = {
            switch b {
            case .high:
                return ("\(i.nPerf) \(i.perfName) cores",
                        "\(Int(avg(values.high)))% busy" + (m.mhz(.perf).map { " · \(ghz($0))" } ?? ""),
                        "The fastest cores, in \(i.pClusters) cluster\(i.pClusters == 1 ? "" : "s")" + (i.pL2MB.map { " sharing \($0) MB of L2 cache" } ?? "") + (i.pMaxMHz.map { ", up to \(ghz($0))" } ?? "") + ". macOS sends user-interactive and user-initiated work here first.")
            case .low:
                let what = ChipNames.lowIsEfficiency
                    ? "Small cores that do the most work per watt. Background QoS work runs only here, even when the \(i.perfName) cores are idle."
                    : "This chip has no efficiency cores. These Performance cores are its second tier, so background work and overflow run here."
                return ("\(i.nEff) \(i.lowName) cores",
                        "\(Int(avg(values.low)))% busy" + (m.mhz(.eff).map { " · \(ghz($0))" } ?? ""),
                        what + (i.eL2MB.map { " They share \($0) MB of L2 per cluster." } ?? ""))
            case .gpu:
                return ("\(i.gpuCores.map(String.init) ?? "") GPU cores", "\(Int(values.gpu))% busy (whole GPU)",
                        "Graphics, video effects and Metal compute. " + (i.chip.contains("M5") ? "Each core has a Neural Accelerator for AI work. " : "") + "macOS reports one busy figure for the whole GPU, so every core shows the same level.")
            case .neural:
                return ("Neural Engine", "No live reading", "Runs Core ML models, such as dictation and photo analysis. macOS gives apps no usage reading for it, so it stays unlit.")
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
    var high: [Double] = []
    var low: [Double] = []
    var highMHz: [Double?] = []
    var lowMHz: [Double?] = []
    var gpu = 0.0
    var spotlight: String?
}

/// A stylized die, generated from the detected layout: one die when the second
/// cluster is efficiency cores (M5), a CPU die beside a GPU die otherwise (M5 Pro, Max).
struct DieView: View {
    let values: DieValues
    @Binding var selected: ChipBlock?
    var compact = false
    var glowOnly = false
    @Environment(\.colorScheme) private var scheme

    private var i: ChipInfo { values.info }
    private var twoDies: Bool { !ChipNames.lowIsEfficiency }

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
                        memoryStrip
                        HStack(spacing: 8) {
                            cpuSide(w: w * 0.42, h: h * 0.9).frame(width: w * 0.42)
                            gpuSide(w: w * 0.52, h: h * 0.9, withMemory: false)
                        }
                        memoryStrip
                    }
                }
            }
        }
        .overlay { if !glowOnly && !compact { TrafficLayer(values: values, twoDies: twoDies).allowsHitTesting(false) } }
        .animation(.easeOut(duration: 0.5), value: values.high)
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

    private var memoryStrip: some View {
        HStack(spacing: 4) {
            ForEach(0..<8, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 2).fill(Palette.memory.opacity(glowOnly ? 0 : 0.45)).frame(height: 7)
            }
        }
        .onTapGesture { selected = .memory }
    }

    private func cpuSide(w: CGFloat, h: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !glowOnly {
                Text(i.chip.replacingOccurrences(of: "Apple ", with: ""))
                    .font(.system(size: compact ? 18 : 24, weight: .heavy, design: .rounded))
                    .foregroundStyle(Color(hex: 0xECEEF2))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(Color(hex: 0x1B1F26), in: RoundedRectangle(cornerRadius: 6))
            }
            block(.high, caption: "\(i.perfName) · \(values.high.count) cores" + (i.pL2MB.map { " · \($0) MB L2" } ?? "") + avgClock(values.highMHz)) {
                HStack(spacing: 5) {
                    ForEach(Array(values.high.enumerated()), id: \.offset) { n, v in
                        core(v, n < values.highMHz.count ? values.highMHz[n] : nil, Palette.perf, tall: true)
                    }
                }
            }
            .frame(height: h * (twoDies ? 0.27 : 0.4))
            block(.low, caption: "\(i.lowName) · \(values.low.count) cores" + (i.eL2MB.map { " · \($0) MB L2" } ?? "") + avgClock(values.lowMHz)) {
                HStack(spacing: 8) {
                    ForEach(0..<max(1, i.lowClusters), id: \.self) { c in
                        let per = max(1, values.low.count / max(1, i.lowClusters))
                        let slice = Array(values.low.dropFirst(c * per).prefix(per))
                        let cols = min(3, max(1, per))
                        VStack(spacing: 4) {
                            ForEach(0..<Int((Double(slice.count) / Double(cols)).rounded(.up)), id: \.self) { r in
                                HStack(spacing: 4) {
                                    ForEach(0..<cols, id: \.self) { k in
                                        let n = r * cols + k
                                        if n < slice.count {
                                            core(slice[n], c * per + n < values.lowMHz.count ? values.lowMHz[c * per + n] : nil, Palette.eff, tall: false)
                                        } else { Color.clear }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .frame(height: h * (twoDies ? 0.3 : 0.26))
            HStack(spacing: 8) {
                block(.neural, caption: i.chip.contains("M5") ? "Neural Engine · 16 cores" : "Neural Engine") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 8), spacing: 2) {
                        ForEach(0..<16, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 1.5).fill(Palette.neural.opacity(glowOnly ? 0 : 0.35)).frame(height: compact ? 10 : 16)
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

    private func gpuSide(w: CGFloat, h: CGFloat, withMemory: Bool) -> some View {
        let n = max(1, i.gpuCores ?? 10)
        let cols = n <= 10 ? 5 : n <= 20 ? 5 : 8
        return VStack(spacing: 8) {
            if withMemory { memoryStrip }
            block(.gpu, caption: "GPU · \(n) cores · \(Int(values.gpu.rounded()))% busy") {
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
            if withMemory { memoryStrip }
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
            RoundedRectangle(cornerRadius: 4).fill(glowOnly ? Color.clear : Color(hex: 0x1A1D23))
            RoundedRectangle(cornerRadius: 4).strokeBorder(Palette.gpu.opacity(glowOnly ? 0 : 0.18 + 0.5 * v / 100), lineWidth: 1)
            VStack(spacing: 3) {
                HStack {
                    Text(glowOnly ? "" : "\(index)").font(.system(size: 8, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color(hex: 0x8C93A1))
                    Spacer()
                    RoundedRectangle(cornerRadius: 1).fill(Palette.gpu.opacity(glowOnly ? 0 : 0.25 + 0.5 * v / 100)).frame(width: 7, height: 7)
                }
                VStack(spacing: 2) {
                    ForEach(0..<lanes / 3, id: \.self) { row in
                        HStack(spacing: 2) {
                            ForEach(0..<3, id: \.self) { col in
                                let l = row * 3 + col
                                let on = (l + phase + index * 5) % lanes < lit
                                RoundedRectangle(cornerRadius: 1.5)
                                    .fill(on ? Palette.gpu.opacity(glowOnly ? 0.7 : 0.85) : Color(hex: 0x262A32).opacity(glowOnly ? 0 : 1))
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                        }
                    }
                }
                if i.chip.contains("M5") {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(Palette.neural.opacity(glowOnly ? 0 : 0.35))
                        .frame(height: compact ? 3 : 5)
                }
            }
            .padding(compact ? 3 : 5)
        }
        .shadow(color: Palette.gpu.opacity(v > 30 ? 0.35 * v / 100 : 0), radius: 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func avgClock(_ m: [Double?]) -> String {
        let vals = m.compactMap { $0 }
        guard !vals.isEmpty else { return "" }
        return " · " + ghz(vals.reduce(0, +) / Double(vals.count))
    }

    private func core(_ v: Double, _ mhz: Double?, _ c: Color, tall: Bool) -> some View {
        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 4).fill(glowOnly ? Color.clear : Color(hex: 0x1F232B))
            GeometryReader { g in
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    Rectangle().fill(c.opacity(glowOnly ? 0.55 * v / 100 : 0.25 + 0.55 * v / 100))
                        .frame(height: g.size.height * min(1, v / 100))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .shadow(color: c.opacity(v > 60 ? 0.7 : 0), radius: glowOnly ? 10 : 5)
            if !glowOnly {
                VStack(spacing: 3) {
                    RoundedRectangle(cornerRadius: 1).fill(Color.white.opacity(0.10)).frame(height: tall ? 5 : 3)
                    HStack(spacing: tall ? 5 : 3) {
                        ForEach(0..<(tall ? 3 : 2), id: \.self) { _ in Rectangle().fill(Color.white.opacity(0.06)).frame(width: 1) }
                    }
                    .frame(maxHeight: tall ? 36 : 8)
                    Spacer(minLength: 0)
                }
                .padding(tall ? 5 : 3)
                .allowsHitTesting(false)
            }
            if !glowOnly && !compact {
                VStack(spacing: 1) {
                    Spacer()
                    Text("\(Int(v.rounded()))%").font(.system(size: tall ? 13 : 10, weight: .bold, design: .rounded)).monospacedDigit()
                    if tall, let mhz { Text(String(format: "%.2f GHz", mhz / 1000)).font(.system(size: 9)).foregroundStyle(Color(hex: 0xC5CAD3)) }
                }
                .padding(.bottom, 4)
                .foregroundStyle(Color(hex: 0xECEEF2))
            }
        }
        .frame(maxWidth: .infinity, minHeight: tall ? 40 : 22, maxHeight: .infinity)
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
            .overlay(RoundedRectangle(cornerRadius: 6)
                .strokeBorder(selected == b && !glowOnly ? Color(hex: 0xECEEF2) : Color.clear, lineWidth: 1.5))
            .contentShape(Rectangle())
            .onTapGesture { selected = b }
    }
}

/// Dots flowing from unified memory to the busy blocks. Their number follows
/// the live load; it shows activity, not measured memory bandwidth.
struct TrafficLayer: View {
    let values: DieValues
    let twoDies: Bool

    private struct Route { let from: CGPoint; let to: CGPoint; let color: Color; let count: Int }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            Canvas { gc, size in
                func avg(_ a: [Double]) -> Double { a.isEmpty ? 0 : a.reduce(0, +) / Double(a.count) }
                let hi = avg(values.high), lo = avg(values.low), gpu = values.gpu
                let routes: [Route] = twoDies ? [
                    Route(from: CGPoint(x: 0.75, y: 0.03), to: CGPoint(x: 0.75, y: 0.45), color: Palette.gpu, count: Int(gpu / 100 * 14)),
                    Route(from: CGPoint(x: 0.75, y: 0.97), to: CGPoint(x: 0.22, y: 0.42), color: Palette.perf, count: Int(hi / 100 * 10)),
                    Route(from: CGPoint(x: 0.75, y: 0.97), to: CGPoint(x: 0.22, y: 0.68), color: Palette.eff, count: Int(lo / 100 * 8)),
                ] : [
                    Route(from: CGPoint(x: 0.72, y: 0.03), to: CGPoint(x: 0.72, y: 0.42), color: Palette.gpu, count: Int(gpu / 100 * 14)),
                    Route(from: CGPoint(x: 0.22, y: 0.03), to: CGPoint(x: 0.22, y: 0.42), color: Palette.perf, count: Int(hi / 100 * 10)),
                    Route(from: CGPoint(x: 0.22, y: 0.97), to: CGPoint(x: 0.22, y: 0.72), color: Palette.eff, count: Int(lo / 100 * 8)),
                ]
                for (ri, r) in routes.enumerated() where r.count > 0 {
                    for k in 0..<r.count {
                        let seed = Double(ri * 37 + k * 13)
                        let p = (t * 0.45 + seed / Double(max(1, r.count)) * 0.9).truncatingRemainder(dividingBy: 1)
                        let jitter = (sin(seed * 1.7) * 0.06)
                        let x = (r.from.x + (r.to.x - r.from.x) * p + jitter) * size.width
                        let y = (r.from.y + (r.to.y - r.from.y) * p) * size.height
                        let fade = sin(p * .pi)
                        gc.fill(Path(ellipseIn: CGRect(x: x - 2, y: y - 2, width: 4, height: 4)), with: .color(r.color.opacity(0.85 * fade)))
                    }
                }
            }
        }
    }
}
