import Darwin
import Foundation

struct CLIHardware: Encodable {
    struct Core: Encodable {
        let id: Int
        let tier: CLIValue<String>
        let loadPercent: CLIValue<Double>
        let clockMHz: CLIValue<Double>
    }

    struct GPU: Encodable {
        let utilizationPercent: CLIValue<Double>
        let activeResidencyPercent: CLIValue<Double>
        let clockMHz: CLIValue<Double>
    }

    struct Battery: Codable {
        let chargePercent: Int
        let charging: Bool
        let onAC: Bool
        let dischargeWatts: CLIValue<Double>
    }

    let cores: [Core]
    let gpu: GPU
    let chipMaxCelsius: CLIValue<Double>
    let thermalPressure: CLIValue<String>
    let memoryPressure: CLIValue<String>
    let physicalMemoryBytes: CLIValue<Int>
    let swapUsedBytes: CLIValue<UInt64>
    let battery: CLIValue<Battery>

    init(_ snapshot: Snapshot, info: ChipInfo, includeBattery: Bool = true) {
        // The ECPU/PCPU mapping is established only for the two-tier layout with efficiency cores.
        let clocksMatchTopology = info.levels.count == 2 && info.levels.last?.isEfficiency == true
        let tiers = info.levels.flatMap { level in level.cpuIDs.map { ($0, level.name) } }
        let tierByCore = Dictionary(uniqueKeysWithValues: tiers)
        cores = (0..<max(info.cpuCores, snapshot.loads.count)).map { id in
            Core(id: id, tier: CLIValue(tierByCore[id]),
                 loadPercent: CLIValue(snapshot.loads.indices.contains(id) ? snapshot.loads[id] : nil),
                 clockMHz: CLIValue(clocksMatchTopology && snapshot.coreMHz.indices.contains(id) ? snapshot.coreMHz[id] : nil))
        }
        gpu = GPU(utilizationPercent: CLIValue(snapshot.gpuUtil), activeResidencyPercent: CLIValue(snapshot.gpuActive),
                  clockMHz: CLIValue(snapshot.gpuMHz))
        chipMaxCelsius = CLIValue(snapshot.temps.chipMax)
        thermalPressure = CLIValue(snapshot.thermal == .unknown ? nil : snapshot.thermal.label)
        memoryPressure = CLIValue(sysctlInt("kern.memorystatus_vm_pressure_level").flatMap {
            [1: "normal", 2: "warning", 4: "critical"][$0]
        })
        physicalMemoryBytes = CLIValue(sysctlInt("hw.memsize"))
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        swapUsedBytes = CLIValue(sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 ? swap.xsu_used : nil)
        battery = CLIValue(includeBattery ? readBattery().map {
            Battery(chargePercent: $0.percent, charging: $0.charging, onAC: $0.onAC, dischargeWatts: CLIValue($0.watts))
        } : nil)
    }
}

enum StatusCommand {
    private struct Report: Encodable {
        let kind = "status"
        let schemaVersion = 1
        let chip: String
        let macOSVersion: String
        let elapsedSeconds: Double
        let hardware: CLIHardware

        // Keep the per-core list directly accessible for scripts.
        func encode(to encoder: Encoder) throws {
            try hardware.encode(to: encoder)
            var fields = encoder.container(keyedBy: Keys.self)
            try fields.encode(kind, forKey: .kind)
            try fields.encode(schemaVersion, forKey: .schemaVersion)
            try fields.encode(chip, forKey: .chip)
            try fields.encode(macOSVersion, forKey: .macOSVersion)
            try fields.encode(elapsedSeconds, forKey: .elapsedSeconds)
        }

        enum Keys: String, CodingKey { case kind, schemaVersion, chip, macOSVersion, elapsedSeconds }
    }

    static func run(_ args: [String]) throws {
        let options = try CLIArguments(args, values: ["--seconds"], flags: ["--json"])
        let seconds = try options.integer("--seconds", default: 1, range: 1...60)
        let sampler = Sampler()
        _ = sampler.hardwareSnapshot()
        let started = DispatchTime.now()
        Thread.sleep(forTimeInterval: Double(seconds))
        let snapshot = sampler.hardwareSnapshot()
        let report = Report(chip: sampler.info.chip, macOSVersion: sampler.info.os,
                            elapsedSeconds: CLI.elapsed(since: started), hardware: CLIHardware(snapshot, info: sampler.info))
        if options.flags.contains("--json") {
            try CLI.writeJSON(report)
            return
        }
        print("\(report.chip) · macOS \(report.macOSVersion) · \(CLI.number(report.elapsedSeconds, " s"))")
        for level in sampler.info.levels {
            print(accent("\(level.name) cores", color: level.accentRGB))
            for core in report.hardware.cores where core.tier.value == level.name {
                let meter = accent(bar(core.loadPercent.value), color: level.accentRGB)
                print("  CPU \(core.id)  \(meter)  \(CLI.number(core.loadPercent.value, "%"))  \(CLI.number(core.clockMHz.value, " MHz", digits: 0))")
            }
        }
        for core in report.hardware.cores where core.tier.value == nil {
            print("  CPU \(core.id)  \(CLI.number(core.loadPercent.value, "%"))")
        }
        let gpu = report.hardware.gpu
        print("GPU  \(CLI.number(gpu.utilizationPercent.value, "%"))  \(CLI.number(gpu.clockMHz.value, " MHz", digits: 0))")
        print("Thermals  \(report.hardware.thermalPressure.value ?? "—")  \(CLI.number(report.hardware.chipMaxCelsius.value, " °C"))")
        let swap = report.hardware.swapUsedBytes.value.map { Double($0) / 1_073_741_824 }
        print("Memory pressure  \(report.hardware.memoryPressure.value ?? "—")  ·  Swap \(CLI.number(swap, " GiB"))")
        if let battery = report.hardware.battery.value { print("Battery  \(battery.chargePercent)%") }
    }

    private static func bar(_ percent: Double?) -> String {
        guard let percent, percent.isFinite else { return "············" }
        let filled = Int((max(0, min(100, percent)) * 0.12).rounded())
        return String(repeating: "█", count: filled) + String(repeating: "░", count: 12 - filled)
    }

    private static func accent(_ text: String, color: UInt32) -> String {
        let environment = ProcessInfo.processInfo.environment
        guard isatty(STDOUT_FILENO) == 1, environment["NO_COLOR"] == nil, environment["TERM"] != "dumb" else { return text }
        return "\u{001B}[38;2;\((color >> 16) & 255);\((color >> 8) & 255);\(color & 255)m\(text)\u{001B}[0m"
    }
}
