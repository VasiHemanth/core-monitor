import SwiftUI

/// List/Tree switch for the process panel.
struct ModeSwitch: View {
    @EnvironmentObject var m: Monitor
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let pal = Palette(scheme)
        HStack(spacing: 2) {
            seg("List", on: !m.treeMode, pal) { m.treeMode = false }
            seg("Tree", on: m.treeMode, pal) { m.treeMode = true }
        }
        .padding(2)
        .background(pal.well, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
    private func seg(_ t: String, on: Bool, _ pal: Palette, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Text(t).font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 12).padding(.vertical, 4)
                .foregroundStyle(on ? pal.ink : pal.mute)
                .background(on ? pal.card : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
    }
}

/// Measured split as a small bar, for rows we can read.
struct SplitMini: View {
    let share: Double
    @EnvironmentObject var m: Monitor
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let pal = Palette(scheme)
        VStack(alignment: .leading, spacing: 2) {
            GeometryReader { g in
                HStack(spacing: 1) {
                    Rectangle().fill(Palette.perf).frame(width: max(0, (g.size.width - 1) * share))
                    Rectangle().fill(Palette.eff)
                }
                .clipShape(Capsule())
            }
            .frame(height: 5)
            Text("\(m.info.perfName) \(Int((share * 100).rounded()))% · \(ChipNames.lowIsEfficiency ? "Eff" : "Perf") \(Int(((1 - share) * 100).rounded()))%")
                .font(.system(size: 10)).foregroundStyle(pal.mute).lineLimit(1)
        }
    }
}

struct TreeList: View {
    @EnvironmentObject var m: Monitor
    var limit: Int
    var body: some View {
        ForEach(m.treeRows.prefix(limit)) { TreeRowView(row: $0) }
    }
}

struct TreeRowView: View {
    let row: Monitor.TreeRow
    @EnvironmentObject var m: Monitor
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openWindow) private var openWindow

    private var n: TreeNode { row.node }

    var body: some View {
        let pal = Palette(scheme)
        let selected = m.selectedNode == n.id
        HStack(spacing: 12) {
            pin(pal).frame(width: 14)
            HStack(spacing: 6) {
                if n.isExpandable {
                    Button { m.toggleExpanded(n.id) } label: {
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold))
                            .rotationEffect(.degrees(row.isOpen ? 90 : 0))
                            .frame(width: 14, height: 14)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).foregroundStyle(pal.mute)
                    .help(row.isOpen ? "Collapse \(n.name)" : "Expand \(n.name)")
                } else {
                    Color.clear.frame(width: 14, height: 1)
                }
                Image(systemName: icon).font(.system(size: 11)).foregroundStyle(n.kind == .threads ? pal.mute : pal.ink.opacity(0.8))
                    .frame(width: 14)
                Text(n.name).lineLimit(1)
                    .fontWeight(row.depth == 0 ? .semibold : .regular)
                    .padding(.horizontal, row.isMatch ? 2 : 0)
                    .background(row.isMatch ? Color(hex: 0xE5A000).opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 3))
                if !n.note.isEmpty { Text(n.note).font(.system(size: 11)).foregroundStyle(pal.mute).lineLimit(1) }
                if row.isOpen && n.canLoadThreads && n.children.isEmpty {
                    Text("reading threads…").font(.system(size: 11)).foregroundStyle(pal.mute)
                }
            }
            .padding(.leading, CGFloat(row.depth) * 20)
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(n.countLabel).monospacedDigit().foregroundStyle(pal.mute).font(.system(size: 12)).lineLimit(1)
                .frame(width: 96, alignment: .trailing)
            HStack(spacing: 6) {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(pal.well)
                        Capsule().fill(pal.ink.opacity(0.6)).frame(width: g.size.width * min(1, n.cpu / 100))
                    }
                }
                .frame(width: 44, height: 5)
                Text(n.cpu >= 100 ? String(format: "%.0f%%", n.cpu) : String(format: "%.1f%%", n.cpu))
                    .monospacedDigit().frame(width: 52, alignment: .trailing)
            }
            .frame(width: 102, alignment: .trailing)
            Text(n.gpu >= 0.1 ? String(format: "%.1f%%", n.gpu) : "–").monospacedDigit()
                .foregroundStyle(n.gpu >= 0.1 ? pal.ink : pal.mute).frame(width: 50, alignment: .trailing)
            QoSTag(q: n.dominant).frame(width: 150, alignment: .leading)
            Group {
                if let share = n.superShare, n.kind != .threads {
                    SplitMini(share: share)
                } else {
                    let c: Cluster = n.dominant == .background ? .eff : .perf
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 2).fill(Palette.cluster(c)).frame(width: 8, height: 8)
                        Text(c == .eff ? "\(m.info.lowName) only" : "\(m.info.perfName) first")
                    }
                }
            }
            .frame(width: 130, alignment: .leading)
        }
        .font(.system(size: 13))
        .foregroundStyle(pal.ink)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(selected ? Palette.perf.opacity(0.10) : .clear)
        .overlay(alignment: .leading) { if selected { Rectangle().fill(Palette.perf).frame(width: 2) } }
        .contentShape(Rectangle())
        .onTapGesture { m.selectedNode = n.id; if let p = n.pid { m.selected = p } }
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            if n.kind != .threads, let p = n.pid ?? n.pids.first { openWindow(id: "inspector", value: p) }
        })
    }

    private var icon: String {
        switch n.kind {
        case .app: "app.badge"
        case .proc: "square"
        case .group: "square.stack"
        case .threads: "line.3.horizontal"
        }
    }

    @ViewBuilder private func pin(_ pal: Palette) -> some View {
        switch n.kind {
        case .threads:
            Color.clear.frame(height: 1)
        case .app:
            let appKey = PinKey.app(n.name)
            let mainName = n.children.first(where: { $0.kind == .proc })?.name ?? n.name
            let on = m.isPinned(appKey) || m.isPinned(name: n.name)
            if RenderMode.snapshot {
                Image(systemName: on ? "pin.fill" : "pin").foregroundStyle(on ? Palette.perf : pal.mute.opacity(0.6))
            } else {
                Menu {
                    Button(m.isPinned(appKey) ? "Unpin \(n.name)" : "Pin \(n.name) (all \(n.pids.count) process\(n.pids.count == 1 ? "" : "es"))") { m.togglePin(appKey) }
                    Button(m.isPinned(name: mainName) ? "Unpin only \(mainName)" : "Pin only \(mainName)") { m.togglePin(name: mainName) }
                } label: {
                    Image(systemName: on ? "pin.fill" : "pin").foregroundStyle(on ? Palette.perf : pal.mute.opacity(0.6))
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("Pin options")
            }
        case .proc, .group:
            let on = m.isPinned(name: n.name)
            Button { m.togglePin(name: n.name) } label: {
                Image(systemName: on ? "pin.fill" : "pin").foregroundStyle(on ? Palette.perf : pal.mute.opacity(0.6))
            }
            .buttonStyle(.plain).help(on ? "Unpin \(n.name)" : "Pin every process named \(n.name)")
        }
    }
}

