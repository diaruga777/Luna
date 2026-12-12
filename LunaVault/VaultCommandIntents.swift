import AppIntents
import Foundation
import LunaVaultBEP
import LunaVaultUI

struct MacCommandJobEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Command")
    static let defaultQuery = MacCommandJobQuery()
    let id: UUID
    @Property(title: "Job ID") var jobID: String
    @Property(title: "State") var state: String
    @Property(title: "Created") var created: Date
    private let stateValue: VaultMacCommand.State

    var snapshot: VaultMacCommand.Snapshot {
        var snapshot = VaultMacCommand.Snapshot(id: id, created: created)
        snapshot.state = stateValue
        return snapshot
    }

    var displayRepresentation: DisplayRepresentation {
        let date = created.formatted(date: .abbreviated, time: .shortened)
        return .init(title: "Command · \(date)", subtitle: "\(state)")
    }

    init(_ job: VaultMacCommand.Snapshot) {
        id = job.id
        stateValue = job.state
        jobID = job.id.uuidString
        state = job.state.title
        created = job.created
    }
}

struct MacCommandJobQuery: EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [MacCommandJobEntity] {
        let client = try await VaultConnectedWiring.commandClient()
        var byID = Dictionary(uniqueKeysWithValues: await client.localRecent().map { ($0.id, $0) })
        if identifiers.contains(where: { byID[$0] == nil }), let connection = try? await client.connection(),
           let remote = try? await client.recent(on: connection) {
            for job in remote { byID[job.id] = job }
        }
        return identifiers.compactMap { byID[$0] }.map(MacCommandJobEntity.init)
    }

    func suggestedEntities() async throws -> [MacCommandJobEntity] {
        let client = try await VaultConnectedWiring.commandClient()
        if let connection = try? await client.connection(), let jobs = try? await client.recent(on: connection) {
            return jobs.map(MacCommandJobEntity.init)
        }
        return await client.localRecent().map(MacCommandJobEntity.init)
    }

    func entities(matching string: String) async throws -> [MacCommandJobEntity] {
        try await suggestedEntities().filter {
            $0.jobID.localizedCaseInsensitiveContains(string) || $0.state.localizedCaseInsensitiveContains(string)
                || $0.created.formatted(date: .abbreviated, time: .shortened).localizedCaseInsensitiveContains(string)
        }
    }
}

struct MacCommandArtifactEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Command File")
    static let defaultQuery = MacCommandArtifactQuery()
    let id: String
    @Property(title: "File Name") var name: String
    @Property(title: "Size (Bytes)") var byteCount: Int
    @Property(title: "Available") var available: Bool

    var displayRepresentation: DisplayRepresentation { .init(title: "\(name)") }

    init(_ item: VaultMacCommand.Artifact, job: UUID) {
        id = "\(job)/\(item.id)"
        name = item.name
        byteCount = Int(item.size)
        available = item.available
    }
}

struct MacCommandArtifactQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [MacCommandArtifactEntity] {
        let client = try await VaultConnectedWiring.commandClient()
        var result: [MacCommandArtifactEntity] = []
        for id in identifiers {
            let parts = id.split(separator: "/")
            guard parts.count == 2, let job = UUID(uuidString: String(parts[0])),
                  let item = UUID(uuidString: String(parts[1])),
                  let artifact = await client.localSnapshot(job)?.artifacts.first(where: { $0.id == item }) else { continue }
            result.append(.init(artifact, job: job))
        }
        return result
    }
}

