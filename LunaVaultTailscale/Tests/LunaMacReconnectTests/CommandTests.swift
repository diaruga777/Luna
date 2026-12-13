import Foundation
import LunaVaultBEP
import LunaVaultTailscale
@testable import LunaVaultMacPeer
import XCTest

final class CommandTests: XCTestCase {
    private typealias Command = VaultMacCommand

    func testAutomaticCommandPrefersRegisteredNameAndKeepsValidationErrors() async throws {
        var commands = CompanionCommandRegistry()
        commands.register("echo", parse: { words in
            guard words.count == 1 else { throw Command.Failure("Expected one argument.") }
            return words[0]
        }) { word, _ in .init(text: "Registered " + word) }
        let fixture = try await Fixture(registry: commands)
        let peer = try await fixture.connect(CommandTestInputs(files: [:]))
        defer { peer.phone.stream.close() }

        for manifest in [
            Command.Manifest(script: "  echo\thello\n", arguments: [], inputs: [], outputs: []),
            Command.Manifest(script: "echo", arguments: ["hello"], inputs: [], outputs: [])
        ] {
            let id = UUID()
            let reserve = try await fixture.control(.reserveAutomatic(id, manifest), on: peer)
            XCTAssertNil(reserve.error)
            let conflict = try await fixture.control(.reserve(id, manifest), on: peer)
            XCTAssertNotNil(conflict.error)
            _ = try await fixture.control(.submit(id), on: peer)
            let done = try await finished(id, fixture: fixture, on: peer)
            XCTAssertEqual(done.state, .succeeded)
            XCTAssertEqual(done.resultText, "Registered hello")
            XCTAssertEqual(done.console, "")
            let duplicate = try await fixture.control(.reserveAutomatic(id, manifest), on: peer)
            XCTAssertEqual(duplicate.job?.state, .succeeded)
        }

        let invalid = Command.Manifest(script: "echo too many", arguments: [], inputs: [], outputs: [])
        let rejected = try await fixture.control(.reserveAutomatic(UUID(), invalid), on: peer)
        XCTAssertEqual(rejected.error, "Expected one argument.")
        let withOutput = Command.Manifest(script: "echo hello", arguments: [], inputs: [], outputs: ["out"])
        let unsupported = try await fixture.control(.reserveAutomatic(UUID(), withOutput), on: peer)
        XCTAssertNotNil(unsupported.error)

        // The explicit Bash composer bypasses the registry even for the same name.
        let bash = try await submit(invalid, fixture: fixture, on: peer)
        let result = try await finished(bash, fixture: fixture, on: peer)
        XCTAssertEqual(result.finalLine, "too many")
    }

