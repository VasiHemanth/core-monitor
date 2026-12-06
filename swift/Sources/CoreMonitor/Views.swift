import Charts
import SwiftUI

// MARK: - Palette
// Each cluster has its own hue (Super = ember orange, efficiency = cobalt);
// QoS classes use five other hues so they never read as a cluster.

struct Palette {
    let dark: Bool
    init(_ scheme: ColorScheme) { dark = scheme == .dark }

    var base: Color { dark ? Color(hex: 0x0E1014) : Color(hex: 0xF3F4F6) }
    var card: Color { dark ? Color(hex: 0x171A20) : .white }
    var well: Color { dark ? Color(hex: 0x1F232B) : Color(hex: 0xF1F2F5) }
    var line: Color { dark ? Color(hex: 0x2A2F38) : Color(hex: 0xE3E5EA) }
    var ink: Color { dark ? Color(hex: 0xECEEF2) : Color(hex: 0x111318) }
    var mute: Color { dark ? Color(hex: 0x8C93A1) : Color(hex: 0x646B78) }

    static let perf = Color(hex: 0xFF7A1A)
    /// Blue for efficiency cores; amber for the Performance cores on M5 Pro and Max.
    static var eff: Color { ChipNames.lowIsEfficiency ? Color(hex: 0x3D7BFF) : Color(hex: 0xF2C14E) }

    static let gpu = Color(hex: 0xC9CED8)
    static let neural = Color(hex: 0x12A594)
    static let memory = Color(hex: 0x9B5DE5)

    static func cluster(_ c: Cluster) -> Color { c == .perf ? perf : eff }

    /// Fastest tier orange, efficiency cores blue, any middle tier amber.
    static func level(_ l: CoreLevel) -> Color {
        l.index == 0 ? perf : l.isEfficiency ? Color(hex: 0x3D7BFF) : Color(hex: 0xF2C14E)
    }

    static func qos(_ q: QoS) -> Color {
        switch q {
        case .interactive: Color(hex: 0xE5484D)
        case .initiated: Color(hex: 0x9B5DE5)
        case .standard: Color(hex: 0x7C8494)
        case .utility: Color(hex: 0x12A594)
        case .background: Color(hex: 0xB0884F)
        }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

func ghz(_ mhz: Double?) -> String {
    guard let mhz else { return "–" }
    return String(format: "%.2f GHz", mhz / 1000)
}

/// Set for snapshot renders: scroll views don't draw in ImageRenderer.
enum RenderMode { static var snapshot = false }

struct Card<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    var padding: CGFloat = 16
    var fill = false
    @ViewBuilder var content: Content
    var body: some View {
        let pal = Palette(scheme)
        content
            .padding(padding)
            .frame(maxWidth: .infinity, maxHeight: fill ? .infinity : nil, alignment: .topLeading)
            .background(pal.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(pal.line))
    }
}

// MARK: - Main window

struct ContentView: View {
    @EnvironmentObject var m: Monitor
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openWindow) private var openWindow
    @State private var showGPU = false