struct MacCommandResultEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Command Result")
    static let defaultQuery = MacCommandResultQuery()
    let id: String
    @Property(title: "Job") var job: MacCommandJobEntity
    @Property(title: "Job ID") var jobID: String
    @Property(title: "State") var state: String
    @Property(title: "Exit Code") var exitCode: Int?
    @Property(title: "Termination Signal") var signal: Int?
    @Property(title: "Wait Timed Out") var waitTimedOut: Bool
    @Property(title: "Console Output") var console: String
    @Property(title: "Console Output Truncated") var consoleTruncated: Bool
    @Property(title: "Final Line") var finalLine: String
    @Property(title: "Result Text") var resultText: String?
    @Property(title: "Output Files") var artifacts: [MacCommandArtifactEntity]
    @Property(title: "Files") var files: [IntentFile]
    @Property(title: "Missing Output Paths") var missing: [String]
    @Property(title: "Files Pending") var filesPending: Bool
    @Property(title: "Message") var message: String?
    @Property(title: "Connection Problem") var connectionProblem: String?

    var displayRepresentation: DisplayRepresentation {
        .init(title: "Command · \(state)")
    }

    init(id: UUID, result: VaultMacCommandClient.Result) {
        let snapshot = result.snapshot
        self.id = "\(snapshot.id)/\(id)"
        job = .init(snapshot)
        jobID = snapshot.id.uuidString
        state = snapshot.state.title
        exitCode = snapshot.exitCode.map(Int.init)
        signal = snapshot.signal.map(Int.init)
        waitTimedOut = result.waitTimedOut
        console = snapshot.console
        consoleTruncated = snapshot.consoleTruncated
        finalLine = snapshot.finalLine
        resultText = snapshot.resultText
        artifacts = snapshot.artifacts.map { .init($0, job: snapshot.id) }
        files = Self.intentFiles(result.files)
        missing = snapshot.missing
        filesPending = files.count < snapshot.artifacts.filter(\.available).count
        message = snapshot.message
        connectionProblem = result.connectionProblem
    }

    static func parseID(_ id: String) -> (job: UUID, invocation: UUID)? {
        let parts = id.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let job = UUID(uuidString: String(parts[0])),
              let invocation = UUID(uuidString: String(parts[1])) else { return nil }
        return (job, invocation)
    }

    static func intentFiles(_ urls: [URL]) -> [IntentFile] {
        urls.filter { FileManager.default.fileExists(atPath: $0.path) }.map { url in
            var file = IntentFile(fileURL: url, filename: url.lastPathComponent)
            file.removedOnCompletion = false
            return file
        }
    }
}

struct MacCommandResultQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [MacCommandResultEntity] {
        let client = try await VaultConnectedWiring.commandClient()
        var results: [MacCommandResultEntity] = []
        for id in identifiers {
            if let key = MacCommandResultEntity.parseID(id),
               let result = try? await client.invocation(key.invocation, job: key.job) {
                results.append(.init(id: key.invocation, result: result))
            }
        }
        return results
    }
}

struct RunMacCommandIntent: AppIntent {
    static let title: LocalizedStringResource = "Run Command"
    static let description = IntentDescription("Run a Bash script. Arguments become $1, $2 and so on. Use $LUNA_INPUT_1 and $LUNA_OUTPUT_1 for attached files and declared outputs. Write an optional text result to $LUNA_RESULT_TEXT.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Bash Script", inputOptions: .init(keyboardType: .asciiCapable,
        capitalizationType: .none, multiline: true, autocorrect: false, smartQuotes: false, smartDashes: false)) var script: String
    @Parameter(title: "Arguments") var arguments: [String]?
    @Parameter(title: "Input Files", inputConnectionBehavior: .connectToPreviousIntentResult) var files: [IntentFile]?
    @Parameter(title: "Input Paths", description: "Optional relative path for each input file. An empty entry keeps that file’s name.") var inputs: [String]?
    @Parameter(title: "Output Paths", description: "Relative paths to files the script will create.") var outputs: [String]?
    @Parameter(title: "Timeout (Seconds)", description: "Maximum time to wait, including file transfers. A command can finish after this action stops waiting.", default: 30, inclusiveRange: (1, 120)) var timeout: Int

    static var parameterSummary: some ParameterSummary {
        Summary("Run \(\.$script)") {
            \.$arguments
            \.$files
            \.$inputs
            \.$outputs
            \.$timeout
        }
    }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<MacCommandResultEntity> {
        let start = ContinuousClock.now
        let client = try VaultConnectedWiring.commandClient()
        let attachments = files ?? []
        let id = try await client.create(script: script, arguments: arguments ?? [],
            names: attachments.map(\.filename), paths: inputs ?? [], outputs: outputs ?? [])
        let result = try await MacCommandIntentWait.perform(client: client, job: id, start: start, timeout: timeout) {
            for (index, file) in attachments.enumerated() {
                try Task.checkCancellation()
                let url = file.fileURL
                try await client.stage(.init(url: url, data: url == nil ? file.data : nil), slot: index, in: id)
            }
            try await client.follow(id, waitForCompletion: true, collect: true)
        }
        return .result(value: result)
    }
}

