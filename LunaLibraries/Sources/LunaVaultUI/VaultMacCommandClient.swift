import CryptoKit
import Foundation
import LunaVaultBEP
import LunaVaultSync

public actor VaultMacCommandClient {
    typealias Command = VaultMacCommand

    public struct Source: Sendable {
        public let url: URL?
        public let data: Data?
        public init(url: URL?, data: Data? = nil) {
            self.url = url; self.data = data
        }
    }

    public struct Connection: Codable, Equatable, Sendable {
        public let mac: DeviceID
        public let generation: UUID
        var supportsAutomaticCommands: Bool?
        var isLocal: Bool { mac == VaultMacCommandClient.localMac }
    }

    private struct Slot: Codable {
        var name: String
        var path: String
        let id: UUID
        var input: Command.Input?
    }

    private struct Job: Codable {
        let mac: DeviceID
        var generation: UUID?
        var script: String
        var arguments: [String]
        var slots: [Slot]
        var outputs: [String]
        var snapshot: Command.Snapshot
        var offered = false
        var namedCommand: Bool?
        var preferMacCommand: Bool?

        func reservation(_ manifest: Command.Manifest) -> Command.Operation {
            if namedCommand == true { return .reserveNamed(snapshot.id, script) }
            if preferMacCommand == true { return .reserveAutomatic(snapshot.id, manifest) }
            return .reserve(snapshot.id, manifest)
        }

        var manifest: Command.Manifest? {
            let inputs = slots.compactMap(\.input)
            guard !script.isEmpty, inputs.count == slots.count else { return nil }
            return .init(script: script, arguments: arguments, inputs: inputs, outputs: outputs)
        }
    }

    public struct PendingInput: Sendable {
        public let slot: Int
        public let name: String
    }

    public struct Result: Codable, Sendable {
        public let snapshot: VaultMacCommand.Snapshot
        public let waitTimedOut: Bool
        public let files: [URL]
        public let connectionProblem: String?
    }

    private struct Transfer: Hashable {
        let job: UUID
        let item: UUID
    }

    private static let localMac = try! DeviceID(bytes: SHA256Digest.hash(Data("Luna Vault local shell".utf8)))
    private static let localGeneration = UUID(uuidString: "1A9BE066-EDB1-4972-B50F-D4044A8003BB")!
    public nonisolated let isDemo: Bool
    private let shell: VaultLocalShell
    private var localTerminal: (id: UUID, terminal: VaultLocalTerminal)?
    private var localRuns: [UUID: Task<Void, Never>] = [:]
    private let runtime: VaultConnectedRuntime
    private let root: URL
    private var transfers: Set<Transfer> = []
    private var staging: Set<Transfer> = []
    private static let diskReserve: Int64 = 256 * 1024 * 1024

    public init(runtime: VaultConnectedRuntime, shell: VaultLocalShell, demo: Bool = false,
                historyDirectory: URL? = nil) throws {
        self.runtime = runtime
        self.shell = shell
        isDemo = demo
        let directory = try historyDirectory ?? (demo ? runtime.store.rootURL : FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
        root = directory.appendingPathComponent("Mac Commands", isDirectory: true)
        try Self.createDirectory(root)
        var protected = root
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try protected.setResourceValues(values)
        let files = (try? FileManager.default.contentsOfDirectory(at: root,
            includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where UUID(uuidString: file.lastPathComponent) != nil {
            if let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               Date().timeIntervalSince(modified) > 7 * 24 * 3600 {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    /// Persist a stable ID and the expected slots before copying a provider's
    /// files or opening a network connection. Each completed slot is durable.
    public func create(script: String, arguments: [String], names: [String],
                       paths: [String], outputs: [String], preferMacCommand: Bool = false) async throws -> UUID {
        let mac = try await commandDestination()
        let id = UUID()
        guard paths.isEmpty || paths.count == names.count else {
            throw Command.Failure("Enter one input path per attached file, or leave input paths empty.")
        }
        let slots = names.enumerated().map { index, name in
            let basename = (name as NSString).lastPathComponent
            let path = paths.isEmpty || paths[index].isEmpty ? "\(index + 1)/\(basename)" : paths[index]
            return Slot(name: basename, path: path, id: UUID())
        }
        let validation = Command.Manifest(script: script, arguments: arguments,
            inputs: slots.map { .init(id: $0.id, path: $0.path, size: 0, digest: Data(repeating: 0, count: 32)) },
            outputs: outputs)
        try validation.validate()
        let job = Job(mac: mac, script: script, arguments: arguments, slots: slots,
                      outputs: outputs, snapshot: .init(id: id), preferMacCommand: preferMacCommand)
        _ = try Command.Request(generation: UUID(), operation: job.reservation(validation)).encodedName()
        try save(job)
        return id
    }

    public func create(command: String) async throws -> UUID {
        let mac = try await commandDestination()
        guard mac != Self.localMac else { throw Command.Failure("Pair with Luna Mac to run a Mac command.") }
        let id = UUID()
        let text = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 4096, !text.utf8.contains(0) else {
            throw Command.Failure("Enter a command of up to 4 KB.")
        }
        try save(.init(mac: mac, script: text, arguments: [], slots: [], outputs: [],
            snapshot: .init(id: id), namedCommand: true))
        return id
    }

    public func missingInputs(_ id: UUID) -> [PendingInput] {
        guard let job = try? load(id), job.snapshot.state == .uploading else { return [] }
        return job.slots.enumerated().compactMap { index, slot in
            hasInput(slot, job: id) ? nil : PendingInput(slot: index, name: slot.name)
        }
    }

    public func stage(_ source: Source, slot index: Int, in id: UUID) async throws {
        let job = try load(id)
        guard job.slots.indices.contains(index), job.snapshot.state == .uploading else {
            throw Command.Failure("This command can’t change its input files.")
        }
        let slot = job.slots[index]
        if hasInput(slot, job: id) { return }
        let key = Transfer(job: id, item: slot.id)
        guard staging.insert(key).inserted else { throw Command.Failure("That file is already being copied.") }
        defer { staging.remove(key) }
        let directory = jobURL(id).appendingPathComponent("Inputs", isDirectory: true)
        try Self.createDirectory(directory)
        let target = directory.appendingPathComponent(slot.id.uuidString)
        let partial = directory.appendingPathComponent(slot.id.uuidString + ".part")
        let available = try Self.freeBytes(directory)
        let preparation = Task.detached(priority: .userInitiated) {
            try Self.copy(source, to: partial, limit: min(available, Command.fileLimit))
        }
        defer { try? FileManager.default.removeItem(at: partial) }
        let (size, digest) = try await withTaskCancellationHandler {
            try await preparation.value
        } onCancel: { preparation.cancel() }
        try Task.checkCancellation()
        var current = try load(id)
        guard current.snapshot.state == .uploading else {
            throw Command.Failure("This command can’t change its input files.")
        }
        if let expected = current.slots[index].input {
            guard expected.size == size, expected.digest == digest else {
                throw Command.Failure("Choose the same file originally attached to this command.")
            }
        }
        let existing = current.slots.compactMap(\.input).filter { $0.id != slot.id }.reduce(Int64(0)) { $0 + $1.size }
        guard size <= Command.fileLimit - existing else { throw Command.Failure("The attached files exceed 16 GB.") }
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: partial, to: target)
        current.slots[index].input = .init(id: slot.id, path: slot.path, size: size, digest: digest)
        try save(current)
    }

    private static func copy(_ source: Source, to file: URL, limit: Int64) throws -> (Int64, Data) {
        try? FileManager.default.removeItem(at: file)
        guard FileManager.default.createFile(atPath: file.path, contents: nil,
                attributes: [.posixPermissions: 0o600]) else { throw Command.Failure("Vault couldn’t stage the input.") }
        let output = try FileHandle(forWritingTo: file)
        defer { try? output.close() }
        var hasher = SHA256()
        if let sourceURL = source.url {
            let access = sourceURL.startAccessingSecurityScopedResource()
            defer { if access { sourceURL.stopAccessingSecurityScopedResource() } }
            let values = try sourceURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw Command.Failure("Choose a regular file.")
            }
            if let size = values.fileSize, Int64(size) > limit { throw Command.Failure("Vault is low on space or this file exceeds 16 GB.") }
            let input = try FileHandle(forReadingFrom: sourceURL)
            defer { try? input.close() }
            var count: Int64 = 0
            while let bytes = try input.read(upToCount: 1 << 20), !bytes.isEmpty {
                try Task.checkCancellation()
                count += Int64(bytes.count)
                guard count <= limit else { throw Command.Failure("Vault is low on space or this file exceeds 16 GB.") }
                hasher.update(data: bytes)
                try output.write(contentsOf: bytes)
            }
            return (count, Data(hasher.finalize()))
        } else if let data = source.data, data.count <= limit {
            try Task.checkCancellation()
            try output.write(contentsOf: data)
            return (Int64(data.count), SHA256Digest.hash(data))
        }
        throw Command.Failure("Select the input file again in Vault.")
    }

    private func commandDestination() async throws -> DeviceID {
        do { return try await runtime.commandMac() }
        catch VaultSyncSessionError.notPaired { return Self.localMac }
    }

    public func connection(for job: UUID? = nil) async throws -> Connection {
        let mac: DeviceID
        if let job, (try? load(job).mac) == Self.localMac { mac = Self.localMac }
        else { mac = try await commandDestination() }
        if mac == Self.localMac { return .init(mac: mac, generation: Self.localGeneration) }
        let bytes = try await request(.probe, generation: nil, mac: mac)
        let reply = try Self.decode(bytes)
        guard let generation = reply.generation else { throw Command.Failure("The terminal is unavailable.") }
        return Connection(mac: mac, generation: generation, supportsAutomaticCommands: reply.supportsAutomaticCommands)
    }

    public func control(_ operation: VaultMacCommand.Operation, on connection: Connection) async throws -> VaultMacCommand.Reply {
        if connection.isLocal { return try await localControl(operation) }
        return try Self.decode(await request(operation, generation: connection.generation, mac: connection.mac))
    }

    public func bytes(_ operation: VaultMacCommand.Operation, on connection: Connection) async throws -> Data {
        if connection.isLocal { return try await localBytes(operation) }
        return try Command.readBlock(await request(operation, generation: connection.generation, mac: connection.mac))
    }

    private func request(_ operation: Command.Operation, generation: UUID?, mac: DeviceID) async throws -> Data {
        try Task.checkCancellation()
        let data = try await runtime.vaultCommand(.init(generation: generation, operation: operation), mac: mac) { [weak self] range, peer in
            guard let self else { throw CancellationError() }
            return try await self.provide(range, mac: peer)
        }
        try Task.checkCancellation()
        return data
    }

    private func provide(_ range: Command.InputRange, mac: DeviceID) throws -> Data {
        let job = try load(range.job)
        guard job.mac == mac, job.generation == range.generation, job.offered,
              job.snapshot.state == .uploading, let input = job.slots.compactMap(\.input).first(where: { $0.id == range.input }),
              range.offset <= input.size - Int64(range.size)
        else { throw Command.Failure("This input is no longer available.") }
        let file = jobURL(range.job).appendingPathComponent("Inputs/\(range.input)")
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(range.offset))
        let bytes = try handle.read(upToCount: range.size) ?? Data()
        guard bytes.count == range.size else { throw Command.Failure("An input needs to be selected again.") }
        return bytes
    }

    private static func decode(_ data: Data) throws -> Command.Reply {
        let reply = try JSONDecoder().decode(Command.Reply.self, from: data)
        if let message = reply.error { throw Command.Failure(message) }
        return reply
    }

    /// Reserve and submit are idempotent. An acknowledged snapshot is always
    /// persisted before releasing the local inputs.
    public func update(_ id: UUID, on connection: Connection, resume: Bool = true) async throws -> VaultMacCommand.Snapshot {
        if connection.isLocal { return try await updateLocal(id, resume: resume) }
        if var job = try? load(id) {
            try check(job, on: connection)
            if job.snapshot.state == .uploading, resume, let manifest = job.manifest {
                let allFilesPresent = job.slots.allSatisfy { hasInput($0, job: id) }
                if allFilesPresent {
                    if !job.offered {
                        if job.preferMacCommand == true, connection.supportsAutomaticCommands != true {
                            throw Command.Failure("Update Luna Mac to use Run Command.")
                        }
                        // Bind to the generation before reserving so an uncertain
                        // acknowledgement can never submit on a newly paired Mac.
                        job.generation = connection.generation
                        try save(job)
                        _ = try await control(job.reservation(manifest), on: connection)
                        try Task.checkCancellation()
                        job = try load(id)
                        try check(job, on: connection)
                        guard job.snapshot.state == .uploading else { return job.snapshot }
                        job.offered = true
                        try save(job)
                    }
                    let reply = try await control(.submit(id), on: connection)
                    return try remember(reply, id: id, on: connection)
                }
                if !job.offered { return job.snapshot }
            } else if job.snapshot.state == .uploading, !job.offered {
                return job.snapshot
            }
        }
        return try remember(await control(.status(id), on: connection), id: id, on: connection)
    }

    private func remember(_ reply: Command.Reply, id: UUID, on connection: Connection) throws -> Command.Snapshot {
        guard let snapshot = reply.job, snapshot.id == id else { throw Command.Failure("Couldn’t load the command.") }
        var job = (try? load(id)) ?? Job(mac: connection.mac, generation: connection.generation,
            script: "", arguments: [], slots: [], outputs: [], snapshot: snapshot, offered: true)
        try check(job, on: connection)
        if job.snapshot.state.isFinished && !snapshot.state.isFinished { return job.snapshot }
        if job.snapshot.state != .uploading && snapshot.state == .uploading { return job.snapshot }
        job.snapshot = snapshot
        job.generation = connection.generation
        if snapshot.state != .uploading {
            job.script = ""; job.arguments = []; job.slots = []; job.outputs = []
        }
        try save(job)
        if snapshot.state != .uploading { try? FileManager.default.removeItem(at: jobURL(id).appendingPathComponent("Inputs")) }
        return snapshot
    }

    private func check(_ job: Job, on connection: Connection) throws {
        guard job.mac == connection.mac, job.generation == nil || job.generation == connection.generation else {
            throw Command.Failure("The command’s connection has changed.")
        }
    }

    public func recent(on connection: Connection) async throws -> [VaultMacCommand.Snapshot] {
        if connection.isLocal { return localRecentSnapshots() }
        let reply = try await control(.recent, on: connection)
        var jobs = Dictionary(uniqueKeysWithValues: (reply.jobs ?? []).map { ($0.id, $0) })
        for local in localJobs() where local.mac == connection.mac &&
            (local.generation == nil || local.generation == connection.generation) && local.snapshot.state == .uploading {
            if jobs[local.snapshot.id] == nil { jobs[local.snapshot.id] = local.snapshot }
        }
        return (Array(jobs.values) + localRecentSnapshots()).sorted { $0.created > $1.created }
    }

    public func localRecent() async -> [VaultMacCommand.Snapshot] {
        let mac = try? await commandDestination()
        return localJobs().filter { $0.mac == mac || $0.mac == Self.localMac }
            .map { recoverLocal($0).snapshot }.sorted { $0.created > $1.created }
    }

    public func localSnapshot(_ id: UUID) -> VaultMacCommand.Snapshot? {
        (try? load(id)).map { recoverLocal($0).snapshot }
    }

    public func cancel(_ id: UUID, on connection: Connection) async throws {
        if connection.isLocal, let run = localRuns[id] {
            run.cancel()
            return
        }
        if var job = try? load(id), !job.offered {
            try check(job, on: connection)
            guard job.snapshot.state == .uploading else { return }
            job.snapshot.state = .cancelled
            job.slots = []; job.script = ""; job.arguments = []; job.outputs = []
            try save(job)
            try? FileManager.default.removeItem(at: jobURL(id).appendingPathComponent("Inputs"))
            return
        }
        _ = try remember(await control(.cancel(id), on: connection), id: id, on: connection)
    }

    public func delete(_ id: UUID, on connection: Connection) async throws {
        if let job = try? load(id) {
            try check(job, on: connection)
            guard !transfers.contains(where: { $0.job == id }), !staging.contains(where: { $0.job == id }) else {
                throw Command.Failure("Wait for the file transfer to finish.")
            }
            if connection.isLocal {
                guard localRuns[id] == nil else { throw Command.Failure("Wait for the command to finish.") }
            } else if job.offered { _ = try await control(.delete(id), on: connection) }
        } else { _ = try await control(.delete(id), on: connection) }
        if FileManager.default.fileExists(atPath: jobURL(id).path) { try FileManager.default.removeItem(at: jobURL(id)) }
    }

    public func file(_ artifact: VaultMacCommand.Artifact, job id: UUID, on connection: Connection,
                     progress: (@Sendable (Int64, Int64) async -> Void)? = nil) async throws -> URL {
        let job = try load(id)
        try check(job, on: connection)
        guard (job.snapshot.artifacts + job.snapshot.logs).contains(artifact), artifact.available,
              (0...Command.fileLimit).contains(artifact.size), artifact.digest.count == 32
        else { throw Command.Failure("This command file is unavailable.") }
        let target = destination(artifact, in: id)
        if connection.isLocal {
            guard FileManager.default.fileExists(atPath: target.path) else {
                throw Command.Failure("This command file is unavailable.")
            }
            return target
        }
        let directory = target.deletingLastPathComponent()
        try Self.createDirectory(directory)
        let key = Transfer(job: id, item: artifact.id)
        while transfers.contains(key) { try await Task.sleep(for: .milliseconds(100)) }
        if FileManager.default.fileExists(atPath: target.path) { return target }
        transfers.insert(key)
        defer { transfers.remove(key) }
        let partial = directory.deletingLastPathComponent().appendingPathComponent(".\(artifact.id).partial")
        if !FileManager.default.fileExists(atPath: partial.path),
           !FileManager.default.createFile(atPath: partial.path, contents: nil, attributes: [.posixPermissions: 0o600]) {
            throw Command.Failure("Vault couldn’t prepare the file transfer.")
        }
        let handle = try FileHandle(forUpdating: partial)
        defer { try? handle.close() }
        var offset = Int64(try handle.seekToEnd())
        if offset > artifact.size || offset != artifact.size && offset % Int64(Command.blockSize) != 0 {
            offset = offset > artifact.size ? 0 : offset / Int64(Command.blockSize) * Int64(Command.blockSize)
            try handle.truncate(atOffset: UInt64(offset))
            try handle.seek(toOffset: UInt64(offset))
        }
        guard artifact.size - offset <= (try Self.freeBytes(directory)) else { throw Command.Failure("Your iPhone is low on space.") }
        await progress?(offset, artifact.size)
        while offset < artifact.size {
            let block = try await bytes(.artifact(job: id, artifact: artifact.id, offset: offset), on: connection)
            guard block.count == min(Int64(Command.blockSize), artifact.size - offset) else {
                throw Command.Failure("Couldn’t read the complete file.")
            }
            do { try handle.write(contentsOf: block) }
            catch { try? handle.truncate(atOffset: UInt64(offset)); throw error }
            offset += Int64(block.count)
            await progress?(offset, artifact.size)
        }
        try handle.close()
        let verification = Task.detached(priority: .utility) { try Self.digest(partial) }
        let digest = try await withTaskCancellationHandler {
            try await verification.value
        } onCancel: { verification.cancel() }
        guard digest == artifact.digest else {
            try? FileManager.default.removeItem(at: partial)
            throw Command.Failure("Vault couldn’t verify the downloaded file.")
        }
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: partial, to: target)
        return target
    }

    /// Get Result and Run both use the same immutable invocation snapshot.
    public func result(_ id: UUID, timedOut: Bool, problem: String?,
                       fallback: VaultMacCommand.Snapshot? = nil) throws -> Result {
        let snapshot: Command.Snapshot
        if let local = try? load(id) { snapshot = recoverLocal(local).snapshot }
        else if let fallback { snapshot = fallback }
        else { throw Command.Failure("Vault couldn’t find the saved command.") }
        let ready = snapshot.artifacts.map { destination($0, in: id) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        return Result(snapshot: snapshot, waitTimedOut: timedOut, files: ready, connectionProblem: problem)
    }

    public func storeInvocation(_ invocation: UUID, result: Result) throws {
        let directory = jobURL(result.snapshot.id).appendingPathComponent("Invocations", isDirectory: true)
        try Self.createDirectory(directory)
        try JSONEncoder().encode(result).write(to: directory.appendingPathComponent(invocation.uuidString), options: .atomic)
    }

    public func invocation(_ id: UUID, job: UUID) throws -> Result {
        let file = jobURL(job).appendingPathComponent("Invocations", isDirectory: true).appendingPathComponent(id.uuidString)
        return try JSONDecoder().decode(Result.self, from: Data(contentsOf: file))
    }

    public func follow(_ id: UUID, waitForCompletion: Bool, collect: Bool) async throws {
        var scope: Connection?
        while true {
            do {
                let connection = try await connection(for: id)
                guard scope == nil || scope == connection else {
                    throw Command.Failure("The command’s connection has changed.")
                }
                scope = connection
                repeat {
                    let snapshot = try await update(id, on: connection)
                    if snapshot.state.isFinished {
                        if collect { try await collectFiles(snapshot, on: connection) }
                        return
                    }
                    if !waitForCompletion || !missingInputs(id).isEmpty { return }
                    try await Task.sleep(for: .milliseconds(350))
                } while true
            } catch {
                try Task.checkCancellation()
                guard waitForCompletion, scope != nil, Self.canReconnect(error) else { throw error }
                try await Task.sleep(for: .milliseconds(750))
            }
        }
    }

    private func collectFiles(_ snapshot: Command.Snapshot, on connection: Connection) async throws {
        var problem: Error?
        for artifact in snapshot.artifacts where artifact.available {
            do { _ = try await file(artifact, job: snapshot.id, on: connection) }
            catch {
                try Task.checkCancellation()
                if Self.canReconnect(error) { throw error }
                if problem == nil { problem = error }
            }
        }
        if let problem { throw problem }
    }

    private static func canReconnect(_ error: Error) -> Bool {
        if error is BEPStreamError || error is VaultTransportError { return true }
        if let error = error as? VaultSyncSessionError {
            switch error {
            case .noConnection, .allAddressesFailed, .initialIndexTimedOut: return true
            default: return false
            }
        }
        return false
    }

    private func hasInput(_ slot: Slot, job: UUID) -> Bool {
        slot.input != nil && FileManager.default.fileExists(atPath:
            jobURL(job).appendingPathComponent("Inputs/\(slot.id)").path)
    }

    private func destination(_ artifact: Command.Artifact, in job: UUID) -> URL {
        let parts = try? Command.components(artifact.name)
        let name = parts?.count == 1 ? artifact.name : "Output"
        return jobURL(job).appendingPathComponent("Files/\(artifact.id)", isDirectory: true).appendingPathComponent(name)
    }

    private static func digest(_ file: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: chunk)
        }
        return Data(hasher.finalize())
    }

    private static func createDirectory(_ directory: URL) throws {
        var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        #if os(iOS)
        attributes[.protectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
        #endif
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: attributes)
    }

    private static func freeBytes(_ directory: URL) throws -> Int64 {
        let attrs = try FileManager.default.attributesOfFileSystem(forPath: directory.path)
        return max(0, ((attrs[.systemFreeSize] as? NSNumber)?.int64Value ?? 0) - Self.diskReserve)
    }

    private func jobURL(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }

    private func load(_ id: UUID) throws -> Job {
        let data = try Data(contentsOf: jobURL(id).appendingPathComponent("job.json"))
        return try JSONDecoder().decode(Job.self, from: data)
    }

    private func save(_ job: Job) throws {
        let directory = jobURL(job.snapshot.id)
        try Self.createDirectory(directory)
        try JSONEncoder().encode(job).write(to: directory.appendingPathComponent("job.json"), options: .atomic)
    }

    private func localJobs() -> [Job] {
        let entries = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return entries.compactMap { UUID(uuidString: $0.lastPathComponent) }.compactMap { try? load($0) }
    }
}

extension VaultMacCommandClient {
    public func closeLocalShell() async {
        localTerminal = nil
        let runs = Array(localRuns.values)
        for run in runs { run.cancel() }
        for run in runs { await run.value }
    }

    private func requireLocalDestination() async throws {
        guard try await commandDestination() == Self.localMac else {
            localTerminal?.terminal.close()
            localTerminal = nil
            throw Command.Failure("The terminal connection has changed.")
        }
    }

    private func localControl(_ operation: Command.Operation) async throws -> Command.Reply {
        var reply = Command.Reply()
        switch operation {
        case .terminalStart(let id, _, _):
            try await requireLocalDestination()
            if localTerminal?.id != id {
                localTerminal = (id, try VaultLocalTerminal(descriptor: shell.openTerminal(runtime.localFiles.root)))
            }
            reply.terminal = .init(id: id, ended: localTerminal?.terminal.ended != false)
        case .terminalAttach(let id, let controller):
            try await requireLocalDestination()
            let terminal = localTerminal?.id == id ? localTerminal?.terminal : nil
            terminal?.attach(controller)
            reply.terminal = .init(id: id, ended: terminal?.ended != false)
        case .terminalStatus(let id):
            try await requireLocalDestination()
            reply.terminal = .init(id: id, ended: localTerminal?.id != id || localTerminal?.terminal.ended != false)
        case .terminalClose(let id):
            if localTerminal?.id == id { localTerminal = nil }
        case .terminalResize:
            break
        case .terminalWrite(let id, let controller, let encoded):
            try await requireLocalDestination()
            guard let session = localTerminal, session.id == id,
                  let data = Data(base64Encoded: encoded), data.count <= Command.inlineLimit else {
                throw Command.Failure("Couldn’t send terminal input.")
            }
            var offset = 0
            while offset < data.count {
                try Task.checkCancellation()
                guard localTerminal?.terminal === session.terminal else {
                    throw Command.Failure("The terminal ended.")
                }
                let count = try session.terminal.write(data, from: controller, offset: offset)
                offset += count
                if count == 0 { try await Task.sleep(for: .milliseconds(20)) }
            }
        default:
            throw Command.Failure("This operation is unavailable.")
        }
        return reply
    }

    private func localBytes(_ operation: Command.Operation) async throws -> Data {
        switch operation {
        case .terminalRead(let id, let offset):
            try await requireLocalDestination()
            guard let session = localTerminal, session.id == id else { return Data() }
            return try session.terminal.read(offset: offset)
        case .console(let job, let offset):
            let file = try FileHandle(forReadingFrom: jobURL(job).appendingPathComponent("Console"))
            defer { try? file.close() }
            guard offset >= 0 else { throw Command.Failure("Invalid console offset.") }
            try file.seek(toOffset: UInt64(offset))
            return try file.read(upToCount: Command.blockSize) ?? Data()
        default:
            throw Command.Failure("This operation is unavailable.")
        }
    }

    private func localRecentSnapshots() -> [Command.Snapshot] {
        localJobs().filter { $0.mac == Self.localMac }.map { recoverLocal($0).snapshot }
            .sorted { $0.created > $1.created }
    }

    private func recoverLocal(_ original: Job) -> Job {
        var job = original
        let id = job.snapshot.id
        if job.mac == Self.localMac, job.snapshot.state == .running, localRuns[id] == nil {
            job.snapshot.state = .interrupted
            job.snapshot.message = "Vault closed before the command finished."
            try? save(job)
            try? FileManager.default.removeItem(at: jobURL(id).appendingPathComponent("Work"))
        }
        return job
    }

    private func updateLocal(_ id: UUID, resume: Bool) async throws -> Command.Snapshot {
        var job = recoverLocal(try load(id))
        guard job.mac == Self.localMac else { throw Command.Failure("The command’s connection has changed.") }
        guard resume, job.snapshot.state == .uploading, localRuns.count < 4, let manifest = job.manifest,
              job.slots.allSatisfy({ hasInput($0, job: id) }) else { return job.snapshot }
        guard try await commandDestination() == Self.localMac else {
            throw Command.Failure("The command’s connection has changed. Start a new command.")
        }

        // Re-read after awaiting pairing state. A second poll may have claimed
        // the command, or the user may have cancelled it.
        job = recoverLocal(try load(id))
        guard job.snapshot.state == .uploading, localRuns.count < 4 else { return job.snapshot }
        let workspace = jobURL(id).appendingPathComponent("Work", isDirectory: true)
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: workspace.path) { try fileManager.removeItem(at: workspace) }
        try Self.createDirectory(workspace)
        let inputs = workspace.appendingPathComponent("inputs", isDirectory: true)
        let outputs = workspace.appendingPathComponent("outputs", isDirectory: true)
        try Self.createDirectory(inputs)
        try Self.createDirectory(outputs)
        var bindings = ["LUNA_RESULT_TEXT": "/job/result.txt"]
        for (index, input) in manifest.inputs.enumerated() {
            let target = inputs.appendingPathComponent(input.path)
            try Self.createDirectory(target.deletingLastPathComponent())
            try fileManager.linkItem(at: jobURL(id).appendingPathComponent("Inputs/\(input.id)"), to: target)
            bindings["LUNA_INPUT_\(index + 1)"] = "/job/inputs/" + input.path
        }
        for (index, output) in manifest.outputs.enumerated() {
            try Self.createDirectory(outputs.appendingPathComponent(output).deletingLastPathComponent())
            bindings["LUNA_OUTPUT_\(index + 1)"] = "/job/outputs/" + output
        }
        let request = VaultLocalShell.Request(script: manifest.script, arguments: manifest.arguments,
                                              environment: bindings, workspace: workspace.path)
        job.snapshot.state = .running
        job.script = ""; job.arguments = []; job.slots = []; job.outputs = []
        try save(job)
        try? fileManager.removeItem(at: jobURL(id).appendingPathComponent("Inputs"))
        let root = runtime.localFiles.root
        let run = shell.run
        localRuns[id] = Task.detached { [weak self] in
            let result: Swift.Result<VaultLocalShell.Output, Error>
            do { result = .success(try await run(root, request)) }
            catch { result = .failure(error) }
            await self?.finishLocal(id, workspace: workspace, manifest: manifest,
                                    result: result, cancelled: Task.isCancelled)
        }
        return job.snapshot
    }

    private func finishLocal(_ id: UUID, workspace: URL, manifest: Command.Manifest,
                             result: Swift.Result<VaultLocalShell.Output, Error>, cancelled: Bool) {
        defer {
            localRuns[id] = nil
            try? FileManager.default.removeItem(at: workspace)
        }
        guard var job = try? load(id) else { return }
        do {
            let output = try result.get()
            job.snapshot.exitCode = output.exitCode
            job.snapshot.message = output.error
            let console = Data(output.output.utf8)
            try console.write(to: jobURL(id).appendingPathComponent("Console"), options: .atomic)
            job.snapshot.consoleSize = Int64(console.count)
            job.snapshot.console = String(decoding: console.suffix(Command.inlineLimit), as: UTF8.self)
            job.snapshot.consoleTruncated = output.truncated || console.count > Command.inlineLimit
            job.snapshot.finalLine = String(output.output.split(separator: "\n").last?.prefix(Command.inlineLimit) ?? "")
            if let resultFile = try Self.regularLocalOutput("result.txt", at: workspace) {
                let file = try FileHandle(forReadingFrom: resultFile)
                defer { try? file.close() }
                job.snapshot.resultText = String(decoding: try file.read(upToCount: 32 * 1024) ?? Data(), as: UTF8.self)
            }
            for path in manifest.outputs {
                guard let source = try Self.regularLocalOutput("outputs/" + path, at: workspace) else {
                    job.snapshot.missing.append(path)
                    continue
                }
                let size = Int64(try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
                guard size <= Command.fileLimit else {
                    job.snapshot.missing.append(path)
                    continue
                }
                let artifact = Command.Artifact(id: UUID(), name: source.lastPathComponent, size: size,
                                                digest: try Self.digest(source))
                let target = destination(artifact, in: id)
                try Self.createDirectory(target.deletingLastPathComponent())
                try FileManager.default.moveItem(at: source, to: target)
                job.snapshot.artifacts.append(artifact)
            }
            if cancelled { job.snapshot.state = .cancelled }
            else if output.timedOut { job.snapshot.state = .limited; job.snapshot.message = "The command reached its time limit." }
            else if output.exitCode != 0 || output.error != nil { job.snapshot.state = .failed }
            else { job.snapshot.state = job.snapshot.missing.isEmpty ? .succeeded : .missingOutputs }
        } catch {
            job.snapshot.state = cancelled ? .cancelled : .failed
            job.snapshot.message = cancelled ? nil : error.localizedDescription
        }
        try? save(job)
    }

    private static func regularLocalOutput(_ path: String, at root: URL) throws -> URL? {
        var file = root
        let parts = try Command.components(path)
        for (index, part) in parts.enumerated() {
            file.appendPathComponent(part)
            guard let values = try? file.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]),
                  values.isSymbolicLink != true,
                  index == parts.count - 1 ? values.isRegularFile == true : values.isDirectory == true else { return nil }
        }
        return file
    }
}