    var body: some View {
        let pal = Palette(scheme)
        VStack(alignment: .leading, spacing: 14) {
            header(pal)
            HStack(alignment: .top, spacing: 14) {
                CPUCard()
                VStack(spacing: 14) {
                    InsightCard()
                    CoolingCard()
                    PowerCard()
                }
                .frame(width: 320)
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 14) {
                ProcessList()
                VStack(spacing: 14) {
                    PinnedPanel()
                    WhyCard()
                }
                .frame(width: 320)
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .padding(.horizontal, 20)
        .padding(.top, 34)
        .padding(.bottom, 18)
        .foregroundStyle(pal.ink)
        .background(pal.base)
    }

    private func header(_ pal: Palette) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text("Core Monitor").font(.system(size: 30, weight: .bold, design: .rounded))
            Text([m.info.product, "\(m.info.cpuCores)-core CPU (\(m.info.cpuSummary))",
                  m.info.gpuCores.map { "\($0)-core GPU" }, "\(m.info.memGB) GB"].compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 13)).foregroundStyle(pal.mute)
            Spacer()
            Button { showGPU.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "cube.transparent").font(.system(size: 11)).foregroundStyle(pal.mute)
                    Text("GPU \(m.snap.gpuUtil.map { "\(Int($0))%" } ?? "–")").font(.system(size: 13, weight: .medium)).monospacedDigit()
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(pal.mute)
                }
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(pal.well, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain).focusEffectDisabled()
            .help("GPU details")
            .popover(isPresented: $showGPU, arrowEdge: .bottom) { GPUPopover().environmentObject(m) }
            Button { openWindow(id: "chip") } label: {
                HStack(spacing: 6) {
                    Image(systemName: "cpu").font(.system(size: 11))
                    Text("Chip view").font(.system(size: 13, weight: .medium))
                }
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(pal.well, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain).focusEffectDisabled()
            .help("Open the live floor plan of this chip")
            HStack(spacing: 6) {
                Circle().fill(m.snap.loads.isEmpty ? pal.mute : Color(hex: 0x30A46C)).frame(width: 8, height: 8)
                Text(m.snap.loads.isEmpty ? "Starting" : "Live").font(.system(size: 13, weight: .medium))
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(pal.well, in: Capsule())
        }
    }
}

// MARK: - CPU card

/// The whole CPU in one card, the way Apple describes it ("10-core CPU with
/// 4 performance cores and 6 efficiency cores"): a section per core type, side
/// by side, and one graph with a line per core type.
struct CPUCard: View {
    @EnvironmentObject var m: Monitor
    @Environment(\.colorScheme) private var scheme
    @State private var showClock = false

    private var totalLoad: Double {
        let ids = m.info.levels.flatMap { Array($0.cpuIDs) }.filter { $0 < m.snap.loads.count }
        return ids.isEmpty ? 0 : ids.map { m.snap.loads[$0] }.reduce(0, +) / Double(ids.count)
    }

    var body: some View {
        let pal = Palette(scheme)
        Card(fill: true) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("CPU · \(m.info.cpuCores) cores").font(.system(size: 17, weight: .semibold))
                        HStack(spacing: 10) {
                            ForEach(m.info.levels, id: \.index) { l in
                                HStack(spacing: 5) {
                                    RoundedRectangle(cornerRadius: 2).fill(Palette.level(l)).frame(width: 8, height: 8)
                                    Text("\(l.cores) \(l.name)").font(.system(size: 12)).foregroundStyle(pal.mute)
                                }
                            }
                        }
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 0) {
                        Text("\(Int(totalLoad.rounded()))%").font(.system(size: 30, weight: .bold, design: .rounded)).monospacedDigit()
                        Text("all cores").font(.system(size: 11)).foregroundStyle(pal.mute)
                    }
                }
                HStack(alignment: .top, spacing: 16) {
                    ForEach(m.info.levels, id: \.index) { l in
                        levelSection(l, pal)
                            .frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
                    }
                }
                CPUHistoryChart(showClock: $showClock)
                    .frame(maxHeight: .infinity)
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxHeight: .infinity)
    }

    private func levelSection(_ l: CoreLevel, _ pal: Palette) -> some View {
        let hue = Palette.level(l)
        let ids = Array(m.ids(level: l.index))
        let tall = l.index == 0
        let short = l.isEfficiency ? "Eff" : l.index == 0 ? l.name : String(l.name.prefix(4))
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(l.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(hue)
                Text([l.clusters > 1 ? "\(l.clusters) clusters" : nil, l.l2MB.map { "\($0) MB L2" }].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 11)).foregroundStyle(pal.mute)
                Spacer()
                Text("\(Int(m.load(level: l.index).rounded()))%").font(.system(size: 17, weight: .bold, design: .rounded)).monospacedDigit()
            }
            ClockGauge(level: l)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: tall ? min(2, max(1, ids.count)) : 3), spacing: 6) {
                ForEach(Array(ids.enumerated()), id: \.element) { n, id in
                    CoreTile(label: "\(short) \(n)", cpu: id,
                             load: id < m.snap.loads.count ? m.snap.loads[id] : 0,
                             mhz: id < m.snap.coreMHz.count ? m.snap.coreMHz[id] : nil,
                             hue: hue, tall: tall)
                }
            }
        }
    }
}