    func testBlockedVaultFolderFailsBeforeLaunchAndOnlyANewCommandCanRun() async throws {
        let release = DispatchSemaphore(value: 0)
        let access = CompanionFileAccess(timeout: 0.1) { _ in
            release.wait()
            release.signal()
            return []
        }
        defer { release.signal() }
        let fixture = try await Fixture(access: access)
        let peer = try await fixture.connect(CommandTestInputs(files: [:]))
        defer { peer.phone.stream.close() }
        let manifest = Command.Manifest(script: "echo ran >> runs; ls", arguments: [], inputs: [], outputs: [])
        let id = UUID()
        _ = try await fixture.control(.reserveAutomatic(id, manifest), on: peer)
        _ = try await fixture.control(.submit(id), on: peer)
        let blocked = try await finished(id, fixture: fixture, on: peer)
        XCTAssertEqual(blocked.state, .failed)
        XCTAssertTrue(blocked.message?.contains("permission prompt") == true)
        XCTAssertNil(blocked.exitCode)
        release.signal()
        try await eventually { access.statusMessage == nil }
        let duplicate = try await fixture.control(.submit(id), on: peer)
        XCTAssertEqual(duplicate.job?.state, .failed)
        let marker = fixture.root.appendingPathComponent("runs")
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        let retry = UUID()
        _ = try await fixture.control(.reserveAutomatic(retry, manifest), on: peer)
        _ = try await fixture.control(.submit(retry), on: peer)
        let done = try await finished(retry, fixture: fixture, on: peer)
        XCTAssertEqual(done.state, .succeeded)
        XCTAssertTrue(done.console.contains("runs"))
        XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), "ran\n")
    }

    func testDeniedVaultFolderDoesNotBlockPrivateBashOrLoseSettingsAdvice() async throws {
        let access = CompanionFileAccess { _ in throw CocoaError(.fileReadNoPermission) }
        let fixture = try await Fixture(access: access)
        let peer = try await fixture.connect(CommandTestInputs(files: [:]))
        defer { peer.phone.stream.close() }
        let manifest = Command.Manifest(script: "ls", arguments: [], inputs: [], outputs: [])
        let id = UUID()
        _ = try await fixture.control(.reserveAutomatic(id, manifest), on: peer)
        _ = try await fixture.control(.submit(id), on: peer)
        let denied = try await finished(id, fixture: fixture, on: peer)
        XCTAssertEqual(denied.state, .failed)
        XCTAssertTrue(denied.message?.contains("Files and Folders") == true)
        let paths = try await fixture.control(.paths(prefix: "~/", offset: 0), on: peer)
        XCTAssertTrue(paths.error?.contains("Files and Folders") == true)
        let bash = try await submit(manifest, fixture: fixture, on: peer)
        let done = try await finished(bash, fixture: fixture, on: peer)
        XCTAssertEqual(done.state, .succeeded)
    }

    func testAutomaticBashMovesRelativeFileAndCollectsItFromVault() async throws {
        var commands = CompanionCommandRegistry()
        commands.register("m", parse: { $0 }) { _, _ in .init(text: "Wrong name") }
        let fixture = try await Fixture(registry: commands)
        let peer = try await fixture.connect(CommandTestInputs(files: [:]))
        defer { peer.phone.stream.close() }
        for path in ["some/path", "other/path"] {
            try FileManager.default.createDirectory(at: fixture.root.appendingPathComponent(path),
                                                    withIntermediateDirectories: true)
        }
        let contents = Data("move me".utf8)
        let source = fixture.root.appendingPathComponent("some/path/file")
        try contents.write(to: source)
        let manifest = Command.Manifest(script: """
            mv some/path/file other/path/filename || exit 1
            printf '%s' "$1" > "$LUNA_RESULT_TEXT"
            echo other/path/filename
            """, arguments: ["moved one"], inputs: [], outputs: [])
        let id = UUID()
        let reserve = try await fixture.control(.reserveAutomatic(id, manifest), on: peer)
        XCTAssertNil(reserve.error)
        _ = try await fixture.control(.submit(id), on: peer)
        let done = try await finished(id, fixture: fixture, on: peer)
        XCTAssertEqual(done.state, .succeeded, done.console)
        XCTAssertEqual(done.resultText, "moved one")
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try Data(contentsOf: fixture.root.appendingPathComponent("other/path/filename")), contents)
        let artifact = try XCTUnwrap(done.artifacts.first)
        let bytes = try await fixture.read(artifact, job: id, on: peer)
        XCTAssertEqual(bytes, contents)
    }

    func testAutomaticScriptWithFileSlotsKeepsPrivateWorkspace() async throws {
        let fixture = try await Fixture()
        let data = Data("input".utf8)
        let input = Command.Input(id: UUID(), path: "in", size: Int64(data.count), digest: SHA256Digest.hash(data))
        let peer = try await fixture.connect(CommandTestInputs(files: [input.id: data]))
        defer { peer.phone.stream.close() }
        let manifest = Command.Manifest(script: """
            test -f ./script.bash || exit 1
            cp "$LUNA_INPUT_1" "$LUNA_OUTPUT_1"
            """, arguments: [], inputs: [input], outputs: ["out"])
        let id = UUID()
        let reserve = try await fixture.control(.reserveAutomatic(id, manifest), on: peer)
        XCTAssertNil(reserve.error)
        _ = try await fixture.control(.submit(id), on: peer)
        let done = try await finished(id, fixture: fixture, on: peer)
        XCTAssertEqual(done.state, .succeeded, done.console)
        let artifact = try XCTUnwrap(done.artifacts.first)
        let bytes = try await fixture.read(artifact, job: id, on: peer)
        XCTAssertEqual(bytes, data)
    }

    func testNamedCommandRejectsShellInputAndCannotBecomeShellJob() async throws {
        var commands = CompanionCommandRegistry()
        commands.register("echo", parse: { $0 }) { arguments, _ in
            .init(text: arguments.joined(separator: " "))
        }
        let fixture = try await Fixture(registry: commands)
        let peer = try await fixture.connect(CommandTestInputs(files: [:]))
        defer { peer.phone.stream.close() }
        let job = UUID()
        let unknown = try await fixture.control(.reserveNamed(job, "printf test"), on: peer)
        XCTAssertEqual(unknown.error, "Unknown Mac command.")
        let text = "echo example"
        let reserved = try await fixture.control(.reserveNamed(job, text), on: peer)
        XCTAssertEqual(reserved.job?.state, .uploading)
        let bash = Command.Manifest(script: text, arguments: [], inputs: [], outputs: [])
        let conflict = try await fixture.control(.reserve(job, bash), on: peer)
        XCTAssertNotNil(conflict.error)
        let cancelled = try await fixture.control(.cancel(job), on: peer)
        XCTAssertEqual(cancelled.job?.state, .cancelled)
    }

    func testDefaultRegistryRejectsAllNames() throws {
        let empty = CompanionCommandRegistry()
        for input in ["", "echo", "echo test"] {
            XCTAssertThrowsError(try empty.prepare(input))
        }
        var registry = CompanionCommandRegistry()
        registry.register("echo", parse: { $0 }) { _, _ in .init() }
        XCTAssertThrowsError(try registry.prepare("echo x\0"))
        XCTAssertThrowsError(try registry.prepare("echo " + String(repeating: "x", count: 4092)))
        XCTAssertNoThrow(try registry.prepare("echo " + String(repeating: "x", count: 4091)))
    }

    func testRegisteredCommandReportsProgressAndReturnsVersionedFile() async throws {
        var commands = CompanionCommandRegistry()
        commands.register("write", parse: { args in
            guard args.count == 1 else { throw Command.Failure("Expected one word.") }
            return args[0]
        }) { word, context in
            await context.report("Writing…")
            try await Task.sleep(for: .milliseconds(500))
            let bytes = Data(word.utf8)
            let path = "result.txt"
            try bytes.write(to: context.root.appendingPathComponent(path))
            let handle = try CompanionCommandFiles(context.root).openFile(path)
            defer { try? handle.close() }
            let stamp = try CompanionCommandFiles.stamp(CompanionCommandFiles.info(handle.fileDescriptor))
            let artifact = Command.Artifact(id: context.id, name: path,
                size: Int64(bytes.count), digest: SHA256Digest.hash(bytes))
            return .init(text: "Done", files: [.init(artifact: artifact, path: path, stamp: stamp)])
        }
        let fixture = try await Fixture(registry: commands)
        let peer = try await fixture.connect(CommandTestInputs(files: [:]))
        defer { peer.phone.stream.close() }
        let job = UUID()
        let invalid = try await fixture.control(.reserveNamed(job, "write"), on: peer)
        XCTAssertEqual(invalid.error, "Expected one word.")
        let reserved = try await fixture.control(.reserveNamed(job, "write hello"), on: peer)
        XCTAssertNil(reserved.error)
        _ = try await fixture.control(.submit(job), on: peer)
        try await eventually {
            try await fixture.control(.status(job), on: peer).job?.message == "Writing…"
        }
        let done = try await finished(job, fixture: fixture, on: peer)
        XCTAssertEqual(done.state, .succeeded)
        XCTAssertEqual(done.resultText, "Done")
        let file = try XCTUnwrap(done.artifacts.first)
        XCTAssertTrue(file.available)
        let contents = try await fixture.read(file, job: job, on: peer)
        XCTAssertEqual(contents, Data("hello".utf8))
        try Data("other".utf8).write(to: fixture.root.appendingPathComponent(file.name), options: .atomic)
        let updated = try await fixture.control(.status(job), on: peer)
        XCTAssertEqual(updated.job?.artifacts.first?.available, false)
        let read = try await fixture.control(.artifact(job: job, artifact: file.id, offset: 0), on: peer)
        XCTAssertNotNil(read.error)
    }

    func testApprovedJobResumesBlocksAndLaunchesOnceAcrossReconnect() async throws {
        let fixture = try await Fixture()
        defer { fixture.listener.close() }
        let bytes = Data((0..<(Command.blockSize * 2 + 13)).map { UInt8($0 % 251) })
        let inputID = UUID(), emptyID = UUID()
        let inFlight = CommandTestInputs(files: [inputID: bytes, emptyID: Data()], dropAt: Int64(Command.blockSize))
        let name = "folder/café ' input.wav"
        let destination = "audio/Mac ' output.wav"
        let counter = fixture.root.appendingPathComponent("launches")
        let job = UUID()
        let manifest = Command.Manifest(script: """
            printf 'launch\n' >> "$2"
            test "$1" = "text ' with spaces" || exit 55
            test ! -s "$LUNA_INPUT_2" || exit 56
            cp "$LUNA_INPUT_1" "$LUNA_OUTPUT_1"
            : > ./untitled
            printf 'line one\nline two' > "$LUNA_RESULT_TEXT"
            printf 'standard output\n'
            printf '%s\n' "$2"
            printf 'standard error\n' >&2
            sleep 1
            printf 'Files: "%s" ./untitled https://example.invalid/video\n\n' "$LUNA_OUTPUT_1"
            """, arguments: ["text ' with spaces", counter.path], inputs: [
                .init(id: inputID, path: name, size: Int64(bytes.count), digest: SHA256Digest.hash(bytes)),
                .init(id: emptyID, path: "empty", size: 0, digest: SHA256Digest.hash(Data()))
            ], outputs: [destination])
        let first = try await fixture.connect(inFlight, approved: false)
        defer { first.phone.stream.close() }
        do {
            _ = try await fixture.control(.probe, on: first)
            XCTFail("An unapproved connection received a command response")
        } catch { XCTAssertTrue(error.localizedDescription.contains("Update and reopen")) }
        first.delegate.startServing(first.mac)
        let probe = try await fixture.control(.probe, on: first)
        XCTAssertEqual(probe.generation, fixture.generation)
        XCTAssertEqual(probe.supportsAutomaticCommands, true)
        let reserve = try await fixture.control(.reserve(job, manifest), on: first)
        XCTAssertEqual(reserve.job?.state, .uploading)
        let altered = Command.Manifest(script: "exit", arguments: [], inputs: [], outputs: [])
        let conflict = try await fixture.control(.reserve(job, altered), on: first)
        XCTAssertNotNil(conflict.error)
        let stale = try await fixture.control(.submit(job), on: first, generation: UUID())
        XCTAssertEqual(stale.error, "The Mac connection has changed.")
        _ = try await fixture.control(.submit(job), on: first)
        try await eventually {
            let offsets = await inFlight.offsets()
            return offsets.contains(Int64(Command.blockSize))
        }
        await first.phone.close(reason: "Fixture disconnect during upload")
        let resumedInput = CommandTestInputs(files: [inputID: bytes, emptyID: Data()])
        let second = try await fixture.connect(resumedInput)
        defer { second.phone.stream.close() }
        async let left = fixture.control(.submit(job), on: second)
        async let right = fixture.control(.submit(job), on: second)
        _ = try await (left, right)
        try await eventually {
            let state = try await fixture.control(.status(job), on: second).job?.state
            return state == .running || state?.isFinished == true
        }
        await second.phone.close(reason: "Fixture disconnect after launch")
        let third = try await fixture.connect(resumedInput)
        defer { third.phone.stream.close() }
        _ = try await fixture.control(.submit(job), on: third)
        let done = try await finished(job, fixture: fixture, on: third)
        XCTAssertEqual(done.state, .succeeded)
        XCTAssertEqual(done.exitCode, 0)
        XCTAssertEqual(done.resultText, "line one\nline two")
        XCTAssertTrue(done.console.contains("standard output"))
        XCTAssertTrue(done.console.contains("standard error"))
        XCTAssertTrue(done.finalLine.hasPrefix("Files: "))
        XCTAssertEqual(done.artifacts.map(\.name), ["Mac ' output.wav", "untitled"])
        XCTAssertEqual(done.artifacts.map(\.size), [Int64(bytes.count), 0])
        XCTAssertEqual(Set(done.logs.map(\.name)), Set(["Console.txt", "Transcript.bin", "stdout", "stderr"]))
        let offsets = await resumedInput.offsets()
        XCTAssertEqual(offsets, [Int64(Command.blockSize), Int64(Command.blockSize * 2)])
        XCTAssertEqual(try String(contentsOf: counter, encoding: .utf8), "launch\n")
        let artifact = try XCTUnwrap(done.artifacts.first)
        let downloaded = try await fixture.read(artifact, job: job, on: third)
        XCTAssertEqual(downloaded, bytes)
        XCTAssertEqual(SHA256Digest.hash(downloaded), artifact.digest)
        let duplicate = try await fixture.control(.reserve(job, manifest), on: third)
        XCTAssertEqual(duplicate.job?.state, .succeeded)
        _ = try await fixture.control(.delete(job), on: third)
        let deleted = try await fixture.control(.reserve(job, manifest), on: third)
        XCTAssertNotNil(deleted.error)
    }

    func testStatusDistinguishesExitAndMissingAndIgnoresSymlinks() async throws {
        let fixture = try await Fixture()
        defer { fixture.listener.close() }
        let connected = try await fixture.connect(CommandTestInputs(files: [:]))
        defer { connected.phone.stream.close() }
        let outside = fixture.root.appendingPathComponent("existing.txt")
        try Data("unchecked".utf8).write(to: outside)
        let link = Command.Manifest(script: """
            ln -s "$1" "$LUNA_OUTPUT_1"
            mkfifo "$LUNA_OUTPUT_2"
            printf '\\033[31mDownloading\rDone\\033[0m\n'
            printf '  \n'
            """, arguments: [outside.path], inputs: [], outputs: ["link", "fifo"])
        let id = try await submit(link, fixture: fixture, on: connected)
        let done = try await finished(id, fixture: fixture, on: connected)
        XCTAssertEqual(done.state, .missingOutputs)
        XCTAssertEqual(done.missing, ["link", "fifo"])
        XCTAssertEqual(done.artifacts, [])
        XCTAssertEqual(done.finalLine, "Done")
        XCTAssertFalse(done.console.contains("Downloading"))

        let failure = Command.Manifest(script: """
            : > "$LUNA_RESULT_TEXT"
            printf 'last message'
            exit 21
            """, arguments: [], inputs: [], outputs: ["missing"])
        let failed = try await submit(failure, fixture: fixture, on: connected)
        let outcome = try await finished(failed, fixture: fixture, on: connected)
        XCTAssertEqual(outcome.state, .failed)
        XCTAssertEqual(outcome.exitCode, 21)
        XCTAssertEqual(outcome.finalLine, "last message")
        XCTAssertEqual(outcome.resultText, "")
    }

    func testQuietCommandOffersTransientHelpWithoutChangingOutputOrStoppingJob() async throws {
        let fixture = try await Fixture()
        let peer = try await fixture.connect(CommandTestInputs(files: [:]))
        defer { peer.phone.stream.close() }
        let id = UUID(), owner = UUID()
        _ = try await fixture.control(.terminalStart(id: id, cols: 80, rows: 24), on: peer)
        _ = try await fixture.control(.terminalAttach(id: id, controller: owner), on: peer)
        let input = Data("sleep 30\n".utf8).base64EncodedString()
        _ = try await fixture.control(.terminalWrite(id: id, controller: owner, encoded: input), on: peer)
        let job = try await submit(.init(script: "sleep 10; echo ready", arguments: [], inputs: [], outputs: []),
                                   fixture: fixture, on: peer)
        let initial = try await fixture.control(.terminalStatus(id), on: peer)
        XCTAssertNil(initial.terminal?.message)
        try await eventually {
            try await fixture.control(.terminalStatus(id), on: peer).terminal?.message?.contains("permission prompt") == true
        }
        let quiet = try await fixture.control(.status(job), on: peer)
        XCTAssertEqual(quiet.job?.state, .running)
        XCTAssertTrue(quiet.job?.message?.contains("permission prompt") == true)
        _ = try await fixture.control(.terminalWrite(id: id, controller: owner, encoded: "Aw=="), on: peer)
        let resumed = try await fixture.control(.terminalStatus(id), on: peer)
        XCTAssertNil(resumed.terminal?.message)
        let done = try await finished(job, fixture: fixture, on: peer)
        XCTAssertEqual(done.state, .succeeded)
        XCTAssertEqual(done.console, "ready\n")
        XCTAssertNil(done.message)
        await fixture.service.shutdown()
    }

    func testTerminalResizeReplayOwnershipAndInterrupt() async throws {
        let fixture = try await Fixture()
        defer { fixture.listener.close() }
        let initial = try await fixture.connect(CommandTestInputs(files: [:]))
        defer { initial.phone.stream.close() }
        let id = UUID(), owner = UUID(), nextOwner = UUID()
        let started = try await fixture.control(.terminalStart(id: id, cols: 80, rows: 24), on: initial)
        XCTAssertEqual(started.terminal?.ended, false)
        _ = try await fixture.control(.terminalAttach(id: id, controller: owner), on: initial)
        let resized = try await fixture.control(.terminalResize(id: id, controller: owner, cols: 97, rows: 36), on: initial)
        XCTAssertNil(resized.error)
        _ = try await fixture.control(.terminalWrite(id: id, controller: owner, encoded:
            Data("stty size; tput smcup; printf '%s%s\\n' luna- terminal-ready; tput rmcup\n".utf8).base64EncodedString()), on: initial)
        try await eventually {
            let bytes = try await fixture.bytes(.terminalRead(id: id, offset: 0), on: initial)
            let output = String(decoding: bytes, as: UTF8.self)
            return output.contains("36 97") && output.contains("luna-terminal-ready") && output.contains("\u{1b}[?1049h")
        }
        let reattached = try await fixture.connect(CommandTestInputs(files: [:]))
        defer { reattached.phone.stream.close() }
        _ = try await fixture.control(.terminalAttach(id: id, controller: nextOwner), on: reattached)
        let oldWrite = try await fixture.control(.terminalWrite(id: id, controller: owner, encoded: "Cg=="), on: initial)
        XCTAssertNotNil(oldWrite.error)
        let replay = try await fixture.bytes(.terminalRead(id: id, offset: 0), on: reattached)
        XCTAssertTrue(String(decoding: replay, as: UTF8.self).contains("luna-terminal-ready"))
        _ = try await fixture.control(.terminalWrite(id: id, controller: nextOwner, encoded: Data("sleep 30\n".utf8).base64EncodedString()), on: reattached)
        try await Task.sleep(for: .milliseconds(150))
        _ = try await fixture.control(.terminalWrite(id: id, controller: nextOwner, encoded: "Aw=="), on: reattached)
        _ = try await fixture.control(.terminalWrite(id: id, controller: nextOwner, encoded:
            Data("printf '%s%s\\n' luna- interrupted\n".utf8).base64EncodedString()), on: reattached)
        try await eventually {
            let bytes = try await fixture.bytes(.terminalRead(id: id, offset: Int64(replay.count)), on: reattached)
            return String(decoding: bytes, as: UTF8.self).contains("luna-interrupted")
        }
        await fixture.service.revoke(generation: fixture.generation)
        let ended = try await fixture.control(.terminalStatus(id), on: reattached)
        XCTAssertEqual(ended.terminal?.ended, true)
    }

    func testCancelledProcessGroupAndInterruptedLaunchClaim() async throws {
        let fixture = try await Fixture()
        defer { fixture.listener.close() }
        let connected = try await fixture.connect(CommandTestInputs(files: [:]))
        defer { connected.phone.stream.close() }
        let manifest = Command.Manifest(script: #"""
            (trap '' TERM; exec sleep 30) &
            printf '%s\n' "$!"
            wait
            """#, arguments: [], inputs: [], outputs: [])
        let id = try await submit(manifest, fixture: fixture, on: connected)
        try await eventually { try await fixture.control(.status(id), on: connected).job?.finalLine.isEmpty == false }
        let running = try await fixture.control(.status(id), on: connected)
        let child = try XCTUnwrap(running.job.flatMap { Int32($0.finalLine) })
        XCTAssertEqual(kill(child, 0), 0)
        _ = try await fixture.control(.cancel(id), on: connected)
        let cancelled = try await finished(id, fixture: fixture, on: connected)
        XCTAssertEqual(cancelled.state, .cancelled)
        try await eventually { kill(child, 0) != 0 && errno == ESRCH }

        // Simulate a process that already claimed the job when the companion
        // died. Recovery reads the on-disk claim and never invokes Bash again.
        let file = fixture.root.appendingPathComponent("jobs/\(fixture.generation)/\(id)/job.json")
        var record = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var snapshot = try XCTUnwrap(record["snapshot"] as? [String: Any])
        snapshot["state"] = "running"
        record["snapshot"] = snapshot
        try JSONSerialization.data(withJSONObject: record).write(to: file, options: .atomic)
        let retry = try await fixture.control(.submit(id), on: connected)
        XCTAssertEqual(retry.job?.state, .interrupted)
        XCTAssertEqual(retry.job?.finalLine, String(child))
    }

    func testConsoleCapUTF8AndFinalLinePathParsing() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = try CompanionCommandFiles(root)
        let console = try CompanionCommandConsole(files: files)
        let large = String(repeating: "é", count: Command.inlineLimit * 2)
        XCTAssertTrue(console.append(stream: 0, data: Data((large + "\n").utf8)))
        XCTAssertTrue(console.append(stream: 0, data: Data([0xf0, 0x9f])))
        XCTAssertTrue(console.append(stream: 1, data: Data("warning\n".utf8)))
        XCTAssertTrue(console.append(stream: 0, data: Data([0x92, 0xa1])))
        console.finish()
        var snapshot = Command.Snapshot(id: UUID())
        console.snapshot(&snapshot)
        XCTAssertTrue(snapshot.consoleTruncated)
        XCTAssertTrue(snapshot.console.hasSuffix("warning\n💡"))
        XCTAssertFalse(snapshot.console.contains("�"))
        XCTAssertEqual(snapshot.consoleSize, Int64(large.utf8.count + "\nwarning\n💡".utf8.count))
        XCTAssertEqual(snapshot.finalLine, "💡")
        XCTAssertEqual(CompanionCommandArtifacts.candidates(in: """
            result "/tmp/Space ' and quote.txt" ./local file://localhost/tmp/a
            """).dropFirst(), ["/tmp/Space ' and quote.txt", "./local", "file://localhost/tmp/a"])
        XCTAssertNil(CompanionCommandArtifacts.fileURL("https://example.invalid/output", cwd: root))
        XCTAssertNil(CompanionCommandArtifacts.fileURL("file://another-host/tmp/output", cwd: root))
        XCTAssertThrowsError(try Command.validatePaths(["output", "output/child"]))
        XCTAssertThrowsError(try Command.validatePaths(["one/café", "one/cafe\u{301}"]))
        XCTAssertThrowsError(try Command.validatePaths(["One/file", "one/other"]))
        XCTAssertThrowsError(try Command.validatePaths(["../outside"]))
    }

    private func submit(_ manifest: Command.Manifest, fixture: Fixture, on peer: Fixture.Peer) async throws -> UUID {
        let id = UUID()
        let reserve = try await fixture.control(.reserve(id, manifest), on: peer)
        XCTAssertNil(reserve.error)
        let submitted = try await fixture.control(.submit(id), on: peer)
        XCTAssertNil(submitted.error)
        return id
    }

    private func finished(_ id: UUID, fixture: Fixture, on peer: Fixture.Peer) async throws -> Command.Snapshot {
        try await eventually { try await fixture.control(.status(id), on: peer).job?.state.isFinished == true }
        let result = try await fixture.control(.status(id), on: peer)
        return try XCTUnwrap(result.job)
    }

    private func eventually(_ verify: () async throws -> Bool) async throws {
        let limit = ContinuousClock.now.advanced(by: .seconds(10))
        repeat {
            if try await verify() { return }
            try await Task.sleep(for: .milliseconds(60))
        } while .now < limit
        throw Command.Failure("Timed out waiting for fixture")
    }

    private final class Fixture: @unchecked Sendable {
        struct Peer {
            let mac: BEPConnection
            let phone: BEPConnection
            let delegate: CompanionBEPDelegate
            let inputs: CommandTestInputs
        }
        let root: URL
        let listener: LunaVaultGoListener
        let mac: LunaVaultGoTransport
        let phone: LunaVaultGoTransport
        let service: CompanionCommandService
        let generation = UUID()
        let route: VaultPeerAddress

        init(registry: CompanionCommandRegistry = .init(), access: CompanionFileAccess = .shared) async throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            mac = LunaVaultGoTransport(configuration: .init(stateDirectory: root.appendingPathComponent("mac")))
            phone = LunaVaultGoTransport(configuration: .init(stateDirectory: root.appendingPathComponent("phone")))
            service = CompanionCommandService(root: root.appendingPathComponent("jobs"), registry: registry, access: access)
            listener = try await mac.listen(bindAddress: "127.0.0.1:0")
            let addresses = await listener.announcedAddresses
            route = try XCTUnwrap(addresses.compactMap(VaultPeerAddress.init(syncthingURL:)).first)
        }

        deinit { listener.close(); try? FileManager.default.removeItem(at: root) }

        func connect(_ inputs: CommandTestInputs, approved: Bool = true) async throws -> Peer {
            let macID = try mac.identity()
            let dialed = try await phone.dial(route, expecting: macID)
            let accepted = try await listener.accept()
            XCTAssertEqual(accepted.device, try phone.identity())
            let index = try CompanionIndex(databaseURL: root.appendingPathComponent("test.sqlite"))
            let delegate = CompanionBEPDelegate(rootURL: root, index: index, localDevice: macID,
                folderID: "vault", commandRequest: { [service, generation, root] request, connection, serving in
                    await service.respond(to: request, on: connection, generation: generation,
                        authorized: serving, paired: { true }, vaultRoot: root)
                })
            let hello = BEPHello(deviceName: "Test", clientName: "Test", clientVersion: "1")
            let local = BEPConnection(stream: accepted.stream, peerDevice: accepted.device, localHello: hello, delegate: delegate)
            let remote = BEPConnection(stream: dialed, peerDevice: macID, localHello: hello, delegate: inputs)
            async let starting = local.start()
            _ = try await remote.start()
            _ = try await starting
            try await local.send(clusterConfig: .init(folders: []))
            try await remote.send(clusterConfig: .init(folders: []))
            if approved { delegate.startServing(local) }
            return Peer(mac: local, phone: remote, delegate: delegate, inputs: inputs)
        }

        func control(_ operation: Command.Operation, on peer: Peer, generation: UUID? = nil) async throws -> Command.Reply {
            let data = try await peer.phone.vaultCommand(.init(generation: generation ?? self.generation, operation: operation))
            return try JSONDecoder().decode(Command.Reply.self, from: data)
        }

        func bytes(_ operation: Command.Operation, on peer: Peer) async throws -> Data {
            try Command.readBlock(await peer.phone.vaultCommand(.init(generation: generation, operation: operation)))
        }

        func read(_ artifact: Command.Artifact, job: UUID, on peer: Peer) async throws -> Data {
            var data = Data()
            while data.count < artifact.size {
                let block = try await bytes(.artifact(job: job, artifact: artifact.id, offset: Int64(data.count)), on: peer)
                guard !block.isEmpty else { throw Command.Failure("An artifact was cut short") }
                data.append(block)
            }
            return data
        }
    }
}

private actor CommandTestInputs: BEPConnectionDelegate {
    let files: [UUID: Data]
    let dropAt: Int64?
    private var requested: [Int64] = []

    init(files: [UUID: Data], dropAt: Int64? = nil) {
        self.files = files; self.dropAt = dropAt
    }

    func offsets() -> [Int64] { requested }
    func connection(_ connection: BEPConnection, didReceive clusterConfig: BEPClusterConfig) async {}
    func connection(_ connection: BEPConnection, didReceive index: BEPIndex) async {}
    func connection(_ connection: BEPConnection, didCloseWith error: Error?) async {}
    func connection(_ connection: BEPConnection, serve request: BEPRequest) async -> Result<Data, BEPErrorCode> {
        guard let range = try? VaultMacCommand.InputRange(wire: request), let file = files[range.input],
              range.offset <= file.count - range.size else { return .failure(.invalidFile) }
        requested.append(range.offset)
        if dropAt == range.offset {
            connection.stream.close()
            return .failure(.generic)
        }
        return .success(VaultMacCommand.block(file.dropFirst(Int(range.offset)).prefix(range.size)))
    }
}
