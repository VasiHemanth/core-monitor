import Darwin
import Foundation

struct CLIProcessRow: Encodable {
    let pid: pid_t
    let name: String
    let parentPID: pid_t
    let cpuPercent: CLIValue<Double>
    let cpuSource: String
    let cpuTimeSeconds: CLIValue<Double>
    let performanceClassCpuTimeSeconds: CLIValue<Double>
    let cpuEnergyJoules: CLIValue<Double>
    let cpuPowerWatts: CLIValue<Double>
    let gpuTimeSeconds: CLIValue<Double>
    let memoryFootprintBytes: CLIValue<Double>
}

struct CLIProcessInterval {
    let rows: [CLIProcessRow]
    let joined: [pid_t]
    let departed: [pid_t]
    let expected: Int
    let elapsedSeconds: Double
}

final class CLIProcessMeter {
    private let meter = PidMeter()
    private var previous: [pid_t: ProcRow] = [:]
    private var previousStarts: [pid_t: UInt64] = [:]
    private var previousGPU: [pid_t: Double] = [:]
    private var sampledAt = DispatchTime.now()

    func sample(_ rows: [ProcRow]) -> CLIProcessInterval {
        let elapsed = CLI.elapsed(since: sampledAt)
        sampledAt = DispatchTime.now()
        let counters = meter.sample(rows.map(\.pid))
        let starts = counters.mapValues(\.startAbsoluteTime)
        let gpu = GPUReader.readCounters() ?? [:]
        let current = Dictionary(uniqueKeysWithValues: rows.map { ($0.pid, $0) })
        let continued = Set(rows.compactMap { row -> pid_t? in
            guard let before = previous[row.pid] else { return nil }
            if let first = previousStarts[row.pid], let last = starts[row.pid] {
                return first == last ? row.pid : nil
            }
            return before.path == row.path && before.ppid == row.ppid ? row.pid : nil
        })
        let result = rows.map { row in
            let sample = counters[row.pid]
            let delta = sample.flatMap { $0.wall > 0 && continued.contains(row.pid) ? $0 : nil }
            let gpuSeconds: Double?
            if continued.contains(row.pid), let first = previousGPU[row.pid], let last = gpu[row.pid], last >= first {
                gpuSeconds = (last - first) / 1e9
            } else {
                gpuSeconds = nil
            }
            return CLIProcessRow(
                pid: row.pid, name: row.name, parentPID: row.ppid,
                cpuPercent: CLIValue(delta.map { $0.cpuNs / 1e7 / $0.wall } ?? (row.cpu.isFinite ? row.cpu : nil)),
                cpuSource: delta == nil ? "ps_recent_average" : "proc_pid_rusage_v6",
                cpuTimeSeconds: CLIValue(delta.map { $0.cpuNs / 1e9 }),
                performanceClassCpuTimeSeconds: CLIValue(delta.map { $0.superNs / 1e9 }),
                cpuEnergyJoules: CLIValue(delta.map(\.energyJ)),
                cpuPowerWatts: CLIValue(delta.map { $0.energyJ / $0.wall }),
                gpuTimeSeconds: CLIValue(gpuSeconds),
                memoryFootprintBytes: CLIValue(sample.map { $0.memMB * 1_048_576 })
            )
        }
        let joined = Set(current.keys).subtracting(continued).sorted()
        let departed = Set(previous.keys).subtracting(continued).sorted()
        let expected = continued.count + joined.count + departed.count
        previous = current
        previousStarts = starts
        previousGPU = gpu
        return CLIProcessInterval(rows: result, joined: joined, departed: departed, expected: expected,
                                  elapsedSeconds: elapsed)
    }
}

enum TopCommand {
    private enum Sort: String {
        case cpu, gpu, power, memory

        func value(_ process: CLIProcessRow) -> Double? {
            switch self {
            case .cpu: process.cpuPercent.value
            case .gpu: process.gpuTimeSeconds.value
            case .power: process.cpuPowerWatts.value
            case .memory: process.memoryFootprintBytes.value
            }
        }
    }

    private struct Report: Encodable {
        let kind = "top"
        let schemaVersion = 1
        let sort: String
        let elapsedSeconds: Double
        let processes: [CLIProcessRow]
    }

    static func run(_ args: [String]) throws {
        let options = try CLIArguments(args, values: ["--sort", "--name", "--limit", "--seconds"], flags: ["--json"])
        guard let sort = Sort(rawValue: options.values["--sort"] ?? "cpu") else {
            throw CLIError("invalid_arguments", "--sort must be cpu, gpu, power, or memory.")
        }
        let limit = try options.integer("--limit", default: 10, range: 1...100)
        let seconds = try options.integer("--seconds", default: 1, range: 1...60)
        let meter = CLIProcessMeter()
        func candidates() throws -> [ProcRow] {
            let rows = listProcesses()
            guard !rows.isEmpty else { throw CLIError("process_list_unavailable", "macOS returned no process list.") }
            if let name = options.values["--name"] { return rows.filter { $0.name.localizedCaseInsensitiveContains(name) } }
            return rows
        }
        _ = meter.sample(try candidates())
        Thread.sleep(forTimeInterval: Double(seconds))
        let sample = meter.sample(try candidates())
        let rows = sample.rows.sorted { first, second in
            let a = sort.value(first) ?? -.infinity
            let b = sort.value(second) ?? -.infinity
            return a == b ? first.pid < second.pid : a > b
        }
        let report = Report(sort: sort.rawValue, elapsedSeconds: sample.elapsedSeconds, processes: Array(rows.prefix(limit)))
        if options.flags.contains("--json") {
            try CLI.writeJSON(report)
            return
        }
        print("Processes by \(report.sort) · \(CLI.number(report.elapsedSeconds, " s"))")
        print("PID    CPU %    GPU s    CPU W    MiB    Process")
        for row in report.processes {
            let memory = row.memoryFootprintBytes.value.map { $0 / 1_048_576 }
            let columns = [
                String(row.pid), CLI.number(row.cpuPercent.value), CLI.number(row.gpuTimeSeconds.value, digits: 3),
                CLI.number(row.cpuPowerWatts.value, digits: 3), CLI.number(memory), CLI.display(row.name)
            ]
            print(columns.joined(separator: "\t"))
        }
    }
}