/// One graph for the CPU: a line per core type, showing load or clock.
struct CPUHistoryChart: View {
    @Binding var showClock: Bool
    @EnvironmentObject var m: Monitor
    @Environment(\.colorScheme) private var scheme

    private struct Pt: Identifiable { let id: String; let t: Int; let v: Double; let level: String }

    var body: some View {
        let pal = Palette(scheme)
        let levels = m.info.levels
        let pts: [Pt] = levels.flatMap { l -> [Pt] in
            let h = l.index < m.histLevels.count ? m.histLevels[l.index] : []
            return h.map { Pt(id: "\(l.index)-\($0.id)", t: $0.id, v: showClock ? $0.clock : $0.load, level: l.name) }
        }
        let last = m.histLevels.first?.last?.id ?? 0
        VStack(alignment: .leading, spacing: 6) {
            Chart(pts) { p in
                LineMark(x: .value("t", p.t), y: .value(showClock ? "Clock" : "Load", p.v), series: .value("Core type", p.level))
                    .foregroundStyle(by: .value("Core type", p.level))
                    .lineStyle(StrokeStyle(lineWidth: 1.8))
                    .interpolationMethod(.monotone)
            }
            .chartForegroundStyleScale(domain: levels.map(\.name), range: levels.map { Palette.level($0) })
            .chartLegend(.hidden)
            .chartYScale(domain: 0...100)
            .chartXScale(domain: max(0, last - 89)...max(90, last))
            .chartXAxis(.hidden)
            .chartYAxis { AxisMarks(values: [0, 50, 100]) { v in
                AxisGridLine().foregroundStyle(pal.line)
                AxisValueLabel { Text("\(v.as(Int.self) ?? 0)%").font(.system(size: 9)).foregroundStyle(pal.mute) }
            } }
            .frame(minHeight: 70, maxHeight: 220)
            HStack(spacing: 12) {
                ForEach(levels, id: \.index) { l in
                    HStack(spacing: 5) {
                        Capsule().fill(Palette.level(l)).frame(width: 14, height: 3)
                        Text(l.name).font(.system(size: 11)).foregroundStyle(pal.mute)
                    }
                }
                Spacer()
                HStack(spacing: 2) {
                    seg("Load", !showClock, pal) { showClock = false }
                    seg("Clock", showClock, pal) { showClock = true }
                }
                .padding(2)
                .background(pal.well, in: RoundedRectangle(cornerRadius: 7))
                Text(showClock ? "% of top clock · last 90 s" : "last 90 s").font(.system(size: 11)).foregroundStyle(pal.mute)
            }
        }
    }

    private func seg(_ t: String, _ on: Bool, _ pal: Palette, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Text(t).font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 9).padding(.vertical, 3)
                .foregroundStyle(on ? pal.ink : pal.mute)
                .background(on ? pal.card : .clear, in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain).focusEffectDisabled()
    }
}

// MARK: - Cluster card

struct ClusterCard: View {
    let level: CoreLevel
    @EnvironmentObject var m: Monitor
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let pal = Palette(scheme)
        let hue = Palette.level(level)
        let ids = Array(m.ids(level: level.index))
        let tall = level.index == 0
        let columns = tall ? 2 : 3
        let short = level.isEfficiency ? "Eff" : level.index == 0 ? level.name : String(level.name.prefix(4))
        Card(fill: true) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 7) {
                            RoundedRectangle(cornerRadius: 3).fill(hue).frame(width: 10, height: 10)
                            Text("\(level.name) cluster\(level.clusters > 1 ? "s" : "")").font(.system(size: 15, weight: .semibold))
                        }
                        Text([level.clusters > 1 ? "\(level.clusters) clusters" : nil,
                              level.l2MB.map { "\($0) MB \(level.clusters > 1 ? "L2 each" : "shared L2")" },
                              m.maxMHz(level: level.index).map { "up to \(ghz($0))" }].compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: 12)).foregroundStyle(pal.mute)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 0) {
                        Text("\(Int(m.load(level: level.index).rounded()))%")
                            .font(.system(size: 30, weight: .bold, design: .rounded)).monospacedDigit()
                        Text("load").font(.system(size: 11)).foregroundStyle(pal.mute)
                    }
                }
                ClockGauge(level: level)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns), spacing: 8) {
                    ForEach(Array(ids.enumerated()), id: \.element) { n, id in
                        CoreTile(label: "\(short) \(n)", cpu: id,
                                 load: id < m.snap.loads.count ? m.snap.loads[id] : 0,
                                 mhz: id < m.snap.coreMHz.count ? m.snap.coreMHz[id] : nil,
                                 hue: hue, tall: tall)
                    }
                }
                HistoryChart(points: level.index < m.histLevels.count ? m.histLevels[level.index] : [], hue: hue)
                    .frame(maxHeight: .infinity)
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxHeight: .infinity)
    }
}

