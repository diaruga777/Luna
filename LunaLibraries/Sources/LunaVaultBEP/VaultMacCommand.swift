import Foundation

public enum VaultMacCommand {
    public static let folder = "luna-vault-command-v1"
    public static let inputFolder = "luna-vault-command-input-v1"
    public static let controlLimit = 192 * 1024
    public static let blockSize = 256 * 1024
    public static let inlineLimit = 48 * 1024
    public static let fileLimit: Int64 = 16 * 1024 * 1024 * 1024
    public static let slotLimit = 24
    public static let defaultWait = 30
    public static let maximumWait = 120

    public struct Failure: LocalizedError, Sendable {
        public let message: String
        public init(_ message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    public struct Input: Codable, Equatable, Sendable {
        public let id: UUID
        public let path: String
        public let size: Int64
        public let digest: Data

        public init(id: UUID, path: String, size: Int64, digest: Data) {
            self.id = id; self.path = path; self.size = size; self.digest = digest
        }
    }

    public struct Manifest: Codable, Equatable, Sendable {
        public let script: String
        public let arguments: [String]
        public let inputs: [Input]
        public let outputs: [String]

        public init(script: String, arguments: [String], inputs: [Input], outputs: [String]) {
            self.script = script; self.arguments = arguments; self.inputs = inputs; self.outputs = outputs
        }

        public func validate() throws {
            guard !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  script.utf8.count <= 64 * 1024, !script.utf8.contains(0),
                  arguments.count <= 128,
                  arguments.reduce(0, { $0 + $1.utf8.count }) <= 24 * 1024,
                  arguments.allSatisfy({ !$0.utf8.contains(0) }),
                  inputs.count <= slotLimit, outputs.count <= slotLimit,
                  Set(inputs.map(\.id)).count == inputs.count,
                  inputs.allSatisfy({ $0.size >= 0 && $0.size <= fileLimit && $0.digest.count == 32 }),
                  inputs.reduce(Int64(0), { $0 + $1.size }) <= fileLimit
            else { throw Failure("The script, arguments or attachments exceed command limits or are invalid.") }
            try validatePaths(inputs.map(\.path))
            try validatePaths(outputs)
        }
    }

    public static func components(_ path: String) throws -> [String] {
        let components = path.components(separatedBy: "/")
        guard path.utf8.count <= 768, components.count <= 32,
              components.allSatisfy({
                  !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 255 &&
                  !$0.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
              }) else { throw Failure("Use a relative file path without empty, . or .. components.") }
        return components
    }

    // Conservatively use case-insensitive, canonically equivalent names on all
    // volumes. Also reject alternate spellings for a shared parent directory.
    public static func validatePaths(_ paths: [String]) throws {
        var nodes: [String: (spelling: String, file: Bool)] = [:]
        for path in paths {
            let parts = try components(path)
            var prefix = ""
            for (index, part) in parts.enumerated() {
                let key = prefix + "/" + part.precomposedStringWithCanonicalMapping
                    .folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
                    .precomposedStringWithCanonicalMapping
                let file = index == parts.count - 1
                if let old = nodes[key], old.file || file || !old.spelling.utf8.elementsEqual(part.utf8) {
                    throw Failure("Two command paths use the same name or overlap.")
                }
                nodes[key] = (part, file)
                prefix = key
            }
        }
    }

    public enum State: String, Codable, Sendable {
        case uploading, accepted, running, succeeded, failed, missingOutputs, cancelled, interrupted, limited
        public var isFinished: Bool {
            switch self {
            case .uploading, .accepted, .running: return false
            default: return true
            }
        }

        public var title: String {
            switch self {
            case .uploading: return "Uploading Inputs"
            case .accepted: return "Accepted"
            case .running: return "Running"
            case .succeeded: return "Finished"
            case .failed: return "Command Failed"
            case .missingOutputs: return "Missing Outputs"
            case .cancelled: return "Cancelled"
            case .interrupted: return "Interrupted"
            case .limited: return "Limit Reached"
            }
        }
    }

    public struct Artifact: Codable, Equatable, Identifiable, Sendable {
        public let id: UUID
        public let name: String
        public let size: Int64
        public let digest: Data
        public var available: Bool

        public init(id: UUID, name: String, size: Int64, digest: Data, available: Bool = true) {
            self.id = id; self.name = name; self.size = size; self.digest = digest; self.available = available
        }
    }

    public struct Snapshot: Codable, Sendable, Identifiable {
        public let id: UUID
        public let created: Date
        public var state: State = .uploading
        public var exitCode: Int32?
        public var signal: Int32?
        public var message: String?
        public var console = ""
        public var consoleTruncated = false
        public var consoleSize: Int64 = 0
        public var finalLine = ""
        public var resultText: String?
        public var artifacts: [Artifact] = []
        public var logs: [Artifact] = []
        public var missing: [String] = []

        public init(id: UUID, created: Date = Date()) { self.id = id; self.created = created }
    }

    public struct Terminal: Codable, Sendable, Identifiable {
        public let id: UUID
        public let ended: Bool

        public let message: String?

        public init(id: UUID, ended: Bool, message: String? = nil) {
            self.id = id
            self.ended = ended
            self.message = message
        }
    }

    public struct PathPage: Codable, Sendable {
        public let paths: [String]
        public let next: Int?

        public init(paths: [String], next: Int?) { self.paths = paths; self.next = next }
    }

    public enum Operation: Codable, Sendable {
        case probe
        case reserve(UUID, Manifest)
        // A separate operation keeps older companions from silently executing
        // a registered command as a script.
        case reserveAutomatic(UUID, Manifest)
        case reserveNamed(UUID, String)
        case submit(UUID)
        case status(UUID)
        case recent
        case cancel(UUID)
        case delete(UUID)
        case artifact(job: UUID, artifact: UUID, offset: Int64)
        case console(job: UUID, offset: Int64)
        case paths(prefix: String, offset: Int)
        case terminalStart(id: UUID, cols: Int, rows: Int)
        case terminalAttach(id: UUID, controller: UUID)
        case terminalStatus(UUID)
        case terminalRead(id: UUID, offset: Int64)
        case terminalWrite(id: UUID, controller: UUID, encoded: String)
        case terminalResize(id: UUID, controller: UUID, cols: Int, rows: Int)
        case terminalClose(UUID)
    }

    public struct Request: Codable, Sendable {
        public let generation: UUID?
        public let operation: Operation

        public init(generation: UUID?, operation: Operation) {
            self.generation = generation; self.operation = operation
        }

        public func encodedName() throws -> String {
            let data = try JSONEncoder().encode(self)
            guard data.count <= controlLimit else { throw Failure("The command request is too large.") }
            return data.base64EncodedString()
        }

        public init(wire request: BEPRequest) throws {
            guard request.offset == 0, request.size == 0, request.hash.isEmpty, !request.fromTemporary,
                  request.name.utf8.count <= (controlLimit + 2) / 3 * 4,
                  let bytes = Data(base64Encoded: request.name), bytes.count <= controlLimit
            else { throw Failure("Invalid command request.") }
            self = try JSONDecoder().decode(Self.self, from: bytes)
        }
    }

    public struct Reply: Codable, Sendable {
        public var generation: UUID?
        public var supportsAutomaticCommands: Bool?
        public var job: Snapshot?
        public var jobs: [Snapshot]?
        public var terminal: Terminal?
        public var paths: PathPage?
        public var error: String?
        public init() {}
    }

    public struct InputRange: Sendable {
        public let generation: UUID
        public let job: UUID
        public let input: UUID
        public let offset: Int64
        public let size: Int

        public init(generation: UUID, job: UUID, input: UUID, offset: Int64, size: Int) {
            self.generation = generation; self.job = job; self.input = input
            self.offset = offset; self.size = size
        }

        public var name: String { "\(generation)/\(job)/\(input)" }

        public init(wire request: BEPRequest) throws {
            let parts = request.name.split(separator: "/", omittingEmptySubsequences: false)
            guard !request.fromTemporary, request.hash.isEmpty, request.offset >= 0,
                  request.size > 0, request.size <= blockSize, parts.count == 3,
                  let generation = UUID(uuidString: String(parts[0])),
                  let job = UUID(uuidString: String(parts[1])),
                  let input = UUID(uuidString: String(parts[2]))
            else { throw Failure("Invalid attachment range.") }
            self.init(generation: generation, job: job, input: input, offset: request.offset, size: Int(request.size))
        }
    }

    // Binary replies begin with a tag and the SHA-256 of the returned bytes.
    // Errors share the control reply format and can never be read as a block.
    public static func block(_ data: Data) -> Data {
        Data([1]) + SHA256Digest.hash(data) + data
    }

    public static func readBlock(_ reply: Data) throws -> Data {
        if reply.first != 1, let error = try? JSONDecoder().decode(Reply.self, from: reply).error {
            throw Failure(error)
        }
        guard reply.first == 1, (33...(blockSize + 33)).contains(reply.count),
              SHA256Digest.hash(bytes: reply.dropFirst(33)) == reply.dropFirst().prefix(32)
        else { throw Failure("The Mac command transfer could not be verified.") }
        return Data(reply.dropFirst(33))
    }

    public static func quotePath(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