struct SendMacCommandIntent: AppIntent {
    static let title: LocalizedStringResource = "Send Mac Command"
    static let description = IntentDescription("Send a command to your paired Mac and return its result.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Command", inputOptions: .init(keyboardType: .asciiCapable,
        capitalizationType: .none, multiline: false, autocorrect: false, smartQuotes: false, smartDashes: false)) var commandText: String
    @Parameter(title: "Timeout (Seconds)", default: 30, inclusiveRange: (1, 120)) var timeout: Int

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<MacCommandResultEntity> {
        let start = ContinuousClock.now
        let client = try VaultConnectedWiring.commandClient()
        let id = try await client.create(command: commandText)
        let result = try await MacCommandIntentWait.perform(client: client, job: id, start: start, timeout: timeout) {
            try await client.follow(id, waitForCompletion: true, collect: true)
        }
        return .result(value: result)
    }
}

struct GetMacCommandResultIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Command Result"
    static let description = IntentDescription("Find an earlier command and collect its available output files. Turn off waiting to get the current state while the command runs.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Command") var command: MacCommandJobEntity
    @Parameter(title: "Wait for Completion", default: true) var wait: Bool
    @Parameter(title: "Timeout (Seconds)", default: 30, inclusiveRange: (1, 120)) var timeout: Int

    static var parameterSummary: some ParameterSummary {
        Summary("Get result for \(\.$command)") {
            \.$wait
            \.$timeout
        }
    }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<MacCommandResultEntity> {
        let start = ContinuousClock.now
        let client = try VaultConnectedWiring.commandClient()
        let id = command.id
        let wait = wait
        let result = try await MacCommandIntentWait.perform(client: client, job: id, start: start, timeout: timeout, fallback: command.snapshot) {
            try await client.follow(id, waitForCompletion: wait, collect: true)
        }
        return .result(value: result)
    }
}

struct OpenMacCommandIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Command"
    static let description = IntentDescription("Open the command in Vault to follow its output, resume missing uploads or open its files.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Command") var target: MacCommandJobEntity

    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$target) in Vault") }

    @MainActor func perform() async throws -> some IntentResult {
        VaultConnectedWiring.openCommand(target.id)
        return .result()
    }
}

struct GetMacCommandFilesIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Command Files"
    static let description = IntentDescription("Pass the files already collected in a command result to the next Shortcut action.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Command Result") var result: MacCommandResultEntity

    static var parameterSummary: some ParameterSummary { Summary("Get files from \(\.$result)") }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        let client = try VaultConnectedWiring.commandClient()
        guard let key = MacCommandResultEntity.parseID(result.id) else {
            throw VaultMacCommand.Failure("This command result is unavailable.")
        }
        let stored = try await client.invocation(key.invocation, job: key.job)
        return .result(value: MacCommandResultEntity.intentFiles(stored.files))
    }
}

@MainActor private enum MacCommandIntentWait {
    private enum End: Sendable {
        case success, timedOut, problem(String)
    }

    static func perform(client: VaultMacCommandClient, job: UUID, start: ContinuousClock.Instant, timeout: Int,
                        fallback: VaultMacCommand.Snapshot? = nil,
                        operation: @escaping @Sendable () async throws -> Void) async throws -> MacCommandResultEntity {
        VaultConnectedWiring.beginCommandWait()
        defer { VaultConnectedWiring.endCommandWait() }
        let seconds = min(VaultMacCommand.maximumWait, max(1, timeout))
        let deadline = start.advanced(by: .seconds(seconds) - .milliseconds(300))
        let (events, continuation) = AsyncStream<End>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let work = Task {
            do { try await operation(); continuation.yield(.success) }
            catch {
                if !Task.isCancelled { continuation.yield(.problem(error.localizedDescription)) }
            }
        }
        let timer = Task {
            do { try await ContinuousClock().sleep(until: deadline); continuation.yield(.timedOut) }
            catch { return }
        }
        var iterator = events.makeAsyncIterator()
        let end = await iterator.next()
        continuation.finish()
        work.cancel()
        timer.cancel()
        try Task.checkCancellation()
        let timedOut: Bool
        let problem: String?
        switch end {
        case .success: timedOut = false; problem = nil
        case .timedOut, nil: timedOut = true; problem = nil
        case .problem(let message): timedOut = false; problem = message
        }
        let result = try await client.result(job, timedOut: timedOut, problem: problem, fallback: fallback)
        let id = UUID()
        try await client.storeInvocation(id, result: result)
        return MacCommandResultEntity(id: id, result: result)
    }
}
