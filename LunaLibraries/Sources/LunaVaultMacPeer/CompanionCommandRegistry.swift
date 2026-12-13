#if os(macOS)
import Foundation
import LunaVaultBEP

/// Bind handlers at app startup. Parsing must be side-effect free because both
/// reservation and submission (possibly after a restart) validate the input.
public struct CompanionCommandRegistry: Sendable {
    public struct Context: Sendable {
        public let id: UUID
        public let root: URL
        public let report: @Sendable (String) async -> Void
    }

    public struct Output: Sendable {
        public struct File: Sendable {
            let artifact: VaultMacCommand.Artifact
            let location: Location

            public init(artifact: VaultMacCommand.Artifact, path: String, stamp: String) {
                self.artifact = artifact
                self.location = Location(path: path, stamp: stamp)
            }
        }

        let text: String?
        let files: [File]

        public init(text: String? = nil, files: [File] = []) {
            self.text = text
            self.files = files
        }
    }

    /// Persist only a relative reference. A moved, replaced or edited file
    /// must never serve bytes for an earlier result.
    struct Location: Codable, Sendable {
        let path: String
        let stamp: String

        func open(in root: URL?) async throws -> FileHandle {
            guard let root else { throw VaultMacCommand.Failure("Select a folder in Luna Mac first.") }
            let directory = root.resolvingSymlinksInPath()
            try await CompanionFileAccess.shared.checkDirectory(directory)
            let input = try CompanionCommandFiles(directory).openFile(path)
            do {
                guard try CompanionCommandFiles.stamp(CompanionCommandFiles.info(input.fileDescriptor)) == stamp else {
                    throw VaultMacCommand.Failure("The output file changed on the Mac.")
                }
                return input
            } catch {
                try? input.close()
                throw error
            }
        }
    }

    typealias Invocation = @Sendable (Context) async throws -> Output
    private var handlers: [String: @Sendable ([String]) throws -> Invocation] = [:]

    public init() {}

    public mutating func register<Input: Sendable>(
        _ name: String, parse: @escaping @Sendable ([String]) throws -> Input,
        run: @escaping @Sendable (Input, Context) async throws -> Output
    ) {
        precondition(!name.isEmpty && !name.contains(where: \.isWhitespace) && !name.utf8.contains(0))
        precondition(handlers[name] == nil, "Duplicate Mac command: \(name)")
        handlers[name] = { arguments in
            let input = try parse(arguments)
            return { context in try await run(input, context) }
        }
    }

    func prepare(_ command: String, arguments: [String] = []) throws -> Invocation {
        guard let invocation = try prepareIfRegistered(command, arguments: arguments) else {
            throw VaultMacCommand.Failure("Unknown Mac command.")
        }
        return invocation
    }

    /// Only an unknown first word allows Bash fallback. A registered handler
    /// owns the input even if its arguments fail validation.
    func prepareIfRegistered(_ command: String, arguments: [String] = []) throws -> Invocation? {
        let parts = command.split(whereSeparator: \.isWhitespace)
        guard let name = parts.first, let handler = handlers[String(name)] else { return nil }
        guard command.utf8.count + arguments.reduce(0, { $0 + 1 + $1.utf8.count }) <= 4096,
              !command.utf8.contains(0), !arguments.contains(where: { $0.utf8.contains(0) }) else {
            throw VaultMacCommand.Failure("The Mac command is too long or invalid.")
        }
        return try handler(parts.dropFirst().map(String.init) + arguments)
    }
}
#endif
