import Darwin
import Foundation

enum InspectCommand {
    private static let help = """
    Usage: coresor inspect (--pid PID | --name NAME) [--seconds 1...60] [--json]

    Measure one running process. The default interval is 5 seconds.
    Use --json for one machine-readable result or error.
    """

    static func run(_ arguments: [String]) -> Int32 {
        let json = arguments.contains("--json")
        if arguments.isEmpty || arguments == ["--help"] || arguments == ["-h"]
            || arguments == ["inspect", "--help"] || arguments == ["inspect", "-h"] {
            print(help)
            return 0
        }

        do {
            guard sysctlInt("hw.optional.arm64") == 1 else {
                throw CLIError("unsupported_hardware", "Coresor requires an Apple silicon Mac.")
            }
            let report = try measure(Options(arguments))
            if json { try CLI.writeJSON(report) } else { print(report.summary) }
            return 0
        } catch {
            return CLI.fail(error, json: json)
        }
    }

    private struct Options {
        let pid: pid_t
        let seconds: Int

        init(_ arguments: [String]) throws {
            let usage = CLIError("invalid_arguments", help)
            guard arguments.first == "inspect" else { throw usage }
            var args = arguments.dropFirst().makeIterator()
            var pid: pid_t?
            var name: String?
            var seconds: Int?
            var json = false
            while let option = args.next() {
                switch option {
                case "--pid":
                    guard pid == nil, let value = args.next(), let parsed = pid_t(value), parsed > 0 else { throw usage }
                    pid = parsed
                case "--name":
                    guard name == nil, let value = args.next(), !value.isEmpty, !value.hasPrefix("--") else { throw usage }
                    name = value
                case "--seconds":
                    guard seconds == nil, let value = args.next(), let parsed = Int(value), (1...60).contains(parsed) else { throw usage }
                    seconds = parsed
                case "--json":
                    guard !json else { throw usage }
                    json = true
                default:
                    throw usage
                }
            }
            guard (pid == nil) != (name == nil) else { throw usage }
            if let pid {
                self.pid = pid
            } else if let name {
                let matches = listProcesses().filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
                    .sorted { $0.pid < $1.pid }
                guard let match = matches.first else {
                    throw CLIError("process_not_found", "No running process named \(CLI.display(name)).")
                }
                guard matches.count == 1 else {
                    throw CLIError("ambiguous_process", "Multiple processes match \(CLI.display(name)). Choose a PID.",
                                   candidates: matches.map { .init(pid: $0.pid, name: $0.name) })
                }
                self.pid = match.pid
            } else {
                throw usage
            }
            self.seconds = seconds ?? 5
        }
    }

    struct Identity: Equatable, Hashable {
        let startSeconds: UInt64
        let startMicroseconds: UInt64
        let name: String

        init?(_ pid: pid_t) {
            var info = proc_bsdinfo()
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
                    == MemoryLayout<proc_bsdinfo>.size, info.pbi_status != SZOMB else { return nil }
            self.startSeconds = info.pbi_start_tvsec
            self.startMicroseconds = info.pbi_start_tvusec
            self.name = withUnsafeBytes(of: info.pbi_comm) {
                String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
            }
        }
    }

    private struct Reading<Value: Encodable>: Encodable {
        enum Kind: String, Encodable { case measured, reported, inferred }

        let kind: Kind
        let source: String
        let value: Value?

        enum CodingKeys: String, CodingKey { case kind, source, value }

        func encode(to encoder: Encoder) throws {
            var fields = encoder.container(keyedBy: CodingKeys.self)
            try fields.encode(kind, forKey: .kind)
            try fields.encode(source, forKey: .source)
            try fields.encode(value, forKey: .value)
        }
    }

    private struct Report: Encodable {
        struct Target: Encodable {
            let pid: pid_t
            let name: String
        }

        struct Window: Encodable {
            let startedAt: Date
            let endedAt: Date
            let elapsedSeconds: Double
        }

        struct CPU: Encodable {
            let cpuTimeSeconds: Double
            let performanceClassCpuTimeSeconds: Double
            let energyJoules: Double
            let averagePowerWatts: Double
            let instructions: Double
            let cycles: Double
            var instructionsPerCycle: Double? { cycles > 0 ? instructions / cycles : nil }

            enum CodingKeys: String, CodingKey {
                case cpuTimeSeconds, performanceClassCpuTimeSeconds, energyJoules
                case averagePowerWatts, instructions, cycles, instructionsPerCycle
            }

            func encode(to encoder: Encoder) throws {
                var fields = encoder.container(keyedBy: CodingKeys.self)
                try fields.encode(cpuTimeSeconds, forKey: .cpuTimeSeconds)
                try fields.encode(performanceClassCpuTimeSeconds, forKey: .performanceClassCpuTimeSeconds)
                try fields.encode(energyJoules, forKey: .energyJoules)
                try fields.encode(averagePowerWatts, forKey: .averagePowerWatts)
                try fields.encode(instructions, forKey: .instructions)
                try fields.encode(cycles, forKey: .cycles)
                try fields.encode(instructionsPerCycle, forKey: .instructionsPerCycle)
            }
        }

