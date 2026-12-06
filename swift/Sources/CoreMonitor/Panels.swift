import Charts
import SwiftUI

// MARK: - Settings keys

enum Pref {
    static let appearance = "appearance"   // "system" | "light" | "dark"
    static let interval = "interval"       // seconds between readings
    static let rows = "rows"               // processes listed when not searching
    static let loopSeconds = "loopSeconds" // load-test length
    static let menuStyle = "menuStyle"     // "both" | "super" | "icon"

    static func scheme(_ v: String) -> ColorScheme? { v == "light" ? .light : v == "dark" ? .dark : nil }
}

// MARK: - Cooling

struct CoolingCard: View {
    @EnvironmentObject var m: Monitor
    @Environment(\.colorScheme) private var scheme

    private func levelColor(_ l: ThermalLevel) -> Color {
        switch l {
        case .nominal: Color(hex: 0x30A46C)
        case .moderate: Color(hex: 0xE5A000)
        case .heavy: Color(hex: 0xF76B15)
        case .trapping, .sleeping: Color(hex: 0xE5484D)
        case .unknown: Color(hex: 0x7C8494)
        }
    }

    var body: some View {
        let pal = Palette(scheme)
        let t = m.snap.thermal
        Card {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("Cooling").font(.system(size: 15, weight: .semibold))
                    Spacer()
                    HStack(spacing: 5) {
                        Circle().fill(levelColor(t)).frame(width: 7, height: 7)
                        Text("Thermal pressure: \(t.label)").font(.system(size: 11, weight: .medium))
                    }
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(levelColor(t).opacity(0.13), in: Capsule())
                }
                TempStrip()
                Text(m.cooling.headline).font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(m.cooling.throttling ? Color(hex: 0xE5484D) : pal.ink)
                Text(m.cooling.detail).font(.system(size: 12)).foregroundStyle(pal.mute)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(m.info.isFanless ? "\(m.info.product) has no fan: cooling is passive, so heat shows up as lower clocks." : "\(m.info.product) has active cooling.")
                Divider().overlay(pal.line)
                HStack(spacing: 6) {
                    Text(m.loopsRunning > 0 ? "Load test running" : "Load test").font(.system(size: 12, weight: .semibold))
                    Spacer()
                    if m.loopsRunning > 0 {
                        Button("Stop") { m.stopLoops() }.buttonStyle(Pill(tint: Color(hex: 0xE5484D)))
                    } else {
                        Button("Background") { m.startLoops(.background) }.buttonStyle(Pill(tint: Palette.eff))
                        Button("Normal") { m.startLoops(.normal) }.buttonStyle(Pill(tint: Palette.perf))
                        Button("All") { m.startLoops(.fill) }.buttonStyle(Pill(tint: pal.ink))
                    }
                }
            }
        }
    }
}

// MARK: - Temperature

func celsius(_ v: Double?) -> String { v.map { String(format: "%.0f°C", $0) } ?? "–" }

/// Chip, SSD and battery temperatures with a short history of the hottest die sensor.
struct TempStrip: View {
    @EnvironmentObject var m: Monitor
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let pal = Palette(scheme)
        let t = m.snap.temps
        if t.chipMax != nil {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(celsius(t.chipMax)).font(.system(size: 24, weight: .bold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(heat(t.chipMax ?? 0))
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Chip, hottest of \(t.chipSensors) sensors").font(.system(size: 11)).foregroundStyle(pal.mute)
                        Text("Average \(celsius(t.chipAvg)) · SSD \(celsius(t.ssd)) · Battery \(celsius(t.battery))")
                            .font(.system(size: 11)).foregroundStyle(pal.mute)
                    }
                }
                Chart(m.histT) { p in
                    LineMark(x: .value("t", p.id), y: .value("°C", p.load)).foregroundStyle(heat(p.load))
                        .interpolationMethod(.monotone)
                }
                .chartYScale(domain: 30...105)
                .chartXScale(domain: max(0, (m.histT.last?.id ?? 0) - 179)...max(180, m.histT.last?.id ?? 0))
                .chartXAxis(.hidden)
                .chartYAxis { AxisMarks(values: [40, 70, 100]) { v in AxisGridLine().foregroundStyle(pal.line); AxisValueLabel { Text("\(v.as(Int.self) ?? 0)°").font(.system(size: 9)).foregroundStyle(pal.mute) } } }
                .frame(height: 32)
            }
        }
    }
}