struct ClockGauge: View {
    let level: CoreLevel
    @EnvironmentObject var m: Monitor
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let pal = Palette(scheme)
        let hue = Palette.level(level)
        let mhz = m.mhz(level: level.index)
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Clock").font(.system(size: 12)).foregroundStyle(pal.mute)
                Spacer()
                Text(m.snap.clocksAvailable && mhz != nil ? ghz(mhz) : "Not available")
                    .font(.system(size: 12, weight: .semibold)).monospacedDigit()
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(pal.well)
                    Capsule().fill(hue.opacity(0.85))
                        .frame(width: max(4, g.size.width * m.clockPercent(level: level.index) / 100))
                }
            }
            .frame(height: 6)
        }
    }
}

struct CoreTile: View {
    let label: String
    let cpu: Int
    let load: Double
    let mhz: Double?
    let hue: Color
    let tall: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let pal = Palette(scheme)
        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 9, style: .continuous).fill(pal.well)
            GeometryReader { g in
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    Rectangle().fill(hue.opacity(0.12 + 0.3 * load / 100))
                        .overlay(alignment: .top) { Rectangle().fill(hue).frame(height: load > 1 ? 2 : 0) }
                        .frame(height: g.size.height * min(1, load / 100))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(label).font(.system(size: 11, weight: .medium))
                    Spacer()
                    Text("cpu\(cpu)").font(.system(size: 10)).foregroundStyle(pal.mute)
                }
                Spacer(minLength: 2)
                Text("\(Int(load.rounded()))%")
                    .font(.system(size: tall ? 24 : 18, weight: .bold, design: .rounded)).monospacedDigit()
                Text(mhz.map { ghz($0) } ?? "asleep")
                    .font(.system(size: 11)).foregroundStyle(pal.mute).monospacedDigit()
            }
            .padding(8)
        }
        .frame(height: tall ? 104 : 82)
        .animation(RenderMode.snapshot ? nil : .easeOut(duration: 0.5), value: load)
    }
}

struct HistoryChart: View {
    let points: [HistoryPoint]
    let hue: Color
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let pal = Palette(scheme)
        VStack(alignment: .leading, spacing: 4) {
            Chart {
                ForEach(points) { p in
                    AreaMark(x: .value("t", p.id), y: .value("Load", p.load), series: .value("s", "load"))
                        .foregroundStyle(hue.opacity(0.22))
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("t", p.id), y: .value("Load", p.load), series: .value("s", "load"))
                        .foregroundStyle(hue)
                        .lineStyle(StrokeStyle(lineWidth: 1.5))
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("t", p.id), y: .value("Clock", p.clock), series: .value("s", "clock"))
                        .foregroundStyle(pal.ink.opacity(0.55))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .interpolationMethod(.monotone)
                }
            }
            .chartYScale(domain: 0...100)
            .chartXScale(domain: (max(0, (points.last?.id ?? 0) - 89))...max(90, points.last?.id ?? 0))
            .chartXAxis(.hidden)
            .chartYAxis { AxisMarks(values: [0, 50, 100]) { _ in AxisGridLine().foregroundStyle(pal.line) } }
            .frame(minHeight: 64, maxHeight: 220)
            HStack(spacing: 12) {
                legend(hue, "load", dashed: false, pal)
                legend(pal.ink.opacity(0.55), "clock, % of top", dashed: true, pal)
                Spacer()
                Text("last 90 s").font(.system(size: 11)).foregroundStyle(pal.mute)
            }
        }
    }

    private func legend(_ c: Color, _ t: String, dashed: Bool, _ pal: Palette) -> some View {
        HStack(spacing: 5) {
            Path { p in p.move(to: CGPoint(x: 0, y: 4)); p.addLine(to: CGPoint(x: 14, y: 4)) }
                .stroke(c, style: StrokeStyle(lineWidth: 2, dash: dashed ? [3, 2] : []))
                .frame(width: 14, height: 8)
            Text(t).font(.system(size: 11)).foregroundStyle(pal.mute)
        }
    }
}

