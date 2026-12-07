import Foundation

enum CompareCommand {
    private struct Record: Decodable {
        struct Hardware: Decodable {
            let thermalPressure: CLIValue<String>
        }

        let kind: String
        let schemaVersion: Int
        let captureID: UUID
        let sequence: Int
        let final: Bool
        let chip: String
        let macOSVersion: String
        let target: CaptureTarget
        let elapsedSeconds: Double
        let measurements: CaptureMeasurements
        let hardware: Hardware
    }

    private struct Capture {
        let frames: [Record]
        let first: Record
        var elapsedSeconds: Double { frames.reduce(0) { $0 + $1.elapsedSeconds } }
        var thermalLevels: [String] { Set(frames.compactMap(\.hardware.thermalPressure.value)).sorted() }

        init(_ path: String) throws {
            let invalid = CLIError("invalid_capture", "Invalid or incomplete Coresor capture: \(CLI.display(path)).")
            let url = URL(fileURLWithPath: path)
            let byteLimit = 32 * 1024 * 1024
            guard let properties = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  properties.isRegularFile == true, let count = properties.fileSize, count > 0, count <= byteLimit,
                  let file = try? FileHandle(forReadingFrom: url) else { throw invalid }
            defer { try? file.close() }
            guard let data = try file.read(upToCount: byteLimit + 1), data.count <= byteLimit else { throw invalid }
            let lines = data.split(separator: 0x0A)
            let decoder = JSONDecoder()
            guard !lines.isEmpty, lines.count <= 300,
                  let frames = try? lines.map({ try decoder.decode(Record.self, from: Data($0)) }),
                  let first = frames.first else { throw invalid }
            for (index, record) in frames.enumerated() {
                guard record.kind == "capture", record.schemaVersion == 1, record.captureID == first.captureID,
                      record.target == first.target, record.chip == first.chip, record.macOSVersion == first.macOSVersion,
                      record.sequence == index + 1, record.final == (index == frames.count - 1),
                      record.elapsedSeconds.isFinite, record.elapsedSeconds > 0, record.elapsedSeconds <= 86_400 else { throw invalid }
                let m = record.measurements
                for reading in [m.cpuTimeSeconds, m.performanceClassCpuTimeSeconds, m.cpuEnergyJoules,
                                m.gpuTimeSeconds, m.memoryFootprintBytes] {
                    guard reading.observedProcesses >= 0, reading.observedProcesses <= reading.expectedProcesses,
                          (reading.observedProcesses == 0) == (reading.value.value == nil),
                          reading.value.value.map({ $0.isFinite && (0...1e16).contains($0) }) ?? true else { throw invalid }
                }
            }
            self.frames = frames
            self.first = first
        }

        func metric(_ key: KeyPath<CaptureMeasurements, CaptureMetric>, peak: Bool = false) -> Metric {
            let reports = frames.map { $0.measurements[keyPath: key] }
            let values = reports.compactMap(\.value.value)
            let total = peak ? values.max() : values.isEmpty ? nil : values.reduce(0, +)
            let complete = reports.allSatisfy {
                $0.expectedProcesses > 0 && $0.observedProcesses == $0.expectedProcesses
            }
            return Metric(value: CLIValue(total), complete: complete)
        }
    }

    private struct Metric: Encodable {
        let value: CLIValue<Double>
        let complete: Bool

        func perUnit(_ units: Double) -> Metric {
            Metric(value: CLIValue(value.value.map { $0 / units }), complete: complete)
        }
    }

    private struct Change: Encodable {
        let before: Metric
        let after: Metric
        let difference: CLIValue<Double>
        let percentChange: CLIValue<Double>

        init(_ before: Metric, _ after: Metric, comparable: Bool) {
            self.before = before
            self.after = after
            if comparable, before.complete, after.complete, let a = before.value.value, let b = after.value.value {
                difference = CLIValue(b - a)
                percentChange = CLIValue(a == 0 ? nil : 100 * (b - a) / a)
            } else {
                difference = CLIValue(nil)
                percentChange = CLIValue(nil)
            }
        }
    }

    private struct Context: Encodable {
        let target: CaptureTarget
        let chip: String
        let macOSVersion: String
        let elapsedSeconds: Double
        let thermalLevels: [String]
        let workUnits: CLIValue<Double>
    }

    private struct Report: Encodable {
        let kind = "comparison"
        let schemaVersion = 1
        let before: Context
        let after: Context
        let cpuEnergyJoules: Change
        let cpuEnergyJoulesPerUnit: Change?
        let cpuTimeSeconds: Change
        let performanceClassCpuTimeSeconds: Change
        let gpuTimeSeconds: Change
        let peakObservedFootprintBytes: Change
        let warnings: [String]
    }