/// Side card for a selected tree row that isn't a single process.
struct NodeWhy: View {
    let n: TreeNode
    @EnvironmentObject var m: Monitor
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let pal = Palette(scheme)
        let kind: String = switch n.kind {
        case .app: "App and everything it started"
        case .group: "Processes with the same name"
        case .threads: "Thread group"
        case .proc: "Process"
        }
        VStack(alignment: .leading, spacing: 10) {
            Text(kind).font(.system(size: 12)).foregroundStyle(pal.mute)
            HStack {
                Text(n.name).font(.system(size: 17, weight: .semibold)).lineLimit(1)
                Spacer()
                if n.kind == .app {
                    let k = PinKey.app(n.name)
                    Button(m.isPinned(k) ? "Unpin" : "Pin app") { m.togglePin(k) }.buttonStyle(Pill(tint: Palette.perf))
                } else if n.kind != .threads {
                    Button(m.isPinned(name: n.name) ? "Unpin" : "Pin") { m.togglePin(name: n.name) }.buttonStyle(Pill(tint: Palette.perf))
                }
            }
            Text([n.countLabel, String(format: "%.1f%% CPU", n.cpu), n.watts.map { String(format: "%.1f W", $0) }]
                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.system(size: 12)).foregroundStyle(pal.mute)
            QoSTag(q: n.dominant)
            Text(n.kind == .app
                 ? "Totals cover every process and thread under it. Pinning the app measures the whole tree, so its power and \(m.info.perfName)/efficiency split are for the app as a whole. " + n.dominant.why
                 : n.dominant.why)
                .font(.system(size: 13)).foregroundStyle(pal.ink.opacity(0.85)).lineLimit(7)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// All, Mine, System, Using GPU, Holding awake.
struct FilterChips: View {
    @EnvironmentObject var m: Monitor
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let pal = Palette(scheme)
        HStack(spacing: 6) {
            chip("all", "All", pal)
            chip("mine", "Mine", pal)
            chip("system", "System", pal)
            chip("gpu", "Using GPU", pal)
            chip("awake", m.snap.awake.isEmpty ? "Holding awake" : "Holding awake · \(m.snap.awake.count)", pal)
            Spacer()
        }
    }
    private func chip(_ id: String, _ label: String, _ pal: Palette) -> some View {
        let on = m.filter == id
        return Button { m.filter = id } label: {
            Text(label).font(.system(size: 11.5, weight: on ? .semibold : .regular))
                .padding(.horizontal, 10).padding(.vertical, 4)
                .foregroundStyle(on ? pal.ink : pal.mute)
                .background(on ? pal.line : pal.well, in: Capsule())
        }
        .buttonStyle(.plain).focusEffectDisabled()
    }
}