// MARK: - Side cards

struct InsightCard: View {
    @EnvironmentObject var m: Monitor
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let pal = Palette(scheme)
        let i = m.insight
        Card {
            VStack(alignment: .leading, spacing: 6) {
                Text("Right now").font(.system(size: 12)).foregroundStyle(pal.mute)
                Text(i.title).font(.system(size: 17, weight: .semibold))
                Text(i.body).font(.system(size: 13)).foregroundStyle(pal.ink.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct GPUCard: View {
    @EnvironmentObject var m: Monitor
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let pal = Palette(scheme)
        Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("GPU").font(.system(size: 15, weight: .semibold))
                    Spacer()
                    Text(m.snap.gpuUtil.map { "\(Int($0))%" } ?? "–")
                        .font(.system(size: 22, weight: .bold, design: .rounded)).monospacedDigit()
                }
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(pal.well)
                        Capsule().fill(pal.ink.opacity(0.7)).frame(width: max(4, g.size.width * (m.snap.gpuUtil ?? 0) / 100))
                    }
                }
                .frame(height: 6)
                Text("\(m.info.gpuCores.map { "\($0)-core GPU" } ?? "GPU") utilization").font(.system(size: 11)).foregroundStyle(pal.mute)
            }
        }
    }
}

struct LoadTestCard: View {
    @EnvironmentObject var m: Monitor
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let pal = Palette(scheme)
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Text("Load test").font(.system(size: 15, weight: .semibold))
                Text(m.loopsRunning > 0 ? "\(m.loopKind) running. They stop on their own after \(Monitor.duration(m.loopLength))." : "Busy loops that show where macOS puts work. Set the length in Settings.")
                    .font(.system(size: 12)).foregroundStyle(pal.mute).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Button("Background") { m.startLoops(.background) }.buttonStyle(Pill(tint: Palette.eff))
                    Button("Normal") { m.startLoops(.normal) }.buttonStyle(Pill(tint: Palette.perf))
                    Button("Fill all") { m.startLoops(.fill) }.buttonStyle(Pill(tint: pal.ink))
                }
                if m.loopsRunning > 0 {
                    Button("Stop loops") { m.stopLoops() }.buttonStyle(Pill(tint: Color(hex: 0xE5484D)))
                }
            }
        }
    }
}

// MARK: - Processes

