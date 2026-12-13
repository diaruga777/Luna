#if os(macOS)
import Foundation
import LunaVaultBEP

public actor CompanionCommandService {
    typealias Command = VaultMacCommand

    private struct Key: Hashable {
        let generation: UUID
        let id: UUID
    }

    private struct Record: Codable {
        var manifest: Command.Manifest
        var snapshot: Command.Snapshot
        var deleted = false
        var automatic: Bool?
        var namedCommand: Bool?
        var locations: [UUID: CompanionCommandRegistry.Location]?

        var mode: Mode {
            if automatic == true { return .automatic }
            return namedCommand == true ? .named : .bash
        }
    }

    private struct Run {
        let process: CompanionCommandProcess
        let console: CompanionCommandConsole
        var collecting = false
        var stopReason: Command.State?
        var message: String?
        var task: Task<Void, Never>?
    }

    private struct Terminal {
        let session: CompanionCommandTerminal
        var owner: UUID?
        var connection: ObjectIdentifier?
        var lastAttach: ContinuousClock.Instant = .now
    }

    private let root: URL
    private var uploads: [Key: Task<Void, Never>] = [:]
    private var namedRuns: [Key: Task<Void, Never>] = [:]
    private var runs: [Key: Run] = [:]
    private var terminals: [Key: Terminal] = [:]
    private var lastSweep = Date.distantPast
    private var shuttingDown = false
    private static let diskReserve: Int64 = 512 * 1024 * 1024
    private static let retention: TimeInterval = 7 * 24 * 60 * 60
    private static let maxJobs = 4
    private static let maxTerminals = 2

    private let registry: CompanionCommandRegistry
    private let access: CompanionFileAccess

    public init(root: URL, registry: CompanionCommandRegistry = .init(), access: CompanionFileAccess = .shared) {
        self.access = access
        self.root = root
        self.registry = registry
    }

    public func respond(to wire: BEPRequest, on connection: BEPConnection, generation: UUID,
                        authorized: @escaping @Sendable () -> Bool,
                        paired: @escaping @Sendable () -> Bool, vaultRoot: URL? = nil) async -> Result<Data, BEPErrorCode> {
        guard authorized(), !shuttingDown else { return .failure(.noSuchFile) }
        do {
            let request = try Command.Request(wire: wire)
            if case .probe = request.operation {
                sweep()
                var reply = Command.Reply()
                reply.generation = generation
                reply.supportsAutomaticCommands = true
                return .success(try JSONEncoder().encode(reply))
            }
            guard request.generation == generation else { throw Command.Failure("The Mac connection has changed.") }
            let data = try await handle(request.operation, generation: generation, connection: connection,
                                        authorized: authorized, paired: paired, vaultRoot: vaultRoot)
            guard authorized() else { return .failure(.noSuchFile) }
            return .success(data)
        } catch {
            var reply = Command.Reply()
            reply.error = (error as? Command.Failure)?.message ?? "Luna Mac couldn’t access the command workspace."
            return .success((try? JSONEncoder().encode(reply)) ?? Data())
        }
    }

    private func handle(_ operation: Command.Operation, generation: UUID, connection: BEPConnection,
                        authorized: @escaping @Sendable () -> Bool,
                        paired: @escaping @Sendable () -> Bool, vaultRoot: URL?) async throws -> Data {
        func key(_ id: UUID) -> Key { Key(generation: generation, id: id) }
        var reply = Command.Reply()
        switch operation {
        case .probe: break
        case .reserve(let id, let manifest):
            reply.job = try reserve(key(id), manifest: manifest)
        case .reserveAutomatic(let id, let manifest):
            reply.job = try reserve(key(id), manifest: manifest, mode: .automatic, vaultRoot: vaultRoot)
        case .reserveNamed(let id, let command):
            let manifest = Command.Manifest(script: command, arguments: [], inputs: [], outputs: [])
            reply.job = try reserve(key(id), manifest: manifest, mode: .named, vaultRoot: vaultRoot)
        case .submit(let id):
            let key = key(id)
            let record = try load(key)
            if record.snapshot.state == .uploading, uploads[key] == nil, namedRuns[key] == nil {
                guard uploads.count + runs.count + namedRuns.count < Self.maxJobs else {
                    throw Command.Failure("Luna Mac is already handling four commands. Try again in a moment.")
                }
                if record.namedCommand == true {
                    guard let vaultRoot, authorized(), paired() else { throw Command.Failure("The Mac connection has changed.") }
                    try startNamed(key, record: record, vaultRoot: vaultRoot, paired: paired)
                    reply.job = try load(key).snapshot
                    break
                }
                let directory = record.automatic == true && record.manifest.inputs.isEmpty && record.manifest.outputs.isEmpty
                    ? vaultRoot : nil
                uploads[key] = Task {
                    await self.stage(key, record: record, connection: connection, authorized: authorized,
                                     paired: paired, directory: directory)
                }
            }
            reply.job = snapshot(key, from: record)
        case .status(let id):
            let key = key(id)
            let record = try load(key)
            var value = snapshot(key, from: record)
            if record.namedCommand == true {
                for index in value.artifacts.indices {
                    let id = value.artifacts[index].id
                    guard let location = record.locations?[id],
                          let handle = try? await location.open(in: vaultRoot) else {
                        value.artifacts[index].available = false
                        continue
                    }
                    try? handle.close()
                }
            }
            reply.job = value
        case .recent:
            sweep()
            reply.jobs = recent(generation: generation)
        case .cancel(let id):
            let key = key(id)
            var record = try load(key)
            if record.snapshot.state == .uploading {
                record.snapshot.state = .cancelled; record.snapshot.message = nil
                try save(record, key: key)
                uploads[key]?.cancel()
            } else if let task = namedRuns[key] {
                task.cancel()
            } else if let run = runs[key], !run.collecting {
                stop(key, reason: .cancelled)
            }
            reply.job = snapshot(key, from: record)
        case .delete(let id):
            let key = key(id)
            var record = try load(key)
            guard record.snapshot.state.isFinished, uploads[key] == nil, runs[key] == nil, namedRuns[key] == nil else {
                throw Command.Failure("Cancel this command before deleting it.")
            }
            // Retain a tombstone so a delayed submission cannot rerun this ID.
            record.deleted = true
            record.locations = nil
            record.manifest = .init(script: "", arguments: [], inputs: [], outputs: [])
            record.snapshot = .init(id: id, created: record.snapshot.created)
            try save(record, key: key)
            for directory in ["work", "logs", "artifacts", "incoming"] {
                try? FileManager.default.removeItem(at: url(key).appendingPathComponent(directory))
            }
        case .artifact(let id, let artifact, let offset):
            let key = key(id)
            let record = try load(key)
            guard let file = (record.snapshot.artifacts + record.snapshot.logs).first(where: { $0.id == artifact && $0.available })
            else { throw Command.Failure("This output file is no longer available on the Mac.") }
            if record.namedCommand == true {
                guard let location = record.locations?[artifact] else {
                    throw Command.Failure("This output file is no longer available on the Mac.")
                }
                let input = try await location.open(in: vaultRoot)
                return Command.block(try range(input, offset: offset, size: file.size))
            }
            let files = try CompanionCommandFiles(url(key))
            return Command.block(try range(files.openFile("artifacts/\(artifact)"), offset: offset, size: file.size))
        case .console(let id, let offset):
            let key = key(id)
            let record = try load(key)
            if let run = runs[key] { return try Command.block(run.console.range(offset)) }
            if record.snapshot.consoleSize == 0, offset == 0 { return Command.block(Data()) }
            let files = try CompanionCommandFiles(url(key))
            return Command.block(try range(files.openFile("logs/console.txt"), offset: offset, size: record.snapshot.consoleSize))
        case .paths(let prefix, let offset):
            reply.paths = try await Task.detached(priority: .utility) { [access] in
                try await Self.paths(prefix, offset: offset, access: access)
            }.value
        case .terminalStart(let id, let cols, let rows):
            let key = key(id)
            reply.terminal = try startTerminal(key, cols: cols, rows: rows, paired: paired)
        case .terminalAttach(let id, let controller):
            let key = key(id)
            if var terminal = terminals[key] {
                terminal.owner = controller
                terminal.connection = ObjectIdentifier(connection)
                terminal.lastAttach = .now
                terminals[key] = terminal
                reply.terminal = terminal.session.descriptor()
            } else { reply.terminal = .init(id: id, ended: true) }
        case .terminalStatus(let id):
            reply.terminal = terminals[key(id)]?.session.descriptor() ?? .init(id: id, ended: true)
        case .terminalRead(let id, let offset):
            let key = key(id)
            guard let terminal = terminals[key] else { return Command.block(Data()) }
            if terminal.connection == ObjectIdentifier(connection) { terminals[key]?.lastAttach = .now }
            return try Command.block(terminal.session.read(offset: offset))
        case .terminalWrite(let id, let controller, let encoded):
            let terminal = try ownedTerminal(key(id), controller: controller, connection: connection)
            guard encoded.utf8.count <= 5464, let data = Data(base64Encoded: encoded), data.count <= 4096
            else { throw Command.Failure("The terminal paste is too large.") }
            try terminal.process.send(data)
        case .terminalResize(let id, let controller, let cols, let rows):
            let terminal = try ownedTerminal(key(id), controller: controller, connection: connection)
            try Self.validateTerminalSize(cols, rows)
            try terminal.process.resize(cols: cols, rows: rows)
        case .terminalClose(let id):
            terminals[key(id)]?.session.process.stop()
        }
        let data = try JSONEncoder().encode(reply)
        guard data.count <= 512 * 1024 else { throw Command.Failure("Luna Mac returned too much command data.") }
        return data
    }

    private enum Mode { case bash, named, automatic }

    private func reserve(_ key: Key, manifest: Command.Manifest, mode: Mode = .bash,
                         vaultRoot: URL? = nil) throws -> Command.Snapshot {
        try manifest.validate()
        if FileManager.default.fileExists(atPath: url(key).appendingPathComponent("job.json").path) {
            let existing = try load(key)
            guard existing.manifest == manifest, existing.mode == mode else {
                throw Command.Failure("This command ID already has different inputs.")
            }
            return snapshot(key, from: existing)
        }
        var named = false
        if mode != .bash {
            named = try registry.prepareIfRegistered(manifest.script, arguments: manifest.arguments) != nil
            if named {
                guard vaultRoot != nil else { throw Command.Failure("Select a folder in Luna Mac first.") }
                guard manifest.inputs.isEmpty, manifest.outputs.isEmpty else {
                    throw Command.Failure("Remove input files and output paths to run this Mac command.")
                }
            } else if mode == .named {
                throw Command.Failure("Unknown Mac command.")
            }
        }
        sweep()
        let entries = directories(generationURL(key.generation))
        guard entries.count < 2048 else { throw Command.Failure("The Mac command history is full.") }
        let retained = entries.lazy.compactMap { UUID(uuidString: $0.lastPathComponent) }.filter { id in
            (try? self.load(Key(generation: key.generation, id: id))) != nil
        }.prefix(200)
        guard retained.count < 200 else {
            throw Command.Failure("Luna Mac has 200 retained commands. Delete some before running another.")
        }
        try makeDirectory(url(key).deletingLastPathComponent())
        try makeDirectory(url(key))
        let record = Record(manifest: manifest, snapshot: .init(id: key.id),
                            automatic: mode == .automatic ? true : nil, namedCommand: named ? true : nil)
        try save(record, key: key)
        return record.snapshot
    }

    private func startNamed(_ key: Key, record initial: Record, vaultRoot: URL,
                            paired: @escaping @Sendable () -> Bool) throws {
        let command = try registry.prepare(initial.manifest.script, arguments: initial.manifest.arguments)
        var record = initial
        record.snapshot.state = .running
        try save(record, key: key)
        namedRuns[key] = Task {
            let watchdog = Task {
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                    if !paired() { self.namedRuns[key]?.cancel(); return }
                }
            }
            defer {
                watchdog.cancel()
                namedRuns[key] = nil
            }
            do {
                try Task.checkCancellation()
                let output = try await command(.init(id: key.id, root: vaultRoot) {
                    await self.namedStatus($0, key: key)
                })
                try Task.checkCancellation()
                guard output.files.count <= Command.slotLimit,
                      output.files.allSatisfy({ file in
                          let artifact = file.artifact
                          return (0...Command.fileLimit).contains(artifact.size) && artifact.digest.count == 32
                              && artifact.name.utf8.count <= 1024 && (try? Command.components(file.location.path)) != nil
                      }),
                      Set(output.files.map(\.artifact.id)).count == output.files.count,
                      (output.text?.utf8.count ?? 0) <= 32 * 1024 else {
                    throw Command.Failure("The command returned an invalid result.")
                }
                record.locations = Dictionary(uniqueKeysWithValues: output.files.map { ($0.artifact.id, $0.location) })
                record.snapshot.artifacts = output.files.map(\.artifact)
                record.snapshot.resultText = output.text
                record.snapshot.state = .succeeded
                record.snapshot.exitCode = 0
                record.snapshot.message = nil
            } catch {
                record.snapshot.state = error is CancellationError ? .cancelled : .failed
                record.snapshot.message = error is CancellationError ? nil : (error as? LocalizedError)?.errorDescription
                    ?? "Luna Mac couldn’t finish the command."
            }
            try? save(record, key: key)
        }
    }

    private func namedStatus(_ message: String, key: Key) {
        guard message.utf8.count <= 4096, var record = try? load(key), record.snapshot.state == .running,
              record.snapshot.message != message else { return }
        record.snapshot.message = message
        try? save(record, key: key)
    }

    private func stage(_ key: Key, record initial: Record, connection: BEPConnection,
                       authorized: @escaping @Sendable () -> Bool,
                       paired: @escaping @Sendable () -> Bool, directory: URL?) async {
        defer { uploads[key] = nil }
        var record = initial
        if let directory {
            // A permission prompt can stall chdir or the first directory read.
            // Only the read may outlive the deadline, never a deferred launch.
            do {
                try await access.checkDirectory(directory)
            } catch {
                guard !Task.isCancelled, paired(), !shuttingDown,
                      (try? load(key).snapshot.state) == .uploading else { return }
                record.snapshot.state = .failed
                record.snapshot.message = error.localizedDescription
                try? save(record, key: key)
                return
            }
        }
        do {
            let files = try CompanionCommandFiles(url(key))
            for input in record.manifest.inputs {
                try await receive(input, key: key, files: files, connection: connection, authorized: authorized)
            }
            for path in record.manifest.outputs { try files.parent(of: "work/outputs/" + path, create: true) { _, _ in } }
            // Keep the script and managed files private regardless of the launch directory.
            let script = try files.openFile("work/script.bash", flags: O_CREAT | O_TRUNC | O_WRONLY, createParent: true)
            try script.write(contentsOf: Data(record.manifest.script.utf8))
            try script.close()
            try Task.checkCancellation()
            guard authorized(), paired(), !shuttingDown else { throw CancellationError() }
            guard try load(key).snapshot.state == .uploading else { return }
            record.snapshot.state = .accepted
            record.snapshot.message = nil
            try save(record, key: key)
            start(key, record: record, files: files, paired: paired, directory: directory)
        } catch {
            guard var current = try? load(key), current.snapshot.state == .uploading,
                  paired(), !(error is CancellationError) else { return }
            current.snapshot.message = (error as? Command.Failure)?.message ?? "Input transfer was interrupted. Reconnect to resume."
            try? save(current, key: key)
        }
    }

    private func receive(_ input: Command.Input, key: Key, files: CompanionCommandFiles,
                         connection: BEPConnection, authorized: @Sendable () -> Bool) async throws {
        let target = "work/inputs/" + input.path
        let partial = "incoming/\(input.id)"
        if let complete = try? files.openFile(target) {
            defer { try? complete.close() }
            // A verified file can only reach this location by atomic promotion.
            guard try CompanionCommandFiles.info(complete.fileDescriptor).st_size == input.size else {
                throw Command.Failure("A staged input has changed.")
            }
            return
        }

        let file = try files.openFile(partial, flags: O_CREAT | O_RDWR, createParent: true)
        defer { try? file.close() }
        var offset = Int64(try file.seekToEnd())
        if offset > input.size || offset != input.size && offset % Int64(Command.blockSize) != 0 {
            offset = offset > input.size ? 0 : offset / Int64(Command.blockSize) * Int64(Command.blockSize)
            try file.truncate(atOffset: UInt64(offset))
            try file.seek(toOffset: UInt64(offset))
        }
        guard input.size - offset <= freeSpace() else { throw Command.Failure("The Mac is low on disk space.") }
        while offset < input.size {
            try Task.checkCancellation()
            guard authorized() else { throw CancellationError() }
            let size = Int(min(input.size - offset, Int64(Command.blockSize)))
            if offset % (64 * 1024 * 1024) == 0, freeSpace() < Int64(size) {
                throw Command.Failure("The Mac is low on disk space.")
            }
            let block = try await connection.vaultCommandInput(.init(generation: key.generation,
                job: key.id, input: input.id, offset: offset, size: size))
            try Task.checkCancellation()
            guard authorized() else { throw CancellationError() }
            do { try file.write(contentsOf: block) }
            catch { try? file.truncate(atOffset: UInt64(offset)); throw error }
            offset += Int64(block.count)
        }
        let digestTask = Task.detached(priority: .utility) { try CompanionCommandFiles.digest(file) }
        let (size, digest) = try await withTaskCancellationHandler {
            try await digestTask.value
        } onCancel: { digestTask.cancel() }
        guard size == input.size, digest == input.digest else {
            files.remove(partial)
            throw Command.Failure("An attachment could not be verified. Try again.")
        }
        try Task.checkCancellation()
        guard authorized() else { throw CancellationError() }
        try file.synchronize()
        try files.publish(partial, as: target)
    }

    private func start(_ key: Key, record initial: Record, files: CompanionCommandFiles,
                       paired: @escaping @Sendable () -> Bool, directory: URL?) {
        var record = initial
        do {
            guard paired() else { throw Command.Failure("The Mac connection has changed.") }
            let workspace = files.url.appendingPathComponent("work", isDirectory: true)
            let cwd = directory ?? workspace
            var bindings = ["LUNA_RESULT_TEXT": workspace.appendingPathComponent("result.txt").path]
            for (slot, input) in record.manifest.inputs.enumerated() {
                bindings["LUNA_INPUT_\(slot + 1)"] = workspace.appendingPathComponent("inputs/" + input.path).path
            }
            for (slot, output) in record.manifest.outputs.enumerated() {
                bindings["LUNA_OUTPUT_\(slot + 1)"] = workspace.appendingPathComponent("outputs/" + output).path
            }
            let console = try CompanionCommandConsole(files: files)
            // The durable claim precedes spawning. Recovery never retries a
            // claim whose shell may already have performed a side effect.
            record.snapshot.state = .running
            try save(record, key: key)
            let process = try CompanionCommandProcess.command(script: workspace.appendingPathComponent("script.bash"),
                arguments: record.manifest.arguments, cwd: cwd, bindings: bindings)
            runs[key] = Run(process: process, console: console)
            if !paired() { stop(key, reason: .cancelled) }
            let manifest = record.manifest
            runs[key]?.task = Task {
                let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                    reason: "Running a Vault command")
                defer { ProcessInfo.processInfo.endActivity(activity) }
                let watchdog = Task {
                    let deadline = ContinuousClock.now.advanced(by: .seconds(3600))
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .seconds(5)) } catch { return }
                        if !paired() { self.stop(key, reason: .cancelled); return }
                        if .now >= deadline { self.stop(key, reason: .limited, message: "The command ran for one hour."); return }
                        if self.freeSpace() == 0 { self.stop(key, reason: .limited, message: "The Mac is low on disk space."); return }
                    }
                }
                let exit = await process.drain { console.append(stream: $0, data: $1) }
                watchdog.cancel()
                await self.finish(key, manifest: manifest, files: files, cwd: cwd, exit: exit)
            }
        } catch {
            record.snapshot.state = .failed
            record.snapshot.message = (error as? Command.Failure)?.message ?? "Luna Mac couldn’t start Bash."
            try? save(record, key: key)
        }
    }

    private func stop(_ key: Key, reason: Command.State, message: String? = nil) {
        guard let run = runs[key], !run.collecting else { return }
        runs[key]?.stopReason = reason
        runs[key]?.message = message
        run.process.stop()
    }

    private func finish(_ key: Key, manifest: Command.Manifest, files: CompanionCommandFiles,
                        cwd: URL, exit: CompanionCommandProcess.Exit) async {
        defer {
            runs[key] = nil
            for name in ["work", "incoming"] { try? FileManager.default.removeItem(at: files.url.appendingPathComponent(name)) }
        }
        guard let run = runs[key], var record = try? load(key) else { return }
        runs[key]?.collecting = true
        run.console.finish()
        run.console.snapshot(&record.snapshot)
        record.snapshot.exitCode = exit.code
        record.snapshot.signal = exit.signal
        let last = record.snapshot.finalLine
        let available = min(Command.fileLimit, freeSpace())
        let collectionTask = Task.detached(priority: .utility) {
            CompanionCommandArtifacts.collect(files: files, manifest: manifest, cwd: cwd, finalLine: last, available: available)
        }
        let collection = await withTaskCancellationHandler {
            await collectionTask.value
        } onCancel: { collectionTask.cancel() }
        record.snapshot.artifacts = collection.outputs
        record.snapshot.logs = collection.logs
        record.snapshot.resultText = collection.result
        record.snapshot.missing = collection.missing
        if let reason = run.stopReason {
            record.snapshot.state = reason
            if let message = run.message { record.snapshot.message = message }
        } else if record.snapshot.message != nil || collection.limited {
            record.snapshot.state = .limited
            if record.snapshot.message == nil { record.snapshot.message = "Command output reached its storage limit." }
        } else if exit.code != 0 {
            record.snapshot.state = .failed
        } else {
            record.snapshot.state = collection.missing.isEmpty ? .succeeded : .missingOutputs
        }
        try? save(record, key: key)
    }

    private func startTerminal(_ key: Key, cols: Int, rows: Int,
                               paired: @escaping @Sendable () -> Bool) throws -> Command.Terminal {
        if let terminal = terminals[key] { return terminal.session.descriptor() }
        try Self.validateTerminalSize(cols, rows)
        guard terminals.values.filter({ !$0.session.descriptor().ended }).count < Self.maxTerminals, paired() else {
            throw Command.Failure("Close another Mac terminal before starting a new one.")
        }
        let session = try CompanionCommandTerminal(id: key.id, cols: cols, rows: rows)
        terminals[key] = Terminal(session: session)
        let ended = terminals.filter { $0.key != key && $0.value.session.descriptor().ended }.sorted {
            $0.value.session.created > $1.value.session.created
        }
        for (old, _) in ended.dropFirst(2) { terminals[old] = nil }
        Task {
            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                reason: "Hosting a Vault terminal")
            defer { ProcessInfo.processInfo.endActivity(activity) }
            let watchdog = Task {
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(10)) } catch { return }
                    let age = session.created.duration(to: .now)
                    let idle = self.terminals[key]?.lastAttach.duration(to: .now) ?? .zero
                    if !paired() || age >= .seconds(8 * 3600) || idle >= .seconds(2 * 3600) {
                        session.process.stop()
                        return
                    }
                }
            }
            await session.run()
            watchdog.cancel()
        }
        return session.descriptor()
    }

    private static func validateTerminalSize(_ cols: Int, _ rows: Int) throws {
        guard (2...512).contains(cols), (2...256).contains(rows) else { throw Command.Failure("The terminal size is invalid.") }
    }

    private func ownedTerminal(_ key: Key, controller: UUID, connection: BEPConnection) throws -> CompanionCommandTerminal {
        guard let terminal = terminals[key], terminal.owner == controller,
              terminal.connection == ObjectIdentifier(connection), !terminal.session.descriptor().ended else {
            throw Command.Failure("Reconnect to take control of the terminal.")
        }
        return terminal.session
    }

    public func revoke(generation: UUID) {
        for (key, task) in uploads where key.generation == generation { task.cancel() }
        for (key, task) in namedRuns where key.generation == generation { task.cancel() }
        for (key, run) in runs where key.generation == generation {
            run.process.stop(immediately: true)
            run.task?.cancel()
            runs[key]?.stopReason = .cancelled
        }
        for (key, terminal) in terminals where key.generation == generation { terminal.session.process.stop(immediately: true) }
        terminals = terminals.filter { $0.key.generation != generation }
    }

    public func shutdown() {
        shuttingDown = true
        uploads.values.forEach { $0.cancel() }
        namedRuns.values.forEach { $0.cancel() }
        for run in runs.values { run.process.stop(immediately: true); run.task?.cancel() }
        for terminal in terminals.values { terminal.session.process.stop(immediately: true) }
    }

    private func makeDirectory(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
    }

    private func generationURL(_ generation: UUID) -> URL { root.appendingPathComponent(generation.uuidString, isDirectory: true) }
    private func url(_ key: Key) -> URL { generationURL(key.generation).appendingPathComponent(key.id.uuidString, isDirectory: true) }

    private func save(_ record: Record, key: Key) throws {
        let file = url(key).appendingPathComponent("job.json")
        try JSONEncoder().encode(record).write(to: file, options: .atomic)
    }

    private func load(_ key: Key) throws -> Record {
        let file = url(key).appendingPathComponent("job.json")
        guard let data = try? Data(contentsOf: file), var record = try? JSONDecoder().decode(Record.self, from: data),
              !record.deleted else { throw Command.Failure("This command is no longer available on the Mac.") }
        if runs[key] == nil, uploads[key] == nil, namedRuns[key] == nil, [.accepted, .running].contains(record.snapshot.state) {
            record.snapshot.state = .interrupted
            record.snapshot.message = "Luna Mac restarted before saving the result."
            if let files = try? CompanionCommandFiles(url(key)), let console = try? files.openFile("logs/console.txt"),
               let info = try? CompanionCommandFiles.info(console.fileDescriptor) {
                let size = Int64(info.st_size)
                let offset = max(0, size - Int64(Command.inlineLimit))
                let bytes = (try? range(console, offset: offset, size: size)) ?? Data()
                record.snapshot.consoleSize = size
                record.snapshot.console = CompanionCommandConsole.utf8Suffix(bytes, maxSize: Command.inlineLimit)
                record.snapshot.consoleTruncated = offset > 0
                record.snapshot.finalLine = record.snapshot.console.split(separator: "\n").last(where: {
                    !$0.trimmingCharacters(in: .whitespaces).isEmpty
                }).map(String.init) ?? ""
            }
            try save(record, key: key)
        }
        return record
    }

    private func recent(generation: UUID) -> [Command.Snapshot] {
        directories(generationURL(generation)).compactMap { url -> Command.Snapshot? in
            guard let id = UUID(uuidString: url.lastPathComponent),
                  let record = try? load(Key(generation: generation, id: id)) else { return nil }
            var summary = Command.Snapshot(id: id, created: record.snapshot.created)
            summary.state = record.snapshot.state
            return summary
        }.sorted { $0.created > $1.created }.prefix(50).map { $0 }
    }

    private func snapshot(_ key: Key, from record: Record) -> Command.Snapshot {
        var value = record.snapshot
        if let run = runs[key] {
            run.console.snapshot(&value)
            if value.message == nil { value.message = run.process.waitingHint }
        }
        return value
    }

    private func freeSpace() -> Int64 {
        let size = (try? FileManager.default.attributesOfFileSystem(forPath: root.path)[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
        return max(0, size - Self.diskReserve)
    }

    private func range(_ file: FileHandle, offset: Int64, size: Int64) throws -> Data {
        defer { try? file.close() }
        guard (0...size).contains(offset) else { throw Command.Failure("Invalid command file offset.") }
        try file.seek(toOffset: UInt64(offset))
        return try file.read(upToCount: Int(min(Int64(Command.blockSize), size - offset))) ?? Data()
    }

    private func directories(_ directory: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]))?.filter {
            let info = try? $0.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            return info?.isDirectory == true && info?.isSymbolicLink != true
        } ?? []
    }

    private func sweep() {
        guard Date().timeIntervalSince(lastSweep) > 60 else { return }
        lastSweep = Date()
        for generationDirectory in directories(root) {
            guard let generation = UUID(uuidString: generationDirectory.lastPathComponent) else { continue }
            for job in directories(generationDirectory) {
                guard let id = UUID(uuidString: job.lastPathComponent),
                      runs[Key(generation: generation, id: id)] == nil,
                      uploads[Key(generation: generation, id: id)] == nil,
                      namedRuns[Key(generation: generation, id: id)] == nil,
                      let modified = try? job.appendingPathComponent("job.json")
                        .resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      Date().timeIntervalSince(modified) > Self.retention else { continue }
                try? FileManager.default.removeItem(at: job)
            }
        }
    }

    private static func paths(_ prefix: String, offset: Int, access: CompanionFileAccess) async throws -> Command.PathPage {
        guard prefix.utf8.count <= 1024, !prefix.utf8.contains(0), (0...10_000).contains(offset),
              prefix.hasPrefix("/") || prefix.hasPrefix("~") else {
            throw Command.Failure("Enter an absolute path or a path starting with ~.")
        }
        let path = (prefix as NSString).expandingTildeInPath
        let isDirectoryPrefix = prefix == "~" || prefix.hasSuffix("/")
        let directory = isDirectoryPrefix ? path : (path as NSString).deletingLastPathComponent
        let needle = isDirectoryPrefix ? "" : (path as NSString).lastPathComponent
        guard directory.hasPrefix("/") else { throw Command.Failure("Enter a path starting with / or ~/.") }
        let root = URL(fileURLWithPath: directory, isDirectory: true)
        let entries: [URL]
        do { entries = try await access.contents(of: root) }
        catch { throw Command.Failure(error.localizedDescription) }
        let names = entries
            .filter { url in
                let name = url.lastPathComponent
                guard needle.hasPrefix(".") || !name.hasPrefix(".") else { return false }
                return needle.isEmpty || name.range(of: needle, options: [.anchored, .caseInsensitive]) != nil
            }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let page = names.dropFirst(offset).prefix(30).map { url in
            url.path + ((try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true ? "/" : "")
        }
        return .init(paths: page, next: offset + page.count < names.count ? offset + page.count : nil)
    }
}
#endif