    static func run(_ args: [String]) throws {
        let options = try CLIArguments(args, values: ["--before-units", "--after-units"], flags: ["--json"], positions: 2)
        let beforeUnits = try units("--before-units", options: options)
        let afterUnits = try units("--after-units", options: options)
        guard (beforeUnits == nil) == (afterUnits == nil) else {
            throw CLIError("invalid_arguments", "Supply both --before-units and --after-units.")
        }
        let before = try Capture(options.positional[0]), after = try Capture(options.positional[1])
        let sameTarget = before.first.target == after.first.target
        let sameChip = before.first.chip == after.first.chip
        let sameOS = before.first.macOSVersion == after.first.macOSVersion
        let sameWindow = abs(before.elapsedSeconds - after.elapsedSeconds)
            <= max(0.1, 0.05 * max(before.elapsedSeconds, after.elapsedSeconds))
        let sameContext = sameTarget && sameChip && sameOS
        let equalWork = beforeUnits == afterUnits
        var warnings: [String] = []
        if !sameTarget { warnings.append("The captures use different target names or scopes.") }
        if !sameChip { warnings.append("The captures report different Apple silicon chips.") }
        if !sameOS { warnings.append("The captures report different macOS versions.") }
        if !sameWindow { warnings.append("The sampling windows differ by more than the allowed tolerance.") }
        if !equalWork { warnings.append("The supplied work counts differ. Use the energy-per-unit comparison.") }
        if before.thermalLevels != after.thermalLevels { warnings.append("System thermal pressure differed between captures.") }

        func change(_ key: KeyPath<CaptureMeasurements, CaptureMetric>, peak: Bool = false) -> Change {
            Change(before.metric(key, peak: peak), after.metric(key, peak: peak), comparable: sameContext && sameWindow && equalWork)
        }
        let energyPerUnit: Change?
        if let a = beforeUnits, let b = afterUnits {
            energyPerUnit = Change(before.metric(\.cpuEnergyJoules).perUnit(a), after.metric(\.cpuEnergyJoules).perUnit(b),
                                   comparable: sameContext)
        } else {
            energyPerUnit = nil
        }
        func context(_ capture: Capture, units: Double?) -> Context {
            Context(target: capture.first.target, chip: capture.first.chip, macOSVersion: capture.first.macOSVersion,
                    elapsedSeconds: capture.elapsedSeconds, thermalLevels: capture.thermalLevels, workUnits: CLIValue(units))
        }
        let report = Report(
            before: context(before, units: beforeUnits), after: context(after, units: afterUnits),
            cpuEnergyJoules: change(\.cpuEnergyJoules), cpuEnergyJoulesPerUnit: energyPerUnit,
            cpuTimeSeconds: change(\.cpuTimeSeconds), performanceClassCpuTimeSeconds: change(\.performanceClassCpuTimeSeconds),
            gpuTimeSeconds: change(\.gpuTimeSeconds), peakObservedFootprintBytes: change(\.memoryFootprintBytes, peak: true),
            warnings: warnings
        )
        if options.flags.contains("--json") {
            try CLI.writeJSON(report)
            return
        }
        print("\(CLI.display(report.before.target.name)) → \(CLI.display(report.after.target.name))")
        func printChange(_ name: String, _ metric: Change, divisor: Double = 1) {
            let first = CLI.number(metric.before.value.value.map { $0 / divisor }, digits: 3)
            let last = CLI.number(metric.after.value.value.map { $0 / divisor }, digits: 3)
            let delta = CLI.number(metric.difference.value.map { $0 / divisor }, digits: 3)
            let coverage = metric.before.complete && metric.after.complete ? "" : " (partial or unavailable)"
            print("\(name)  \(first) → \(last)  Δ \(delta)\(coverage)")
        }
        printChange("CPU energy (J)", report.cpuEnergyJoules)
        if let energyPerUnit { printChange("CPU energy per unit (J)", energyPerUnit) }
        printChange("CPU time (s)", report.cpuTimeSeconds)
        printChange("Performance-class CPU time (s)", report.performanceClassCpuTimeSeconds)
        printChange("GPU time (s)", report.gpuTimeSeconds)
        printChange("Peak observed footprint (MiB)", report.peakObservedFootprintBytes, divisor: 1_048_576)
        for warning in warnings { print("Note: \(warning)") }
    }

    private static func units(_ key: String, options: CLIArguments) throws -> Double? {
        guard let raw = options.values[key] else { return nil }
        guard let value = Int(raw), value > 0 else {
            throw CLIError("invalid_arguments", "\(key) must be a positive whole number.")
        }
        return Double(value)
    }
}