struct ProcessList: View {
    @EnvironmentObject var m: Monitor
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let pal = Palette(scheme)
        Card(padding: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Text(heading).font(.system(size: 15, weight: .semibold))
                    ModeSwitch()
                    Spacer()
                    SearchField()
                }
                .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 6)
                FilterChips().padding(.horizontal, 16).padding(.bottom, 8)
                row(name: "Process", pid: m.treeMode ? "PID / count" : "PID", cpu: nil, qos: nil, cluster: nil, header: true, selected: false, pal)
                Divider().overlay(pal.line)
                if m.treeMode {
                    if !m.search.isEmpty && m.treeRows.isEmpty {
                        Text("Nothing matches \u{201C}\(m.search)\u{201D}.").font(.system(size: 13)).foregroundStyle(pal.mute).padding(16)
                    } else if RenderMode.snapshot {
                        VStack(spacing: 0) { TreeList(limit: 12) }
                    } else {
                        ScrollView { LazyVStack(spacing: 0) { TreeList(limit: 400) } }
                    }
                } else if m.search.isEmpty == false && m.visibleRows.isEmpty {
                    Text("No running process matches \u{201C}\(m.search)\u{201D}.").font(.system(size: 13)).foregroundStyle(pal.mute).padding(16)
                } else if RenderMode.snapshot {
                    VStack(spacing: 0) { rows(pal, limit: 9) }
                } else {
                    ScrollView { LazyVStack(spacing: 0) { rows(pal, limit: 200) } }
                }
                Spacer(minLength: 0)
                Text(m.treeMode ? "Parent rows include everything under them. Split bars are measured for apps you run; other clusters are inferred from thread QoS."
                                : "Split bars are measured for apps you run; other clusters are inferred from thread QoS.")
                    .font(.system(size: 11)).foregroundStyle(pal.mute)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 8)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var heading: String {
        if !m.search.isEmpty { return "\(m.treeMode ? m.treeRows.count : m.visibleRows.count) matching" }
        return m.treeMode ? "Processes by app" : "Busiest processes"
    }

    @ViewBuilder private func rows(_ pal: Palette, limit: Int) -> some View {
        ForEach(m.visibleRows.prefix(limit)) { r in
            row(name: r.name, pid: "\(r.pid)", cpu: r.cpu, qos: r, cluster: r.dominant == .background ? .eff : .perf,
                header: false, selected: r.pid == m.selected, pal)
                .contentShape(Rectangle())
                .onTapGesture { m.selected = r.pid }
                .simultaneousGesture(TapGesture(count: 2).onEnded { openWindow(id: "inspector", value: r.pid) })
                .help("Double-click to inspect")
        }
    }

    private func row(name: String, pid: String, cpu: Double?, qos: ProcRow?, cluster: Cluster?, header: Bool, selected: Bool, _ pal: Palette) -> some View {
        HStack(spacing: 12) {
            Group {
                if header { Color.clear.frame(height: 1) } else {
                    Button { m.togglePin(name: name) } label: {
                        Image(systemName: m.isPinned(name: name) ? "pin.fill" : "pin")
                            .foregroundStyle(m.isPinned(name: name) ? Palette.perf : pal.mute.opacity(0.6))
                    }
                    .buttonStyle(.plain).help(m.isPinned(name: name) ? "Unpin \(name)" : "Pin \(name)")
                }
            }
            .frame(width: 14)
            Text(name).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            Text(pid).monospacedDigit().foregroundStyle(pal.mute).frame(width: m.treeMode ? 96 : 60, alignment: .trailing)
            Group {
                if let cpu {
                    HStack(spacing: 6) {
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(pal.well)
                                Capsule().fill(pal.ink.opacity(0.6)).frame(width: g.size.width * min(1, cpu / 100))
                            }
                        }
                        .frame(width: 44, height: 5)
                        Text(String(format: "%.1f%%", cpu)).monospacedDigit().frame(width: 52, alignment: .trailing)
                    }
                } else { Text("CPU").frame(width: 102, alignment: .trailing) }
            }
            .frame(width: 102, alignment: .trailing)
            Text(qos.map { $0.gpu >= 0.1 ? String(format: "%.1f%%", $0.gpu) : "–" } ?? "GPU")
                .monospacedDigit().foregroundStyle(qos.map { $0.gpu >= 0.1 } ?? false ? pal.ink : pal.mute)
                .frame(width: 50, alignment: .trailing)
            Group {
                if let q = qos {
                    HStack(spacing: 4) {
                        QoSTag(q: q.dominant)
                        if q.isMixed { Text("+mix").font(.system(size: 10)).foregroundStyle(pal.mute) }
                    }
                } else { Text("Busy threads' QoS") }
            }
            .frame(width: m.treeMode ? 150 : 160, alignment: .leading)
            Group {
                if let share = qos?.superShare {
                    SplitMini(share: share)
                } else if let c = cluster {
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 2).fill(Palette.cluster(c)).frame(width: 8, height: 8)
                        Text(c == .eff ? "\(m.info.lowName) only" : "\(m.info.perfName) first")
                    }
                } else { Text("Cluster") }
            }
            .frame(width: 130, alignment: .leading)
        }
        .font(.system(size: header ? 11 : 13, weight: header ? .medium : .regular))
        .foregroundStyle(header ? pal.mute : pal.ink)
        .padding(.horizontal, 16)
        .padding(.vertical, header ? 6 : 7)
        .background(selected ? Palette.cluster(cluster ?? .perf).opacity(0.12) : .clear)
    }
}