/// Green to orange to red as the die heats up.
func heat(_ c: Double) -> Color {
    c < 60 ? Color(hex: 0x30A46C) : c < 80 ? Color(hex: 0xE5A000) : c < 95 ? Color(hex: 0xF76B15) : Color(hex: 0xE5484D)
}

// MARK: - Power

struct PowerCard: View {
    @EnvironmentObject var m: Monitor
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let pal = Palette(scheme)
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Text("Power").font(.system(size: 15, weight: .semibold))
                if let b = m.snap.battery {
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(b.percent)%").font(.system(size: 22, weight: .bold, design: .rounded)).monospacedDigit()
                        Text(batteryLine(b)).font(.system(size: 12)).foregroundStyle(pal.mute)
                        Spacer()
                    }
                    Text([b.healthPercent.map { "Maximum capacity \($0)%" } ?? b.rawPercent.map { "Estimated capacity \($0)%" },
                          b.condition, b.cycles.map { "\($0) cycles" }].compactMap { $0 }.joined(separator: " · "))
                        .font(.system(size: 11)).foregroundStyle(pal.mute)
                        .help(b.fullMAh.flatMap { f in b.designMAh.map { "Holds \(f) of \($0) mAh at full charge right now. macOS's maximum capacity uses its own battery model, so it reads higher." } } ?? "")

                }
                Divider().overlay(pal.line)
                Text(m.snap.awake.isEmpty ? "Nothing is holding your Mac awake." : "Holding your Mac awake")
                    .font(.system(size: 12, weight: .semibold))
                ForEach(m.snap.awake.prefix(4)) { h in
                    Button { openWindow(id: "inspector", value: h.pid) } label: {
                        HStack {
                            Text(h.name).font(.system(size: 12)).lineLimit(1)
                            Spacer()
                            Text(h.kinds.first ?? "").font(.system(size: 11)).foregroundStyle(pal.mute).lineLimit(1)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(h.reasons.joined(separator: ", "))
                }
            }
        }
    }

    private func batteryLine(_ b: BatteryInfo) -> String {
        var parts: [String] = []
        if b.charging { parts.append("charging") } else if b.onAC { parts.append("on power adapter") } else { parts.append("on battery") }
        if let mins = b.minutesLeft { parts.append("\(mins / 60) h \(mins % 60) min \(b.charging ? "to full" : "left")") }
        if let w = b.watts, w > 0.1, !b.onAC { parts.append(String(format: "drawing %.1f W", w)) }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Search

struct SearchField: View {
    @EnvironmentObject var m: Monitor
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let pal = Palette(scheme)
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(pal.mute)
            if RenderMode.snapshot {
                Text(m.search.isEmpty ? "Search all processes" : m.search)
                    .font(.system(size: 13)).foregroundStyle(m.search.isEmpty ? pal.mute : pal.ink)
                Spacer()
            } else {
                TextField("Search all processes", text: $m.search)
                    .textFieldStyle(.plain).font(.system(size: 13))
                if !m.search.isEmpty {
                    Button { m.search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(pal.mute)
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .frame(width: 240)
        .background(pal.well, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

// MARK: - Pinned processes

struct PinnedPanel: View {
    @EnvironmentObject var m: Monitor
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let pal = Palette(scheme)
        VStack(alignment: .leading, spacing: 10) {
            if m.snap.focus.isEmpty {
                Card {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Pinned").font(.system(size: 15, weight: .semibold))
                        Text("Pin an app from the list, like Blender, to measure how it uses the chip: its real split between \(m.info.perfName) and \(m.info.lowName.lowercased()) cores, its power draw and its memory.")
                            .font(.system(size: 12)).foregroundStyle(pal.mute).fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else if RenderMode.snapshot {
                VStack(spacing: 10) { ForEach(m.snap.focus.prefix(2)) { FocusCard(f: $0) } }
            } else {
                ScrollView { VStack(spacing: 10) { ForEach(m.snap.focus) { FocusCard(f: $0) } } }
            }
        }
    }
}

struct FocusCard: View {
    let f: FocusStats
    @EnvironmentObject var m: Monitor
    @Environment(\.colorScheme) private var scheme
    @State private var insideOpen = true

    var body: some View {
        let pal = Palette(scheme)
        Card(padding: 14) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "pin.fill").font(.system(size: 11)).foregroundStyle(Palette.perf)
                    Text(f.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    Spacer()
                    Text(f.running ? String(format: "%.0f%%", f.cpu) : "Not running")
                        .font(.system(size: f.running ? 20 : 12, weight: .bold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(f.running ? pal.ink : pal.mute)
                    Button { m.togglePin(f.key) } label: { Image(systemName: "pin.slash") }
                        .buttonStyle(.plain).foregroundStyle(pal.mute).help("Unpin")
                }
                if f.running {
                    Text(details).font(.system(size: 11)).foregroundStyle(pal.mute)
                    splitBar(pal)
                    HStack(spacing: 0) {
                        stat("Power", f.watts.map { String(format: "%.2f W", $0) } ?? "–", pal)
                        stat("Energy", String(format: f.energyJ < 100 ? "%.1f J" : "%.0f J", f.energyJ), pal)
                        stat("IPC", f.ipc.map { String(format: "%.2f", $0) } ?? "–", pal)
                    }
                    if !f.parts.isEmpty { inside(pal) }
                    history(pal)
                }
            }
        }
    }

    private var details: String {
        var parts = [f.scopeLabel]
        if let t = f.threads, t > 0 { parts.append("\(t) threads") }
        if let mb = f.memoryMB { parts.append(mb >= 1024 ? String(format: "%.1f GB", mb / 1024) : "\(Int(mb)) MB") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private func splitBar(_ pal: Palette) -> some View {
        if let share = f.superShare {
            VStack(alignment: .leading, spacing: 4) {
                GeometryReader { g in
                    HStack(spacing: 2) {
                        Rectangle().fill(Palette.perf).frame(width: max(0, (g.size.width - 2) * share))
                        Rectangle().fill(Palette.eff)
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 8)
                HStack {
                    Text("\(m.info.perfName) \(Int((share * 100).rounded()))%").foregroundStyle(Palette.perf)
                    Spacer()
                    Text("\(m.info.lowName) \(Int(((1 - share) * 100).rounded()))%").foregroundStyle(Palette.eff)
                }
                .font(.system(size: 11, weight: .semibold))
                Text(f.measuredPids < f.pids ? "Measured for \(f.measuredPids) of \(f.pids) processes" : "Measured CPU time per cluster")
                    .font(.system(size: 10)).foregroundStyle(pal.mute)
            }
        } else if !f.measured {
            Text("macOS only shares measured details for apps you run. This one shows thread QoS only.")
                .font(.system(size: 11)).foregroundStyle(pal.mute).fixedSize(horizontal: false, vertical: true)
        } else {
            Text("Idle: no CPU time in the last second.").font(.system(size: 11)).foregroundStyle(pal.mute)
        }
    }

    private func inside(_ pal: Palette) -> some View {
        let total = max(0.001, f.parts.reduce(0) { $0 + $1.cpu })
        return VStack(alignment: .leading, spacing: 5) {
            Button { insideOpen.toggle() } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                        .rotationEffect(.degrees(insideOpen ? 90 : 0))
                    Text("What's inside").font(.system(size: 12, weight: .semibold))
                    Text(f.partsLabel).font(.system(size: 11)).foregroundStyle(pal.mute)
                }
            }
            .buttonStyle(.plain)
            if insideOpen {
                GeometryReader { g in
                    HStack(spacing: 2) {
                        ForEach(f.parts) { p in
                            Rectangle().fill(Palette.qos(p.qos)).frame(width: max(2, (g.size.width - CGFloat(f.parts.count) * 2) * p.cpu / total))
                        }
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 6)
                ForEach(f.parts) { p in partRow(p, pal) }
            }
        }
        .padding(.top, 2)
    }

    private func partRow(_ p: FocusPart, _ pal: Palette) -> some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(Palette.qos(p.qos)).frame(width: 8, height: 8)
            Text(p.name).font(.system(size: 12)).lineLimit(1)
            Spacer(minLength: 4)
            Text(String(format: "%.1f%%", p.cpu)).font(.system(size: 12)).monospacedDigit()
            Text(p.watts.map { String(format: "%.1f W", $0) } ?? "").font(.system(size: 11)).foregroundStyle(pal.mute)
                .monospacedDigit().frame(width: 44, alignment: .trailing)
        }
    }

    private func stat(_ label: String, _ value: String, _ pal: Palette) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(.system(size: 10)).foregroundStyle(pal.mute)
            Text(value).font(.system(size: 13, weight: .semibold)).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func history(_ pal: Palette) -> some View {
        let pts: [FocusPoint] = m.focusHistory[f.key] ?? []
        let last = pts.last?.id ?? 0
        let lo = max(0, last - 59), hi = max(60, last + 1)
        return Chart {
            ForEach(pts) { p in
                let share = p.superShare ?? 0
                BarMark(x: .value("t", p.id), y: .value("Super", p.cpu * share)).foregroundStyle(Palette.perf)
                BarMark(x: .value("t", p.id), y: .value("Low", p.cpu * (1 - share))).foregroundStyle(Palette.eff)
            }
        }
        .chartXScale(domain: lo...hi)
        .chartXAxis(.hidden)
        .chartYAxis { AxisMarks(values: .automatic(desiredCount: 2)) { _ in AxisGridLine().foregroundStyle(pal.line) } }
        .frame(height: 34)
    }
}

// MARK: - Settings

struct SettingsView: View {
    @EnvironmentObject var m: Monitor
    @AppStorage(Pref.appearance) private var appearance = "system"
    @AppStorage(Pref.interval) private var interval = 1.0
    @AppStorage(Pref.rows) private var rows = 25
    @AppStorage(Pref.loopSeconds) private var loopSeconds = 60
    @AppStorage(Pref.menuStyle) private var menuStyle = "both"

    var body: some View {
        TabView {
            Form {
                Picker("Appearance", selection: $appearance) {
                    Text("Match macOS").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                .pickerStyle(.radioGroup)
                Picker("Menu bar shows", selection: $menuStyle) {
                    Text("Both clusters").tag("both")
                    Text("\(m.info.perfName) cluster only").tag("super")
                    Text("Icon only").tag("icon")
                }
            }
            .padding(20)
            .tabItem { Label("General", systemImage: "gearshape") }

            Form {
                Picker("Update every", selection: $interval) {
                    Text("0.5 s").tag(0.5)
                    Text("1 s").tag(1.0)
                    Text("2 s").tag(2.0)
                    Text("5 s").tag(5.0)
                }
                Picker("Processes listed", selection: $rows) {
                    Text("15").tag(15)
                    Text("25").tag(25)
                    Text("50").tag(50)
                }
                Picker("Load test runs for", selection: $loopSeconds) {
                    Text("30 s").tag(30)
                    Text("60 s").tag(60)
                    Text("2 min").tag(120)
                    Text("5 min").tag(300)
                }
                Text("Longer load tests show how clocks hold up as the chip warms.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .padding(20)
            .onChange(of: interval) { m.applySettings() }
            .onChange(of: rows) { m.applySettings() }
            .tabItem { Label("Monitoring", systemImage: "waveform.path.ecg") }

            ThisMacView()
                .tabItem { Label("This Mac", systemImage: "laptopcomputer") }
        }
        .frame(width: 520, height: 400)
        .preferredColorScheme(Pref.scheme(appearance))
    }
}

struct ThisMacView: View {
    @EnvironmentObject var m: Monitor
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let pal = Palette(scheme)
        let i = m.info
        VStack(alignment: .leading, spacing: 16) {
            section("Detected on this Mac", pal, [
                ("Model", i.product),
                ("Chip", i.chip),
                ("CPU", "\(i.cpuCores) cores: \(i.nPerf) \(i.perfName) + \(i.nEff) \(i.lowName.lowercased())"),
                ("\(i.perfName) cluster", [i.pMaxMHz.map { "up to \(ghz($0))" }, i.pL2MB.map { "\($0) MB L2" }].compactMap { $0 }.joined(separator: " · ")),
                ("\(i.lowName) cluster", [i.eMaxMHz.map { "up to \(ghz($0))" }, i.eL2MB.map { "\($0) MB L2" }].compactMap { $0 }.joined(separator: " · ")),
                ("GPU", i.gpuCores.map { "\($0) cores" } ?? "Unknown"),
                ("Memory", "\(i.memGB) GB unified"),
                ("Cooling", i.isFanless ? "Passive (no fan)" : "Fan"),
                ("macOS", i.os),
            ])
            section("Where the numbers come from", pal, [
                ("Core load", "Measured"),
                ("Clocks", m.snap.clocksAvailable ? "Measured (IOReport)" : "Not available"),
                ("Pinned apps", "Measured for apps you run"),
                ("Thermal pressure", m.snap.thermal == .unknown ? "Not available" : "Reported by macOS"),
                ("Total chip power", "Not available on this macOS"),
            ])
            Spacer(minLength: 0)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(pal.base)
        .foregroundStyle(pal.ink)
    }

    private func section(_ title: String, _ pal: Palette, _ rows: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(pal.mute)
            VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { n, r in
                    HStack {
                        Text(r.0).font(.system(size: 13))
                        Spacer()
                        Text(r.1).font(.system(size: 13, weight: .medium)).multilineTextAlignment(.trailing).textSelection(.enabled)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    if n < rows.count - 1 { Divider().overlay(pal.line) }
                }
            }
            .background(pal.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(pal.line))
        }
    }
}
