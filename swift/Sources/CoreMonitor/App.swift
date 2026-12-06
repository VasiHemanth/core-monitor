import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { Monitor.shared.start() }
    }
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { Monitor.shared.stopLoops() }
    }
    // The menu bar item keeps running when the window closes.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

struct CoreMonitorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var monitor = Monitor.shared
    @AppStorage(Pref.appearance) private var appearance = "system"

    var body: some Scene {
        Window("Core Monitor", id: "main") {
            ContentView()
                .environmentObject(monitor)
                .frame(minWidth: 1100, minHeight: 860)
                .preferredColorScheme(Pref.scheme(appearance))
        }
        .defaultSize(width: 1220, height: 960)
        .windowStyle(.hiddenTitleBar)

        Window("Chip view", id: "chip") {
            ChipWindow()
                .environmentObject(monitor)
                .preferredColorScheme(Pref.scheme(appearance))
        }
        .defaultSize(width: 1120, height: 720)

        WindowGroup("Inspector", id: "inspector", for: Int32.self) { $pid in
            if let pid {
                InspectorView(pid: pid)
                    .environmentObject(monitor)
                    .preferredColorScheme(Pref.scheme(appearance))
            }
        }
        .defaultSize(width: 780, height: 640)

        MenuBarExtra {
            MenuPanel().environmentObject(monitor).preferredColorScheme(Pref.scheme(appearance))
        } label: {
            MenuBarLabel().environmentObject(monitor)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView().environmentObject(monitor)
        }
    }
}

/// `--snapshot <dir>` renders the window and menu panel to PNGs after a few live readings.
/// `--icon <file>` renders the app icon.
@MainActor
enum Snapshot2PNG {
    static func write<V: View>(_ view: V, _ path: String, scale: CGFloat = 2) {
        let r = ImageRenderer(content: view)
        r.scale = ProcessInfo.processInfo.environment["SNAPSCALE"].flatMap { Double($0) }.map { CGFloat($0) } ?? scale   // SNAPSCALE=2 for sharp marketing shots
        guard let img = r.nsImage, let tiff = img.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) else {
            print("render failed: \(path)"); return
        }
        try? png.write(to: URL(fileURLWithPath: path))
        print("wrote \(path)")
    }

    static func run(dir: String, seconds: Int) {
        RenderMode.snapshot = true
        let m = Monitor.shared
        let env = ProcessInfo.processInfo.environment
        if let pin = env["PIN"], !m.isPinned(pin) { m.togglePin(pin) }
        for id in (env["EXPAND"] ?? "").split(separator: ",").map(String.init) where !m.expanded.contains(id) { m.toggleExpanded(id) }
        if let sel = env["SELECT"] { m.selectedNode = sel }
        m.sampleNow(times: seconds)
        if let ip = env["INSPECT"], let pid = Int32(ip) {
            let model = InspectorModel(pid: pid)
            Thread.sleep(forTimeInterval: 1.2); model.refresh()
            for tab in ["Overview", "Threads", "Energy"] {
                write(InspectorView(model: model, tab: tab).environmentObject(m).frame(width: 780, height: 600).environment(\.colorScheme, .dark),
                      "\(dir)/inspector-\(tab.lowercased()).png", scale: 1)
            }
        }
        if env["CHIP"] != nil {
            write(ChipWindow().environmentObject(m).frame(width: 1120, height: 720).environment(\.colorScheme, .dark), "\(dir)/chip-plan.png", scale: 1)
            write(GPUPopover().environmentObject(m).environment(\.colorScheme, .dark).background(Color(hex: 0x1E2026)), "\(dir)/gpu-popover.png")
        }
        for scheme in [ColorScheme.light, .dark] {
            let name = scheme == .dark ? "dark" : "light"
            write(ContentView().environmentObject(m).frame(width: 1220, height: 960, alignment: .top).environment(\.colorScheme, scheme),
                  "\(dir)/window-\(name).png", scale: 1)
            write(ThisMacView().environmentObject(m).frame(width: 520, height: 520).environment(\.colorScheme, scheme),
                  "\(dir)/thismac-\(name).png", scale: 1)
            write(MenuPanel().environmentObject(m).environment(\.colorScheme, scheme)
                    .background(scheme == .dark ? Color(hex: 0x1E2026) : Color(hex: 0xF6F6F7)),
                  "\(dir)/menu-\(name).png")
        }
    }
}