struct Pill: ButtonStyle {
    let tint: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 10).padding(.vertical, 6)
            .foregroundStyle(tint)
            .background(tint.opacity(configuration.isPressed ? 0.26 : 0.13), in: Capsule())
            .contentShape(Capsule())
            .focusEffectDisabled()
    }
}

struct QoSTag: View {
    let q: QoS
    var body: some View {
        let c = Palette.qos(q)
        Text(q.label)
            .font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, 7).padding(.vertical, 2)
            .foregroundStyle(c)
            .background(c.opacity(0.14), in: Capsule())
    }
}

struct WhyCard: View {
    @EnvironmentObject var m: Monitor
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        let pal = Palette(scheme)
        Card {
            VStack(alignment: .leading, spacing: 10) {
                Text("Why it runs there").font(.system(size: 12)).foregroundStyle(pal.mute)
                if m.treeMode, let n = m.selectedTreeNode, n.kind != .proc {
                    NodeWhy(n: n)
                } else if let r = m.selectedProc {
                    HStack {
                        Text(r.name).font(.system(size: 17, weight: .semibold)).lineLimit(1)
                        Spacer()
                        Button("Inspect") { openWindow(id: "inspector", value: r.pid) }.buttonStyle(Pill(tint: Palette.eff))
                        Button(m.isPinned(name: r.name) ? "Unpin" : "Pin") { m.togglePin(name: r.name) }.buttonStyle(Pill(tint: Palette.perf))
                    }
                    Text("PID \(r.pid) · \(String(format: "%.1f", r.cpu))% CPU").font(.system(size: 12)).foregroundStyle(pal.mute)
                    QoSTag(q: r.dominant)
                    Text(r.mixDescription + " " + r.dominant.why).lineLimit(6).font(.system(size: 13)).foregroundStyle(pal.ink.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Select a process to see which cluster macOS gives it and why.").font(.system(size: 13))
                }
            }
        }
    }
}

// MARK: - Menu bar

struct MenuBarLabel: View {
    @EnvironmentObject var m: Monitor
    @AppStorage(Pref.menuStyle) private var style = "both"
    var body: some View {
        switch style {
        case "icon": Image(systemName: "cpu")
        case "super": Text("S \(Int(m.load(.perf).rounded()))%").monospacedDigit()
        default: Text("S \(Int(m.load(.perf).rounded()))%  E \(Int(m.load(.eff).rounded()))%").monospacedDigit()
        }
    }
}

