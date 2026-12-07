import Darwin
import Foundation

struct CaptureTarget: Codable, Equatable {
    let scope: String
    let name: String
}

struct CaptureMetric: Codable {
    let value: CLIValue<Double>
    let observedProcesses: Int
    let expectedProcesses: Int

    init(_ values: [Double], expected: Int) {
        self.value = CLIValue(values.isEmpty ? nil : values.reduce(0, +))
        self.observedProcesses = values.count
        self.expectedProcesses = expected
    }
}

struct CaptureMeasurements: Codable {
    let cpuTimeSeconds: CaptureMetric
    let performanceClassCpuTimeSeconds: CaptureMetric
    let cpuEnergyJoules: CaptureMetric
    let gpuTimeSeconds: CaptureMetric
    let memoryFootprintBytes: CaptureMetric

    init(_ sample: CLIProcessInterval) {
        let rows = sample.rows
        cpuTimeSeconds = CaptureMetric(rows.compactMap(\.cpuTimeSeconds.value), expected: sample.expected)
        performanceClassCpuTimeSeconds = CaptureMetric(rows.compactMap(\.performanceClassCpuTimeSeconds.value), expected: sample.expected)
        cpuEnergyJoules = CaptureMetric(rows.compactMap(\.cpuEnergyJoules.value), expected: sample.expected)
        gpuTimeSeconds = CaptureMetric(rows.compactMap(\.gpuTimeSeconds.value), expected: sample.expected)
        memoryFootprintBytes = CaptureMetric(rows.compactMap(\.memoryFootprintBytes.value), expected: rows.count)
    }
}

enum WatchCommand {
    private struct Scope {
        let target: CaptureTarget
        let select: ([ProcRow]) -> [ProcRow]

        init(app name: String, rows: [ProcRow]) throws {
            let name = name.lowercased().hasSuffix(".app") ? String(name.dropLast(4)) : name
            let bundles = Set(rows.compactMap { appBundle($0.path) }).filter {
                bundleName($0).caseInsensitiveCompare(name) == .orderedSame
            }
            guard let bundle = bundles.first else {
                throw CLIError("process_not_found", "No running app named \(CLI.display(name)).")
            }
            guard bundles.count == 1 else {
                throw CLIError("ambiguous_process", "More than one app bundle matches \(CLI.display(name)). Use --pid.",
                               candidates: rows.filter { row in
                                   bundles.contains { row.path.hasPrefix($0 + "/Contents/MacOS/") }
                               }.map { .init(pid: $0.pid, name: $0.name) })
            }
            target = CaptureTarget(scope: "app", name: bundleName(bundle))
            select = { rows in
                let tree = buildTree(rows: rows, threads: [:], stats: [:])
                let c = tree.first { $0.id == "app:" + bundle }
                let pids = Set(c?.pids ?? [])
                return rows.filter { pids.contains($0.pid) || appBundle($0.path) == bundle }
            }
        }

        init(pid: pid_t, rows: [ProcRow]) throws {
            guard let root = rows.first(where: { $0.pid == pid }), let identity = InspectCommand.Identity(pid) else {
                throw CLIError("process_not_found", "PID \(pid) is not running or its identity is unavailable.")
            }
            target = CaptureTarget(scope: "process_tree", name: root.name)
            select = { rows in
                guard InspectCommand.Identity(pid) == identity else { return [] }
                let children = Dictionary(grouping: rows, by: \.ppid)
                var pending = [pid], included: Set<pid_t> = []
                while let next = pending.popLast() {
                    if included.insert(next).inserted { pending.append(contentsOf: (children[next] ?? []).map(\.pid)) }
                }
                return rows.filter { included.contains($0.pid) }
            }
        }
    }

    private struct Frame: Encodable {
        let kind = "capture"
        let schemaVersion = 1
        let captureID: UUID
        let sequence: Int
        let final: Bool
        let chip: String
        let macOSVersion: String
        let target: CaptureTarget
        let sampledAt: Date
        let elapsedSeconds: Double
        let members: [pid_t]
        let joined: [pid_t]
        let departed: [pid_t]
        let measurements: CaptureMeasurements
        let hardware: CLIHardware
    }

    static func run(_ args: [String]) throws {
        let options = try CLIArguments(args, values: ["--app", "--pid", "--seconds", "--interval"], flags: ["--jsonl"])
        let seconds = try options.integer("--seconds", default: 10, range: 1...300)
        let interval = try options.integer("--interval", default: 1, range: 1...60)
        guard (options.values["--app"] == nil) != (options.values["--pid"] == nil) else {
            throw CLIError("invalid_arguments", "watch requires exactly one of --app NAME or --pid PID.")
        }
        let initial = try processList()
        let scope: Scope
        if let name = options.values["--app"] {
            scope = try Scope(app: name, rows: initial)
        } else if let value = options.values["--pid"], let pid = pid_t(value), pid > 0 {
            scope = try Scope(pid: pid, rows: initial)
        } else {
            throw CLIError("invalid_arguments", "--pid must be a positive process ID.")
        }

        let members = scope.select(initial)
        guard !members.isEmpty else { throw CLIError("process_not_found", "The target stopped before sampling started.") }
        let sampler = Sampler()
        let meter = CLIProcessMeter()
        let captureID = UUID()
        _ = sampler.hardwareSnapshot()
        _ = meter.sample(members)
        let started = DispatchTime.now()
        var sequence = 0
        // Each deadline is relative to capture start, so work between frames does not accumulate drift.
        for step in stride(from: 0, to: seconds, by: interval) {
            let end = min(step + interval, seconds)
            let delay = Double(end) - CLI.elapsed(since: started)
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            sequence += 1
            let rows = scope.select(try processList())
            let sample = meter.sample(rows)
            let hardware = CLIHardware(sampler.hardwareSnapshot(), info: sampler.info, includeBattery: false)
            let frame = Frame(captureID: captureID, sequence: sequence, final: end == seconds,
                              chip: sampler.info.chip, macOSVersion: sampler.info.os, target: scope.target,
                              sampledAt: Date(), elapsedSeconds: sample.elapsedSeconds,
                              members: rows.map(\.pid).sorted(), joined: sample.joined, departed: sample.departed,
                              measurements: CaptureMeasurements(sample), hardware: hardware)
            if options.flags.contains("--jsonl") {
                try CLI.writeJSON(frame)
            } else {
                let joules = CLI.number(frame.measurements.cpuEnergyJoules.value.value, " J", digits: 3)
                let coverage = frame.measurements.cpuEnergyJoules
                let gpu = CLI.number(frame.measurements.gpuTimeSeconds.value.value, " GPU s", digits: 3)
                let thermal = frame.hardware.thermalPressure.value ?? "—"
                print("\(CLI.display(frame.target.name)) #\(frame.sequence)  \(joules)  \(gpu)  CPU coverage \(coverage.observedProcesses)/\(coverage.expectedProcesses)  \(thermal)")
                fflush(stdout)
            }
        }
    }

    private static func processList() throws -> [ProcRow] {
        let rows = listProcesses()
        guard !rows.isEmpty else { throw CLIError("process_list_unavailable", "macOS returned no process list.") }
        return rows
    }
}