        struct ThreadBucket: Encodable {
            let qos: String
            let count: Int
        }

        struct Thermals: Encodable {
            let start: String
            let end: String
        }

        let schemaVersion = 1
        let process: Target
        let window: Window
        let cpu: Reading<CPU>
        let memoryFootprintBytes: Reading<UInt64>
        let gpuTimeSeconds: Reading<Double>
        let threadQoS: Reading<[ThreadBucket]>
        let thermalPressure: Reading<Thermals>

        var summary: String {
            let displayName = process.name.components(separatedBy: .controlCharacters).joined()
            let cpuSummary: String
            if let counters = cpu.value {
                let ipc = counters.instructionsPerCycle.map { String(format: "%.2f", $0) } ?? "unavailable"
                cpuSummary = String(format: "CPU: %.3f s total, %.3f s performance class, %.3f J, %.3f W average, IPC %@",
                                    counters.cpuTimeSeconds, counters.performanceClassCpuTimeSeconds,
                                    counters.energyJoules, counters.averagePowerWatts, ipc)
            } else {
                cpuSummary = "CPU counters: unavailable"
            }
            let memory = memoryFootprintBytes.value.map { String(format: "%.2f MiB", Double($0) / 1_048_576) } ?? "unavailable"
            let gpu = gpuTimeSeconds.value.map { String(format: "%.3f s", $0) } ?? "unavailable"
            let qos = threadQoS.value?.map { "\($0.qos) \($0.count)" }.joined(separator: ", ") ?? "unavailable"
            let thermal = thermalPressure.value.map { "\($0.start) → \($0.end)" } ?? "unavailable"
            return """
            \(displayName) (PID \(process.pid))  \(String(format: "%.3f s", window.elapsedSeconds))
            \(cpuSummary)
            Memory footprint at end: \(memory)
            GPU time: \(gpu)
            Thread QoS at end (inferred): \(qos)
            System thermal pressure: \(thermal)
            """
        }
    }

    private static func measure(_ options: Options) throws -> Report {
        let pid = options.pid
        guard let identity = Identity(pid) else {
            if kill(pid, 0) == 0 || errno == EPERM {
                throw CLIError("process_unreadable", "macOS did not return a running process identity for PID \(pid).")
            }
            throw CLIError("process_not_found", "PID \(pid) is not running.")
        }

        let meter = PidMeter()
        let thermal = ThermalReader()
        let startPressure = thermal.level()
        let startGPU = GPUReader.cumulativeTimeNanoseconds(for: pid)
        let start = Date()
        let started = DispatchTime.now()
        _ = meter.sample([pid])

        Thread.sleep(forTimeInterval: Double(options.seconds))

        let endGPU = GPUReader.cumulativeTimeNanoseconds(for: pid)
        let stats = meter.sample([pid])[pid]
        let ended = DispatchTime.now()
        let end = Date()
        let endPressure = thermal.level()
        let threads = ownThreadGroups(pid)

        guard Identity(pid) == identity else {
            throw CLIError("process_changed", "PID \(pid) exited or changed identity during the sample.")
        }

        let elapsed = stats.flatMap { $0.wall > 0 ? $0.wall : nil }
            ?? Double(ended.uptimeNanoseconds - started.uptimeNanoseconds) / 1e9
        let cpu = stats.flatMap { sample -> Report.CPU? in
            guard sample.wall > 0 else { return nil }
            return Report.CPU(
                cpuTimeSeconds: sample.cpuNs / 1e9,
                performanceClassCpuTimeSeconds: sample.superNs / 1e9,
                energyJoules: sample.energyJ,
                averagePowerWatts: sample.energyJ / sample.wall,
                instructions: sample.instr,
                cycles: sample.cycles
            )
        }
        let gpu: Double?
        if let startGPU, let endGPU, endGPU >= startGPU {
            gpu = (endGPU - startGPU) / 1e9
        } else {
            gpu = nil
        }
        let qos = threads?.isEmpty == false
            ? threads?.map { Report.ThreadBucket(qos: $0.qos.label, count: $0.count) } : nil
        let pressure: Report.Thermals? = startPressure == .unknown && endPressure == .unknown
            ? nil : Report.Thermals(start: startPressure.label, end: endPressure.label)

        return Report(
            process: .init(pid: pid, name: identity.name),
            window: .init(startedAt: start, endedAt: end, elapsedSeconds: elapsed),
            cpu: .init(kind: .measured, source: "proc_pid_rusage_v6", value: cpu),
            memoryFootprintBytes: .init(kind: .measured, source: "proc_pid_rusage_v6", value: stats.flatMap { UInt64(exactly: $0.memMB * 1_048_576) }),
            gpuTimeSeconds: .init(kind: .measured, source: "AGXAccelerator.AppUsage", value: gpu),
            threadQoS: .init(kind: .inferred, source: "proc_pidinfo.thread_base_priority", value: qos),
            thermalPressure: .init(kind: .reported, source: "macOS.thermal_pressure", value: pressure)
        )
    }

}