struct MenuPanel: View {
    @EnvironmentObject var m: Monitor
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let pal = Palette(scheme)
        VStack(alignment: .leading, spacing: 12) {
            Text(m.info.chip).font(.system(size: 13, weight: .semibold))
            ForEach(m.info.levels, id: \.index) { levelRow($0, pal) }
            HStack {
                Text("GPU").font(.system(size: 12))
                Spacer()
                Text(m.snap.gpuUtil.map { "\(Int($0))%" } ?? "–").font(.system(size: 12, weight: .semibold)).monospacedDigit()
            }
            HStack {
                Text("Chip temperature").font(.system(size: 12))
                Spacer()
                Text(celsius(m.snap.temps.chipMax)).font(.system(size: 12, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(heat(m.snap.temps.chipMax ?? 0))
            }
            HStack {
                Text("Thermal pressure").font(.system(size: 12))
                Spacer()
                Text(m.snap.thermal.label).font(.system(size: 12, weight: .semibold))
            }
            ForEach(m.snap.focus.filter(\.running)) { f in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Image(systemName: "pin.fill").font(.system(size: 10)).foregroundStyle(Palette.perf)
                        Text(f.title).font(.system(size: 12)).lineLimit(1)
                        if f.isApp && f.pids > 1 { Text("· \(f.pids)").font(.system(size: 12)).foregroundStyle(pal.mute) }
                        Spacer()
                        Text([String(format: "%.0f%%", f.cpu), f.watts.map { String(format: "%.1f W", $0) }].compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: 12, weight: .semibold)).monospacedDigit()
                    }
                    if let share = f.superShare {
                        GeometryReader { g in
                            HStack(spacing: 1) {
                                Rectangle().fill(Palette.perf).frame(width: max(0, (g.size.width - 1) * share))
                                Rectangle().fill(Palette.eff)
                            }
                            .clipShape(Capsule())
                        }
                        .frame(height: 4).padding(.leading, 16)
                    }
                }
            }
            Text(m.cooling.throttling ? m.cooling.headline : m.insight.title).font(.system(size: 12)).foregroundStyle(pal.mute)
            Divider()
            HStack {
                Button("Open Core Monitor") {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                .buttonStyle(Pill(tint: pal.ink))
                Button("Chip view") { openWindow(id: "chip"); NSApp.activate(ignoringOtherApps: true) }.buttonStyle(Pill(tint: pal.mute))
                SettingsLink { Text("Settings") }.buttonStyle(Pill(tint: pal.mute))
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }.buttonStyle(Pill(tint: pal.mute))
            }
        }
        .padding(14)
        .frame(width: 280)
    }

    private func levelRow(_ l: CoreLevel, _ pal: Palette) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                RoundedRectangle(cornerRadius: 2).fill(Palette.level(l)).frame(width: 8, height: 8)
                Text(l.name).font(.system(size: 12))
                Spacer()
                Text("\(Int(m.load(level: l.index).rounded()))%" + (m.mhz(level: l.index).map { " · \(ghz($0))" } ?? ""))
                    .font(.system(size: 12, weight: .semibold)).monospacedDigit()
            }
            HStack(spacing: 3) {
                ForEach(Array(m.ids(level: l.index)), id: \.self) { id in
                    let v = id < m.snap.loads.count ? m.snap.loads[id] : 0
                    RoundedRectangle(cornerRadius: 2).fill(Palette.level(l).opacity(0.15 + 0.85 * v / 100)).frame(height: 14)
                }
            }
        }
    }

    private func clusterRow(_ c: Cluster, _ name: String, _ pal: Palette) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                RoundedRectangle(cornerRadius: 2).fill(Palette.cluster(c)).frame(width: 8, height: 8)
                Text(name).font(.system(size: 12))
                Spacer()
                Text("\(Int(m.load(c).rounded()))% · \(ghz(m.mhz(c)))").font(.system(size: 12, weight: .semibold)).monospacedDigit()
            }
            HStack(spacing: 3) {
                ForEach(Array(m.ids(c)), id: \.self) { id in
                    let v = id < m.snap.loads.count ? m.snap.loads[id] : 0
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Palette.cluster(c).opacity(0.15 + 0.85 * v / 100))
                        .frame(height: 14)
                }
            }
        }
    }
}

// MARK: - App icon

struct AppIcon: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 230, style: .continuous).fill(Color(hex: 0x14171D))
            RoundedRectangle(cornerRadius: 70, style: .continuous).fill(Color(hex: 0x232833))
                .frame(width: 700, height: 700)
            HStack(spacing: 40) {
                Grid(horizontalSpacing: 24, verticalSpacing: 24) {
                    GridRow { tile(Palette.perf, 150, 150); tile(Palette.perf, 150, 150) }
                    GridRow { tile(Palette.perf, 150, 150); tile(Palette.perf.opacity(0.55), 150, 150) }
                }
                Grid(horizontalSpacing: 16, verticalSpacing: 16) {
                    GridRow { tile(Palette.eff, 70, 100); tile(Palette.eff.opacity(0.55), 70, 100) }
                    GridRow { tile(Palette.eff, 70, 100); tile(Palette.eff, 70, 100) }
                    GridRow { tile(Palette.eff.opacity(0.55), 70, 100); tile(Palette.eff, 70, 100) }
                }
            }
        }
        .frame(width: 1024, height: 1024)
    }
    private func tile(_ c: Color, _ w: CGFloat, _ h: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous).fill(c).frame(width: w, height: h)
    }
}
