import Darwin
import Foundation

struct CLIError: Error, Encodable {
    struct Candidate: Encodable {
        let pid: pid_t
        let name: String
    }

    let code: String
    let message: String
    let candidates: [Candidate]?
    var exitCode: Int32 { code == "invalid_arguments" ? 2 : 1 }

    init(_ code: String, _ message: String, candidates: [Candidate]? = nil) {
        self.code = code
        self.message = message
        self.candidates = candidates
    }
}

/// Encodes unknown readings as explicit JSON nulls.
struct CLIValue<Value: Codable>: Codable {
    let value: Value?
    init(_ value: Value?) { self.value = value }

    init(from decoder: Decoder) throws {
        let field = try decoder.singleValueContainer()
        value = field.decodeNil() ? nil : try field.decode(Value.self)
    }

    func encode(to encoder: Encoder) throws {
        var field = encoder.singleValueContainer()
        try field.encode(value)
    }
}

enum CLI {
    static let commands: Set<String> = ["inspect", "status", "top", "watch", "compare", "--help", "-h"]
    static let help = """
    Coresor — Apple silicon telemetry

      coresor status [--seconds N] [--json]
      coresor top [--sort cpu|gpu|power|memory] [--name FILTER] [--limit N] [--seconds N] [--json]
      coresor inspect (--pid PID | --name NAME) [--seconds N] [--json]
      coresor watch (--app NAME | --pid PID) [--seconds N] [--interval N] [--jsonl]
      coresor compare BEFORE.jsonl AFTER.jsonl [--before-units N --after-units N] [--json]
    """

    static func run(_ arguments: [String]) -> Int32 {
        guard let command = arguments.first, command != "--help", command != "-h" else {
            print(help)
            return 0
        }
        if command == "inspect" { return InspectCommand.run(arguments) }
        let args = Array(arguments.dropFirst())
        let json = args.contains("--json") || args.contains("--jsonl")
        if commands.contains(command), args == ["--help"] || args == ["-h"] {
            print(help)
            return 0
        }
        do {
            if command == "compare" {
                try CompareCommand.run(args)
                return 0
            }
            guard commands.contains(command) else { throw CLIError("invalid_arguments", help) }
            guard sysctlInt("hw.optional.arm64") == 1 else {
                throw CLIError("unsupported_hardware", "Coresor requires an Apple silicon Mac.")
            }
            switch command {
            case "status": try StatusCommand.run(args)
            case "top": try TopCommand.run(args)
            case "watch": try WatchCommand.run(args)
            default: throw CLIError("invalid_arguments", help)
            }
            return 0
        } catch {
            return fail(error, json: json)
        }
    }

    static func fail(_ error: Error, json: Bool) -> Int32 {
        struct Envelope: Encodable {
            let schemaVersion = 1
            let error: CLIError
        }
        let failure = error as? CLIError ?? CLIError("internal_error", error.localizedDescription)
        if json, (try? writeJSON(Envelope(error: failure))) != nil { return failure.exitCode }
        FileHandle.standardError.write(Data("coresor: \(failure.message)\n".utf8))
        return failure.exitCode
    }

    static func writeJSON(_ report: some Encodable) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        var data = try encoder.encode(report)
        data.append(0x0A)
        FileHandle.standardOutput.write(data)
    }

    static func display(_ value: String) -> String {
        value.components(separatedBy: .controlCharacters).joined()
    }

    static func number(_ value: Double?, _ suffix: String = "", digits: Int = 1) -> String {
        value.map { String(format: "%.*f", digits, $0) + suffix } ?? "—"
    }

    static func elapsed(since start: DispatchTime) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e9
    }
}

struct CLIArguments {
    let values: [String: String]
    let flags: Set<String>
    let positional: [String]

    init(_ args: [String], values keys: Set<String>, flags allowed: Set<String>, positions: Int = 0) throws {
        var values: [String: String] = [:], flags: Set<String> = [], positional: [String] = []
        var input = args.makeIterator()
        while let key = input.next() {
            if keys.contains(key), values[key] == nil, let value = input.next(),
               !value.isEmpty, !value.hasPrefix("--") {
                values[key] = value
            } else if allowed.contains(key), flags.insert(key).inserted {
                continue
            } else if !key.hasPrefix("-"), !keys.contains(key), positional.count < positions {
                positional.append(key)
            } else {
                throw CLIError("invalid_arguments", "Invalid or duplicate argument: \(CLI.display(key)).\n\(CLI.help)")
            }
        }
        guard positional.count == positions else { throw CLIError("invalid_arguments", CLI.help) }
        self.values = values
        self.flags = flags
        self.positional = positional
    }

    func integer(_ key: String, default fallback: Int, range: ClosedRange<Int>) throws -> Int {
        guard let value = values[key] else { return fallback }
        guard let result = Int(value), range.contains(result) else {
            throw CLIError("invalid_arguments", "\(key) must be an integer in \(range.lowerBound)...\(range.upperBound).")
        }
        return result
    }
}
