import XCTest
import UIKit
import os
import LunaVaultBEP
import LunaVaultStore
import LunaVaultSync
import LunaVaultMacPeer
import LunaVaultTailscale
import LunaVaultUI

final class VaultConnectedPairingTests: XCTestCase {
    private var directory: URL!
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("PairingTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: directory) }

    func testDemoMacUsesTheConnectedRuntimeForBrowseSyncAndSearch() async throws {
        let peer = try VaultDemoMac(temporaryDirectory: directory)
        let store = try VaultFolderStore(rootURL: peer.phoneRoot)
        try store.savePeer(VaultPeerRecord(deviceID: peer.macID, name: VaultDemoMac.name,
            manualAddresses: [VaultDemoMac.address], folderID: VaultDemoMac.folderID, lastConnectedAt: Date()))
        let runtime = try VaultConnectedRuntime(store: store, dialer: peer, lookup: nil, localID: peer.phoneID)
        await runtime.reconnect()
        let status = await runtime.connectionStatus()
        XCTAssertEqual(status, .connected)

        let projects = try await runtime.children(of: "Projects")
        XCTAssertEqual(Set(projects.map(\.name)), ["Field Notes.txt", "Reading List.txt"])
        let downloaded = try await runtime.fileURL(named: "Welcome.txt")
        XCTAssertTrue(try String(contentsOf: downloaded, encoding: .utf8).hasPrefix("Lorem ipsum"))
        try await runtime.rebuildIndex()
        let results = try await runtime.search("Lorem ipsum", limit: 20)
        XCTAssertEqual(results.map(\.name), ["Welcome.txt"])

        let locations = try await runtime.macDirectory(path: nil, offset: 0, showHidden: false)
        let documents = try XCTUnwrap(locations.entries.first { $0.name == "Documents" })
        let contents = try await runtime.macDirectory(path: documents.path, offset: 0, showHidden: false)
        let sample = try XCTUnwrap(contents.entries.first)
        let preview = try await runtime.macFileURL(path: sample.path)
        defer { try? FileManager.default.removeItem(at: preview.deletingLastPathComponent()) }
        XCTAssertEqual(try Data(contentsOf: preview), try Data(contentsOf: downloaded))
        do {
            _ = try await runtime.macDirectory(path: NSHomeDirectory(), offset: 0, showHidden: true)
            XCTFail("The browser must only expose the demo Mac's virtual paths")
        } catch is VaultMacBrowseError { }
        let disks = try await runtime.macStorage()
        XCTAssertEqual(disks.volumes.first?.id, "demo")

        try await runtime.importFile(at: downloaded, named: "Imported.txt")
        try await runtime.waitForUpload(names: ["Imported.txt"], timeout: 5)
        try await runtime.deleteItem(named: "Imported.txt")
        for _ in 0..<100 {
            if try store.pendingLocalChanges().isEmpty { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(try store.pendingLocalChanges().isEmpty)
        await runtime.stop()
        await runtime.reconnect()
        let files = try await runtime.children(of: "")
        XCTAssertTrue(files.contains { $0.name == "Welcome.txt" })
        XCTAssertFalse(files.contains { $0.name == "Imported.txt" })
        await runtime.stop()
    }

    func testDemoTerminalRenamesTheFileInVault() async throws {
        let peer = try VaultDemoMac(temporaryDirectory: directory)
        let store = try VaultFolderStore(rootURL: peer.phoneRoot)
        try store.savePeer(VaultPeerRecord(deviceID: peer.macID, name: VaultDemoMac.name,
            manualAddresses: [VaultDemoMac.address], folderID: VaultDemoMac.folderID, lastConnectedAt: Date()))
        let runtime = try VaultConnectedRuntime(store: store, dialer: peer, lookup: nil, localID: peer.phoneID, demoFiles: true)
        try await peer.seedLocalFiles(at: runtime.localFiles.root)
        let client = try VaultMacCommandClient(runtime: runtime, shell: VaultShellBridge.shell, demo: true)
        let connection = try await client.connection()
        let id = UUID(), controller = UUID()
        _ = try await client.control(.terminalStart(id: id, cols: 80, rows: 24), on: connection)
        _ = try await client.control(.terminalAttach(id: id, controller: controller), on: connection)
        let command = Data("mv Welcome.txt 'My Notes.txt'\rcat 'My Notes.txt'\r".utf8)
        _ = try await client.control(.terminalWrite(id: id, controller: controller, encoded: command.base64EncodedString()),
                                     on: connection)
        var output = Data()
        for _ in 0..<100 {
            let bytes = try await client.bytes(.terminalRead(id: id, offset: Int64(output.count)), on: connection)
            output.append(bytes)
            if String(decoding: output, as: UTF8.self).contains("Lorem ipsum dolor sit amet") { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        _ = try await client.control(.terminalClose(id), on: connection)
        let files = try await runtime.children(of: "")
        let transcript = String(decoding: output, as: UTF8.self)
        XCTAssertTrue(transcript.contains("Lorem ipsum dolor sit amet"), transcript)
        XCTAssertTrue(files.contains { $0.name == "My Notes.txt" })
        XCTAssertFalse(files.contains { $0.name == "Welcome.txt" })
    }

    func testUnpairedCommandStagesInputsAndCollectsOutputs() async throws {
        let peer = try VaultDemoMac(temporaryDirectory: directory)
        let store = try VaultFolderStore(rootURL: peer.phoneRoot)
        let runtime = try VaultConnectedRuntime(store: store, dialer: peer, lookup: nil, localID: peer.phoneID)
        let client = try VaultMacCommandClient(runtime: runtime, shell: VaultShellBridge.shell, historyDirectory: directory)
        let id = try await client.create(script: """
            files=("$LUNA_INPUT_1")
            tr a-z A-Z < "${files[0]}" > "$LUNA_OUTPUT_1"
            echo "$1" > "$LUNA_RESULT_TEXT"
            """, arguments: ["Success"], names: ["notes.txt"], paths: [], outputs: ["report.txt"], preferMacCommand: true)
        try await client.stage(.init(url: nil, data: Data("test".utf8)), slot: 0, in: id)
        try await client.follow(id, waitForCompletion: true, collect: true)
        let result = try await client.result(id, timedOut: false, problem: nil)
        XCTAssertEqual(result.snapshot.state, .succeeded)
        XCTAssertEqual(result.snapshot.resultText?.trimmingCharacters(in: .newlines), "Success")
        XCTAssertEqual(try String(contentsOf: XCTUnwrap(result.files.first), encoding: .utf8), "TEST")
    }

    func testCancellingALocalCommandStopsTheScript() async throws {
        let peer = try VaultDemoMac(temporaryDirectory: directory)
        let store = try VaultFolderStore(rootURL: peer.phoneRoot)
        let runtime = try VaultConnectedRuntime(store: store, dialer: peer, lookup: nil, localID: peer.phoneID)
        let client = try VaultMacCommandClient(runtime: runtime, shell: VaultShellBridge.shell, historyDirectory: directory)
        let id = try await client.create(script: "sleep 10; touch /vault/ran.txt", arguments: [], names: [], paths: [], outputs: [])
        let connection = try await client.connection(for: id)
        let started = try await client.update(id, on: connection)
        XCTAssertEqual(started.state, .running)
        try await Task.sleep(for: .milliseconds(75))
        let cancelTime = ContinuousClock.now
        try await client.cancel(id, on: connection)
        try await client.follow(id, waitForCompletion: true, collect: false)
        XCTAssertLessThan(cancelTime.duration(to: .now), .seconds(4))
        let result = try await client.result(id, timedOut: false, problem: nil)
        XCTAssertEqual(result.snapshot.state, .cancelled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: runtime.localFiles.root.appendingPathComponent("ran.txt").path))
    }

    func testPairedCommandAndTerminalUseTheAuthenticatedPeer() async throws {
        let phone = try DeviceID(bytes: Data(repeating: 1, count: 32))
        let mac = try DeviceID(bytes: Data(repeating: 2, count: 32))
        let store = try VaultFolderStore(rootURL: directory.appendingPathComponent("Phone"))
        try store.savePeer(VaultPeerRecord(deviceID: mac, name: "Mac",
            manualAddresses: [.tcp(host: "localhost", port: 22000)], folderID: "vault", lastConnectedAt: Date()))
        let (phoneStream, macStream) = PipeByteStream.pair()
        let peer = RecordingCommandPeer()
        let server = BEPConnection(stream: macStream, peerDevice: phone,
            localHello: BEPHello(deviceName: "Mac", clientName: "Test", clientVersion: "1"), delegate: peer)
        let runtime = try VaultConnectedRuntime(store: store, dialer: StreamDialer(stream: phoneStream), lookup: nil, localID: phone)
        let client = try VaultMacCommandClient(runtime: runtime, shell: VaultShellBridge.shell, historyDirectory: directory)
        let startup = Task {
            try await server.start()
            try await server.send(clusterConfig: BEPClusterConfig(folders: [BEPFolder(id: "vault", label: "Vault",
                devices: [BEPDevice(id: mac, name: "Mac"), BEPDevice(id: phone, name: "Phone")])]))
            try await server.send(index: BEPIndex(folder: "vault", files: [], isUpdate: false))
        }
        defer { startup.cancel(); phoneStream.close(); macStream.close() }
        let script = "touch /vault/incorrect-local-run.txt"
        let id = try await client.create(script: script, arguments: [], names: [], paths: [], outputs: [])
        try await client.follow(id, waitForCompletion: true, collect: true)
        let result = try await client.result(id, timedOut: false, problem: nil)
        XCTAssertEqual(result.snapshot.state, .succeeded)
        let receivedScript = await peer.script
        XCTAssertEqual(receivedScript, script)

        let automatic = try await client.create(script: "echo hello", arguments: ["world"], names: [],
                                                paths: [], outputs: [], preferMacCommand: true)
        do {
            try await client.follow(automatic, waitForCompletion: true, collect: true)
            XCTFail("An older Mac must not receive a Bash reservation for an automatic job.")
        } catch let error as VaultMacCommand.Failure {
            XCTAssertEqual(error.message, "Update Luna Mac to use Run Command.")
        }
        await peer.enableAutomaticCommands()
        let resumed = try VaultMacCommandClient(runtime: runtime, shell: VaultShellBridge.shell, historyDirectory: directory)
        try await resumed.follow(automatic, waitForCompletion: true, collect: true)
        let manifest = await peer.automatic
        XCTAssertEqual(manifest, .init(script: "echo hello", arguments: ["world"], inputs: [], outputs: []))

        let connection = try await client.connection()
        let terminal = UUID()
        let input = Data("pwd\r".utf8).base64EncodedString()
        _ = try await client.control(.terminalStart(id: terminal, cols: 80, rows: 24), on: connection)
        _ = try await client.control(.terminalWrite(id: terminal, controller: UUID(), encoded: input), on: connection)
        let receivedInput = await peer.input
        XCTAssertEqual(receivedInput, input)
        XCTAssertFalse(FileManager.default.fileExists(atPath:
            runtime.localFiles.root.appendingPathComponent("incorrect-local-run.txt").path))
        try await startup.value
        await runtime.stop()
    }

    func testSavedPairingNeverFallsBackToLocalExecution() async throws {
        let peer = try VaultDemoMac(temporaryDirectory: directory)
        let store = try VaultFolderStore(rootURL: peer.phoneRoot)
        let runtime = try VaultConnectedRuntime(store: store, dialer: peer, lookup: nil, localID: peer.phoneID)
        let client = try VaultMacCommandClient(runtime: runtime, shell: VaultShellBridge.shell, historyDirectory: directory)
        let script = "touch /vault/incorrect-local-run.txt"
        let localJob = try await client.create(script: script, arguments: [], names: [], paths: [], outputs: [])
        try store.savePeer(VaultPeerRecord(deviceID: peer.macID, name: VaultDemoMac.name,
            manualAddresses: [VaultDemoMac.address], folderID: VaultDemoMac.folderID, lastConnectedAt: Date()))
        let pairedJob = try await client.create(script: script, arguments: [], names: [], paths: [], outputs: [])
        for id in [localJob, pairedJob] {
            do {
                try await client.follow(id, waitForCompletion: true, collect: true)
                XCTFail("The fixture peer does not offer a command service.")
            } catch { }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath:
            runtime.localFiles.root.appendingPathComponent("incorrect-local-run.txt").path))
        await runtime.stop()
    }

    func testFolderPromptHasBoundedErrorAndRecoversAfterPermissionIsGranted() async throws {
        let release = DispatchSemaphore(value: 0)
        let entered = expectation(description: "Read started")
        let access = CompanionFileAccess(timeout: 0.05, readDirectory: { _ in
            entered.fulfill(); release.wait(); return []
        })
        defer { release.signal() }
        do { try await access.checkDirectory(directory); XCTFail("A blocked read must not leave an infinite spinner") }
        catch { XCTAssertTrue(error.localizedDescription.contains("macOS permission prompt")) }
        await fulfillment(of: [entered], timeout: 1)
        XCTAssertTrue(access.statusMessage?.contains(directory.path) == true)
        // A retry reuses the blocked probe instead of starting another TCC call.
        do { try await access.checkDirectory(directory); XCTFail("Still waiting for permission") }
        catch { XCTAssertTrue(error.localizedDescription.contains("macOS permission prompt")) }
        release.signal()
        for _ in 0..<100 where access.statusMessage != nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNil(access.statusMessage)
    }
    func testRecursiveAccessChecksProtectedDescendantsAndSkipsLinks() async throws {
        let protected = directory.appendingPathComponent("Documents")
        try FileManager.default.createDirectory(at: protected, withIntermediateDirectories: true)
        let alias = directory.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: protected)
        let access = CompanionFileAccess(readDirectory: { url in
            if url.lastPathComponent == "Documents" { throw NSError(domain: NSPOSIXErrorDomain, code: 13) }
            if url.lastPathComponent == "alias" { throw CodeFailureForTest() }
            return try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
        })
        do { try await access.checkTree(directory); XCTFail("Expected protected descendant error") }
        catch { XCTAssertTrue(error.localizedDescription.contains("macOS denied Luna Mac access")) }
        XCTAssertTrue(access.statusMessage?.contains(protected.path) == true)
    }
    private struct CodeFailureForTest: Error {}

    func testDeniedFolderAccessHasPrivacySettingsRecovery() async throws {
        let access = CompanionFileAccess(readDirectory: { _ in throw NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError) })
        do { try await access.checkDirectory(directory); XCTFail("Expected denied access") }
        catch {
            XCTAssertTrue(error.localizedDescription.contains("macOS denied Luna Mac"))
            XCTAssertTrue(error.localizedDescription.contains("Privacy & Security"))
        }
        XCTAssertTrue(access.statusMessage?.contains("Privacy & Security") == true)
        let readable = CompanionFileAccess(timeout: 0.05)
        try await readable.checkDirectory(directory)
        XCTAssertNil(readable.statusMessage)
        // Old timeout callbacks cannot fail a subsequent fast check.
        try await Task.sleep(for: .milliseconds(60))
        try await readable.checkDirectory(directory)
        XCTAssertNil(readable.statusMessage)
    }

    func testMacBrowserDownloadsOutsideVaultWithoutIndexingOrMutating() async throws {
        let folder = directory.appendingPathComponent("Vault")
        let outside = directory.appendingPathComponent("Documents")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let expected = Data(repeating: 83, count: VaultMacBrowseProtocol.chunkSize * 2 + 37)
        let source = outside.appendingPathComponent("Résumé 🌓.bin")
        try expected.write(to: source)
        let server = try await LocalMacPeer(root: directory.appendingPathComponent("Mac"), folder: folder)
        defer { server.close() }
        let store = try VaultFolderStore(rootURL: directory.appendingPathComponent("Phone"))
        let transport = LunaVaultGoTransport(configuration: .init(stateDirectory: store.identityDirectory))
        let runtime = try VaultConnectedRuntime(store: store, dialer: transport, lookup: nil, localID: transport.identity())
        try await runtime.pair(code: server.code.text)
        let page = try await runtime.macDirectory(path: outside.path, offset: 0, showHidden: false)
        XCTAssertEqual(page.entries.map(\.name), [source.lastPathComponent])
        let url = try await runtime.macFileURL(path: source.path)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        XCTAssertEqual(try Data(contentsOf: url), expected)
        XCTAssertEqual(try Data(contentsOf: source), expected)
        XCTAssertTrue(try store.liveFiles().isEmpty)
        XCTAssertTrue(try store.pendingLocalChanges().isEmpty)
        let search = try await runtime.search("Résumé", limit: 100)
        XCTAssertTrue(search.isEmpty)
        let downloads = try await runtime.downloadedFiles()
        XCTAssertTrue(downloads.isEmpty, "External previews must not enter Vault's cache/index")
        for invalid in [source.path, "../Documents/" + source.lastPathComponent] {
            do { try await runtime.deleteItem(named: invalid); XCTFail("Accepted deletion outside Vault") } catch { }
            do { try await runtime.importFile(at: source, named: invalid); XCTFail("Accepted upload outside Vault") } catch { }
        }
        XCTAssertEqual(try Data(contentsOf: source), expected)
        await runtime.stop()
    }

    func test388MBMacTransferReportsWrittenBytesAndMatchesSource() async throws {
        let folder = directory.appendingPathComponent("Shared")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = directory.appendingPathComponent("Large archive.bin")
        FileManager.default.createFile(atPath: source.path, contents: nil)
        let writer = try FileHandle(forWritingTo: source)
        let total: Int64 = 388_000_000
        var remaining = total
        var index = 0
        while remaining > 0 {
            let count = Int(min(remaining, 1_048_576))
            try writer.write(contentsOf: Data(repeating: UInt8(index % 251), count: count))
            remaining -= Int64(count); index += 1
        }
        try writer.close()
        let server = try await LocalMacPeer(root: directory.appendingPathComponent("Mac"), folder: folder)
        defer { server.close() }
        let store = try VaultFolderStore(rootURL: directory.appendingPathComponent("Phone"))
        let transport = LunaVaultGoTransport(configuration: .init(stateDirectory: store.identityDirectory))
        let runtime = try VaultConnectedRuntime(store: store, dialer: transport, lookup: nil, localID: transport.identity())
        try await runtime.pair(code: server.code.text)
        let progress = TransferProgressRecorder()
        let start = Date()
        let url = try await runtime.macFileURL(path: source.path) { await progress.record($0) }
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        print("388 MB encrypted Mac transfer: \(Date().timeIntervalSince(start))s")
        XCTAssertEqual(try SHA256Digest.hash(fileAt: url), try SHA256Digest.hash(fileAt: source))
        let values = await progress.values
        XCTAssertEqual(values.first, VaultTransferProgress(completedBytes: 0, totalBytes: total))
        XCTAssertEqual(values.last, VaultTransferProgress(completedBytes: total, totalBytes: total))
        XCTAssertGreaterThan(values.count, 300)
        XCTAssertTrue(zip(values, values.dropFirst()).allSatisfy { $0.completedBytes < $1.completedBytes })
        XCTAssertTrue(values.allSatisfy { $0.totalBytes == total })
        await runtime.stop()
    }

    func testMacRangeTransferRefillsWindowAndReportsOutOfOrderWrites() async throws {
        let probe = MacRangeProbe()
        let progress = TransferProgressRecorder()
        let url = try await VaultMacFileTransfer.receive(path: "/test.bin", progress: { await progress.record($0) }) {
            try await probe.request($0)
        }
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        for index in 0..<12 {
            let bytes = try file.read(upToCount: VaultMacBrowseProtocol.chunkSize)
            XCTAssertEqual(bytes, Data(repeating: UInt8(index), count: VaultMacBrowseProtocol.chunkSize))
        }
        let peak = await probe.peak
        let refilled = await probe.refilledBeforeFirst
        XCTAssertEqual(peak, VaultMacFileTransfer.maximumOutstandingRequests)
        XCTAssertTrue(refilled)
        let values = await progress.values
        XCTAssertEqual(values.last?.completedBytes, Int64(12 * VaultMacBrowseProtocol.chunkSize))
    }

    func testMacRangeTransferRejectsChangedFileAndCancelsPendingReads() async throws {
        let changed = MacRangeProbe(changeVersion: true)
        do {
            _ = try await VaultMacFileTransfer.receive(path: "/test.bin") { try await changed.request($0) }
            XCTFail("Accepted a file changed during transfer")
        } catch { XCTAssertTrue(error.localizedDescription.contains("changed during transfer")) }
        let probe = MacRangeProbe()
        let task = Task { try await VaultMacFileTransfer.receive(path: "/test.bin") { try await probe.request($0) } }
        while await probe.peak == 0 { try await Task.sleep(for: .milliseconds(1)) }
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled transfer succeeded") }
        catch { XCTAssertTrue(error is CancellationError) }
        let active = await probe.active
        XCTAssertEqual(active, 0)
    }

    func testMacBrowserPaginationHiddenFilesSymlinksAndChangedFile() throws {
        let browser = CompanionMacBrowser(homeURL: directory)
        for index in 0..<260 { try Data([1, 2, 3]).write(to: directory.appendingPathComponent(String(format: "%03d.txt", index))) }
        try Data([4]).write(to: directory.appendingPathComponent(".hidden"))
        let first = try browser.perform(.init(.list, path: directory.path))
        XCTAssertEqual(first.entries.count, 256)
        let second = try browser.perform(.init(.list, path: directory.path, offset: XCTUnwrap(first.nextOffset)))
        XCTAssertEqual(second.entries.count, 4)
        XCTAssertNil(second.nextOffset)
        XCTAssertEqual(Set((first.entries + second.entries).map(\.name)).count, 260)
        let hidden = try browser.perform(.init(.list, path: directory.path, showHidden: true))
        XCTAssertTrue(hidden.entries.contains { $0.name == ".hidden" })
        let alias = directory.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: directory)
        let links = try browser.perform(.init(.list, path: directory.path, offset: 256))
        XCTAssertTrue(links.entries.contains { $0.name == "alias" && $0.isDirectory })
        let source = directory.appendingPathComponent("000.txt")
        let metadata = try XCTUnwrap(browser.perform(.init(.stat, path: source.path)).entries.first)
        let read = try browser.perform(.init(.read, path: source.path, length: 3, version: metadata.version))
        XCTAssertEqual(read.data, Data([1, 2, 3]))
        XCTAssertThrowsError(try browser.perform(.init(.read, path: source.path, offset: -1, length: 1, version: metadata.version)))
        XCTAssertThrowsError(try browser.perform(.init(.read, path: source.path, length: VaultMacBrowseProtocol.chunkSize + 1, version: metadata.version)))
        try Data([9, 8, 7]).write(to: source, options: .atomic)
        XCTAssertThrowsError(try browser.perform(.init(.read, path: source.path, length: 3, version: metadata.version)))
        XCTAssertThrowsError(try browser.perform(.init(.stat, path: "/dev/null")))
        XCTAssertThrowsError(try browser.perform(.init(.list, path: "relative")))
        XCTAssertThrowsError(try browser.perform(.init(.list, path: directory.appendingPathComponent("missing").path)))
    }

    func testMacBrowserRequiresApprovedPeerAndIgnoresBrowserIndexes() async throws {
        let mac = try DeviceID(bytes: Data(repeating: 2, count: 32))
        let phone = try DeviceID(bytes: Data(repeating: 1, count: 32))
        let index = try CompanionIndex(databaseURL: directory.appendingPathComponent("index.sqlite"))
        let delegate = CompanionBEPDelegate(rootURL: directory, index: index, localDevice: mac, folderID: "vault")
        let streams = PipeByteStream.pair()
        let connection = BEPConnection(stream: streams.0, peerDevice: phone,
            localHello: BEPHello(deviceName: "Mac", clientName: "Test", clientVersion: "1"), delegate: delegate)
        let request = BEPRequest(id: 1, folder: VaultMacBrowseProtocol.folder,
            name: try VaultMacBrowseRequest(.list, path: directory.path).encodedName(), offset: 0, size: 0, hash: Data())
        let denied = await delegate.connection(connection, serve: request)
        if case .success = denied { XCTFail("Read before pairing approval") }
        delegate.startServing(connection)
        let allowed = await delegate.connection(connection, serve: request)
        if case .failure = allowed { XCTFail("Approved peer could not browse") }
        await delegate.connection(connection, didReceive: BEPIndex(folder: VaultMacBrowseProtocol.folder,
            files: [BEPFileInfo(name: "must-not-create", type: .directory)], isUpdate: true))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("must-not-create").path))
        XCTAssertTrue(try index.all().isEmpty)
        await delegate.connection(connection, didCloseWith: nil)
        let closed = await delegate.connection(connection, serve: request)
        if case .success = closed { XCTFail("Read after disconnect") }
        streams.0.close(); streams.1.close()
    }

    func testRetiredCodeServiceIsRejectedEvenForApprovedPeers() async throws {
        let mac = try DeviceID(bytes: Data(repeating: 2, count: 32))
        let phone = try DeviceID(bytes: Data(repeating: 1, count: 32))
        let index = try CompanionIndex(databaseURL: directory.appendingPathComponent("index.sqlite"))
        let delegate = CompanionBEPDelegate(rootURL: directory, index: index, localDevice: mac, folderID: "vault")
        let streams = PipeByteStream.pair()
        defer { streams.0.close(); streams.1.close() }
        let connection = BEPConnection(stream: streams.0, peerDevice: phone,
            localHello: BEPHello(deviceName: "Mac", clientName: "Test", clientVersion: "1"), delegate: delegate)
        let request = BEPRequest(id: 1, folder: "luna-code-v1", name: Data().base64EncodedString(), offset: 0, size: 0, hash: Data())
        if case .success = await delegate.connection(connection, serve: request) { XCTFail("Code request before approval") }
        delegate.startServing(connection)
        if case .success = await delegate.connection(connection, serve: request) { XCTFail("Retired Code service accepted request") }
    }

    func testInvalidBlockLayoutsFailBeforeRequestOrWrite() async throws {
        let hash = SHA256Digest.hash(Data([1]))
        let invalid: [[BlockInfo]] = [
            [],
            [.init(offset: -1, size: 1, hash: hash)],
            [.init(offset: 0, size: -1, hash: hash)],
            [.init(offset: 0, size: Int32(BlockLayout.maximumBlockSize + 1), hash: hash)],
            [.init(offset: 0, size: 1, hash: Data())],
            [.init(offset: 0, size: 0, hash: hash)],
            [.init(offset: 0, size: 1, hash: hash), .init(offset: 0, size: 1, hash: hash)],
            [.init(offset: 0, size: 1, hash: hash), .init(offset: 2, size: 1, hash: hash)]
        ]
        for blocks in invalid {
            do {
                try await BEPBlockTransfer.receive(blocks: blocks, request: { _, _ in
                    XCTFail("Invalid metadata must never reach the network")
                    return Data()
                }, write: { _, _, _ in XCTFail("Invalid metadata must never reach disk") })
                XCTFail("Accepted malformed blocks")
            } catch is BEPProtocolError { }
        }
        let empty = BlockLayout.blocks(for: Data()).blocks
        XCTAssertEqual(try BlockLayout.validate(empty, fileSize: 0), 0)
        XCTAssertThrowsError(try BlockLayout.validate(empty, fileSize: 1))
        for start in [-1, 2] {
            do {
                try await BEPBlockTransfer.receive(blocks: empty, startingAt: start,
                    request: { _, _ in XCTFail("Invalid resume position"); return Data() },
                    write: { _, _, _ in XCTFail("Invalid resume position") })
                XCTFail("Accepted invalid resume position")
            } catch is BEPProtocolError { }
        }
    }

    func testInvalidIndexRollsBackWithoutReplacingLibrary() throws {
        let store = try VaultFolderStore(rootURL: directory.appendingPathComponent("Phone"))
        try store.savePeer(VaultPeerRecord(deviceID: DeviceID(bytes: Data(repeating: 4, count: 32)), name: "Mac", folderID: "vault"))
        let blocks = BlockLayout.blocks(for: Data([1])).blocks
        let valid = BEPFileInfo(name: "keep.txt", size: 1, blocks: blocks)
        _ = try store.applyIndex(BEPIndex(folder: "vault", files: [valid], isUpdate: false), ourShortID: 1)
        var invalid = valid
        invalid.name = "bad.txt"
        invalid.size = 100
        XCTAssertThrowsError(try store.applyIndex(BEPIndex(folder: "vault", files: [invalid], isUpdate: false), ourShortID: 1))
        XCTAssertNotNil(try store.file(named: "keep.txt"))
        XCTAssertNil(try store.file(named: "bad.txt"))
    }

    func testDownloadsAndRecentLimitsUseCurrentLocalCopies() async throws {
        let store = try VaultFolderStore(rootURL: directory.appendingPathComponent("Phone"))
        let local = try DeviceID(bytes: Data(repeating: 3, count: 32))
        try store.savePeer(VaultPeerRecord(deviceID: DeviceID(bytes: Data(repeating: 4, count: 32)),
            name: "Mac", folderID: "vault", lastConnectedAt: Date()))
        let runtime = try VaultConnectedRuntime(store: store, dialer: RejectingDialer(), lookup: nil, localID: local)
        let source = directory.appendingPathComponent("note.txt")
        try Data("offline copy".utf8).write(to: source)
        try await runtime.importFile(at: source)
        let downloads = try await runtime.downloadedFiles()
        XCTAssertEqual(downloads.map(\.name), ["note.txt"])
        XCTAssertTrue(downloads[0].isDownloaded)
        let zero = try await runtime.recentFiles(limit: 0)
        let negative = try await runtime.recentFiles(limit: -1)
        XCTAssertTrue(zero.isEmpty)
        XCTAssertTrue(negative.isEmpty)
        try FileManager.default.removeItem(at: store.cacheFileURL(for: "note.txt"))
        let missing = try await runtime.downloadedFiles()
        XCTAssertTrue(missing.isEmpty)
    }

    func testPhotoAlbumPathsStageFoldersAndFileForMac() async throws {
        let store = try VaultFolderStore(rootURL: directory.appendingPathComponent("Phone"))
        let local = try DeviceID(bytes: Data(repeating: 3, count: 32))
        let peer = VaultPeerRecord(deviceID: try DeviceID(bytes: Data(repeating: 4, count: 32)),
            name: "My Mac", folderID: "vault", lastConnectedAt: Date())
        try store.savePeer(peer)
        let runtime = try VaultConnectedRuntime(store: store, dialer: RejectingDialer(), lookup: nil, localID: local)
        let source = directory.appendingPathComponent("sunrise.jpg")
        try Data("photo bytes".utf8).write(to: source)

        try await runtime.importFile(at: source, named: "Photos/Trips/sunrise.jpg")
        try await runtime.importDirectory(named: "Photos/Empty Album")

        XCTAssertEqual(try store.file(named: "Photos")?.type, .directory)
        XCTAssertEqual(try store.file(named: "Photos/Trips")?.type, .directory)
        XCTAssertEqual(try store.file(named: "Photos/Empty Album")?.type, .directory)
        XCTAssertEqual(try store.file(named: "Photos/Trips/sunrise.jpg")?.type, .file)
        XCTAssertEqual(Set(try store.pendingLocalChanges().map(\.name)),
            Set(["Photos", "Photos/Trips", "Photos/Trips/sunrise.jpg", "Photos/Empty Album"]))
    }

    func testDisconnectCannotForgetFilesWaitingToUpload() async throws {
        let store = try VaultFolderStore(rootURL: directory.appendingPathComponent("Phone"))
        let local = try DeviceID(bytes: Data(repeating: 1, count: 32))
        let peer = VaultPeerRecord(deviceID: try DeviceID(bytes: Data(repeating: 2, count: 32)),
            name: "My Mac", folderID: "vault", lastConnectedAt: Date())
        try store.savePeer(peer)
        let runtime = try VaultConnectedRuntime(store: store, dialer: RejectingDialer(), lookup: nil, localID: local)
        let source = directory.appendingPathComponent("Unsynced.txt")
        try Data("Must survive disconnect".utf8).write(to: source)
        try await runtime.importFile(at: source)
        do { try await runtime.removePairing(); XCTFail("Pending uploads must prevent disconnect") } catch { }
        XCTAssertEqual(try store.peer()?.deviceID, peer.deviceID)
        XCTAssertEqual(try store.pendingLocalChanges().count, 1)
        do {
            try await runtime.waitForUpload(names: [source.lastPathComponent])
            XCTFail("A local import must not be reported as saved on the Mac")
        } catch let error as VaultSyncSessionError {
            XCTAssertEqual(error, .uploadPending)
        }
        let progress = try await runtime.pendingUploads()
        XCTAssertEqual(progress.first?.totalBytes, Int64(try Data(contentsOf: source).count))
        XCTAssertEqual(progress.first?.sentBytes, 0)
        try await runtime.cancelPendingUpload(named: source.lastPathComponent)
        XCTAssertEqual(try store.pendingLocalChanges().first?.kind, .delete)
        XCTAssertTrue(try XCTUnwrap(store.file(named: source.lastPathComponent)).deleted)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.cacheFileURL(for: source.lastPathComponent).path))
        do {
            try await runtime.importFile(at: source)
            XCTFail("Retry must wait for the Mac's delete confirmation")
        } catch let error as VaultLocalWriteError {
            XCTAssertEqual(error, .deletionPending(source.lastPathComponent))
        }
    }

    func testFolderImportPreservesNestedFilesAndEmptyDirectories() async throws {
        let folder = directory.appendingPathComponent("Shared")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let server = try await LocalMacPeer(root: directory.appendingPathComponent("Mac"), folder: folder)
        defer { server.close() }
        let store = try VaultFolderStore(rootURL: directory.appendingPathComponent("Phone"))
        let transport = LunaVaultGoTransport(configuration: .init(stateDirectory: store.identityDirectory, requestLocalNetworkAccess: true))
        let runtime = try VaultConnectedRuntime(store: store, dialer: transport, lookup: nil,
            localID: transport.identity())
        try await runtime.pair(code: server.code.text)
        let selected = directory.appendingPathComponent("Project")
        let nested = selected.appendingPathComponent("Notes")
        let empty = selected.appendingPathComponent("Empty")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        let content = Data("Nested upload".utf8)
        try content.write(to: nested.appendingPathComponent("readme.txt"))
        let names = try await runtime.importFolder(at: selected)
        XCTAssertEqual(Set(names), Set(["Project", "Project/Notes", "Project/Notes/readme.txt", "Project/Empty"]))
        try await runtime.waitForUpload(names: names, timeout: 15)
        XCTAssertTrue(try store.pendingLocalChanges().isEmpty)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("Project/Notes/readme.txt")), content)
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Project/Empty").path,
                                                       isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
        let second = directory.appendingPathComponent("Second/Project/Notes")
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        try Data("Added later".utf8).write(to: second.appendingPathComponent("extra.txt"))
        let additional = try await runtime.importFolder(at: second.deletingLastPathComponent())
        XCTAssertEqual(additional, ["Project/Notes/extra.txt"])
        try await runtime.waitForUpload(names: additional, timeout: 15)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("Project/Notes/extra.txt")),
                       Data("Added later".utf8))
        try await runtime.deleteItem(named: "Project")
        for _ in 0..<100 {
            if try store.pendingLocalChanges().isEmpty { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(try store.pendingLocalChanges().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Project").path))
        await runtime.stop()
    }

    func testFourGiBFileMetadataKeeps64BitSizeAndOffsets() throws {
        let size: Int64 = 4 * 1_024 * 1_024 * 1_024 + 123
        let blockSize = BlockLayout.blockSize(forFileSize: size)
        XCTAssertEqual(blockSize, 4 * 1_024 * 1_024)
        let hashes = Data(repeating: 7, count: Int((size + Int64(blockSize) - 1) / Int64(blockSize)) * 32)
        let blocks = BlockLayout.blocks(fromConcatenatedHashes: hashes, fileSize: size, blockSize: blockSize)
        XCTAssertEqual(blocks.last.map { $0.offset + Int64($0.size) }, size)
        let file = BEPFileInfo(name: "archive.zip", size: size, blockSize: Int32(blockSize), blocks: blocks,
                               blocksHash: BlockLayout.blocksHash(blocks))
        let decoded = try BEPFileInfo(protobuf: file.encoded())
        XCTAssertEqual(decoded.size, size)
        XCTAssertEqual(decoded.blocks.last?.offset, blocks.last?.offset)
    }

    func testChangingMacCannotForgetFilesWaitingToUpload() async throws {
        let store = try VaultFolderStore(rootURL: directory.appendingPathComponent("Phone"))
        let peer = VaultPeerRecord(deviceID: try DeviceID(bytes: Data(repeating: 2, count: 32)),
            name: "My Mac", folderID: "vault", lastConnectedAt: Date())
        try store.savePeer(peer)
        let runtime = try VaultConnectedRuntime(store: store, dialer: RejectingDialer(), lookup: nil,
            localID: DeviceID(bytes: Data(repeating: 1, count: 32)))
        let source = directory.appendingPathComponent("Unsynced.txt")
        try Data("Must survive changing Mac".utf8).write(to: source)
        try await runtime.importFile(at: source)
        let replacement = try DeviceID(bytes: Data(repeating: 3, count: 32))
        do {
            try await runtime.pair(code: VaultPairingCode(deviceID: replacement, addresses: []).text)
            XCTFail("Pending uploads must prevent changing Mac")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("transfers finish"))
        }
        XCTAssertEqual(try store.peer()?.deviceID, peer.deviceID)
        XCTAssertEqual(try store.pendingLocalChanges().count, 1)
    }

    func testInvalidPairingCodeExplainsHowToRecover() async throws {
        let store = try VaultFolderStore(rootURL: directory.appendingPathComponent("Phone"))
        let runtime = try VaultConnectedRuntime(store: store, dialer: RejectingDialer(), lookup: nil,
            localID: DeviceID(bytes: Data(repeating: 1, count: 32)))
        do { try await runtime.pair(code: "invalid-code"); XCTFail("Invalid code must fail") }
        catch { XCTAssertTrue(error.localizedDescription.contains("Copy a new pairing code")) }
        XCTAssertNil(try store.peer())
    }

    func testTailnetHostnameAndLegacyNumericRoutesSurviveSharedCredentials() async throws {
        let mac = try DeviceID(bytes: Data(repeating: 8, count: 32))
        let host = VaultPeerAddress.tailscale(host: "mac.example.ts.net", port: 49200)
        let ip = VaultPeerAddress.tailscale(host: "100.64.1.2", port: 49200)
        let lan = VaultPeerAddress.tcp(host: "mac.local", port: 49200)
        let resolver = VaultAddressResolver(lookup: nil, isOnCellular: { false })
        for addresses in [[host], [host, ip, lan]] {
            let peer = VaultPeerRecord(deviceID: mac, name: "Mac", networkMode: .tailscaleOnly,
                                       manualAddresses: addresses, lastConnectedAt: Date())
            let data = try JSONEncoder().encode(LunaMacCredentials.Pairing(peer: peer))
            var pairing = try JSONDecoder().decode(LunaMacCredentials.Pairing.self, from: data)
            let routes = try await resolver.addresses(for: pairing.peer())
            XCTAssertEqual(routes, addresses.filter { $0 != lan })
            if addresses.contains(ip) {
                pairing.tailscaleAddresses = nil
                let legacy = try await resolver.addresses(for: pairing.peer())
                XCTAssertEqual(legacy, [ip])
            }
        }
    }

    func testSharedRestrictionRetiresAnExistingLANConnection() async throws {
        let mac = try VaultDemoMac(temporaryDirectory: directory)
        let store = try VaultFolderStore(rootURL: mac.phoneRoot)
        var peer = VaultPeerRecord(deviceID: mac.macID, name: "Mac", manualAddresses: [VaultDemoMac.address],
                                   folderID: VaultDemoMac.folderID, lastConnectedAt: Date())
        try store.savePeer(peer)
        peer.networkMode = .irohOnly
        let change = VaultSharedConnection(revision: "new", localID: mac.phoneID, dialer: mac, lookup: nil, peer: peer)
        let enabled = OSAllocatedUnfairLock(initialState: false)
        let runtime = try VaultConnectedRuntime(store: store, dialer: mac, lookup: nil, localID: mac.phoneID,
            restoreShared: { enabled.withLock { $0 } ? change : nil })
        await runtime.reconnect()
        let before = await runtime.connectionStatus()
        XCTAssertEqual(before, .connected)
        enabled.withLock { $0 = true }
        try await runtime.prepareConnection()
        let after = await runtime.connectionStatus()
        XCTAssertEqual(after, .offline)
        XCTAssertEqual(try store.peer()?.networkMode, .irohOnly)
    }

    func testRemoteWiFiDefersExtraLANProbesWithoutDroppingRoutes() async throws {
        let lan = (1...24).map { VaultPeerAddress.tcp(host: "192.168.1." + String($0), port: 49200) }
        let direct = VaultPeerAddress.iroh(endpoint: String(repeating: "a", count: 64))
        let tail = VaultPeerAddress.tailscale(host: "mac.example.ts.net", port: 49200)
        let peer = VaultPeerRecord(deviceID: try DeviceID(bytes: Data(repeating: 2, count: 32)),
            name: "Mac", manualAddresses: lan + [direct, tail])
        let resolver = VaultAddressResolver(lookup: nil, isOnCellular: { false })
        let routes = try await resolver.addresses(for: peer)
        XCTAssertEqual(Array(routes.prefix(3)), [lan[0], direct, tail])
        XCTAssertEqual(Array(routes.dropFirst(3)), Array(lan.dropFirst()))
    }

    func testExplicitRoutesSurviveCredentialRestoreAndExcludeOtherAdvertisedRoutes() async throws {
        let mac = try DeviceID(bytes: Data(repeating: 8, count: 32))
        let lan = VaultPeerAddress.tcp(host: "192.168.1.5", port: 49200)
        let tail = VaultPeerAddress.tailscale(host: "100.90.20.1", port: 49200)
        let iroh = VaultPeerAddress.iroh(endpoint: String(repeating: "a", count: 64))
        let resolver = VaultAddressResolver(lookup: nil, isOnCellular: { false })
        for (mode, route) in [(VaultNetworkMode.irohOnly, iroh), (.tailscaleOnly, tail)] {
            let peer = VaultPeerRecord(deviceID: mac, name: "Mac", networkMode: mode,
                manualAddresses: [lan, tail, iroh], lastConnectedAt: Date())
            let stored = try JSONEncoder().encode(LunaMacCredentials.Pairing(peer: peer))
            let restored = try JSONDecoder().decode(LunaMacCredentials.Pairing.self, from: stored).peer()
            XCTAssertEqual(restored.networkMode, mode)
            let routes = try await resolver.addresses(for: restored)
            XCTAssertEqual(routes, [route])

            let runtime = try VaultConnectedRuntime(store: VaultFolderStore(rootURL: directory),
                dialer: RejectingDialer(), lookup: nil, localID: DeviceID(bytes: Data(repeating: 1, count: 32)))
            do {
                try await runtime.pair(code: VaultPairingCode(deviceID: mac, addresses: [lan]).text, network: mode)
                XCTFail("The code is missing the selected route")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains(mode.title))
            }
            XCTAssertNil(try runtime.store.peer())
        }
    }

    func testCodeRoundTripCarriesDirectRouteAndRejectsBadPorts() throws {
        let id = try DeviceID(bytes: Data(repeating: 7, count: 32))
        let code = VaultPairingCode(deviceID: id, addresses: [.tcp(host: "192.168.1.8", port: 22000)])
        XCTAssertEqual(try VaultPairingCode(string: code.text), code)
        XCTAssertEqual(try VaultPairingCode(string: id.description).deviceID, id)
        XCTAssertNil(VaultPeerAddress(syncthingURL: "tcp://localhost:99999"))
        XCTAssertNil(VaultPeerAddress(syncthingURL: "tcp://localhost:0"))
    }

    func testOfflineMacCannotBecomePairedOrErasePreviousPairing() async throws {
        let store = try VaultFolderStore(rootURL: directory.appendingPathComponent("Phone"))
        let local = try DeviceID(bytes: Data(repeating: 1, count: 32))
        let previous = VaultPeerRecord(deviceID: try DeviceID(bytes: Data(repeating: 2, count: 32)),
            name: "Working Mac", folderID: "vault", lastConnectedAt: Date())
        try store.savePeer(previous)
        let runtime = try VaultConnectedRuntime(store: store, dialer: RejectingDialer(), lookup: nil, localID: local)
        let next = try DeviceID(bytes: Data(repeating: 3, count: 32))
        do {
            try await runtime.pair(code: VaultPairingCode(deviceID: next, addresses: [.tcp(host: "127.0.0.1", port: 1)]).text)
            XCTFail("An unreachable Mac must not pair")
        } catch { }
        XCTAssertEqual(try store.peer()?.deviceID, previous.deviceID)
        let snapshot = try await runtime.pairingSnapshot()
        XCTAssertEqual(snapshot.remoteName, "Working Mac")
    }

    func testOldLocallySavedCodeIsNotReportedAsVerifiedPairing() async throws {
        let store = try VaultFolderStore(rootURL: directory.appendingPathComponent("Phone"))
        try store.savePeer(VaultPeerRecord(deviceID: DeviceID(bytes: Data(repeating: 2, count: 32)), name: "Fake success", folderID: "vault"))
        let runtime = try VaultConnectedRuntime(store: store, dialer: RejectingDialer(), lookup: nil,
            localID: DeviceID(bytes: Data(repeating: 1, count: 32)))
        let snapshot = try await runtime.pairingSnapshot()
        let status = await runtime.connectionStatus()
        XCTAssertFalse(snapshot.isPaired)
        XCTAssertEqual(status, .notPaired)
    }

    func testRealTLSRoundTripPairDownloadUploadAndReopen() async throws {
        let folder = directory.appendingPathComponent("Shared")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let expected = Data("A real file served by the Mac protocol.\n".utf8)
        try expected.write(to: folder.appendingPathComponent("Read me.txt"))
        let server = try await LocalMacPeer(root: directory.appendingPathComponent("Mac"), folder: folder)
        defer { server.close() }
        let store = try VaultFolderStore(rootURL: directory.appendingPathComponent("Phone"))
        let transport = LunaVaultGoTransport(configuration: .init(stateDirectory: store.identityDirectory, requestLocalNetworkAccess: true))
        let local = try transport.identity()
        let runtime = try VaultConnectedRuntime(store: store, dialer: transport, lookup: nil, localID: local)
        try await runtime.pair(code: server.code.text)
        let status = await runtime.connectionStatus()
        XCTAssertEqual(status, .connected)
        XCTAssertNotNil(try store.peer()?.lastConnectedAt)
        let url = try await runtime.fileURL(named: "Read me.txt")
        XCTAssertEqual(try Data(contentsOf: url), expected)
        let upload = directory.appendingPathComponent("From iPhone.txt")
        let uploaded = Data("Uploaded and acknowledged, not merely indexed.\n".utf8)
        try uploaded.write(to: upload)
        try await runtime.importFile(at: upload)
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline, !(try store.pendingLocalChanges()).isEmpty {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(upload.lastPathComponent)), uploaded)
        XCTAssertTrue(try store.pendingLocalChanges().isEmpty)
        try await runtime.deleteItem(named: upload.lastPathComponent)
        let deletionDeadline = Date().addingTimeInterval(8)
        while Date() < deletionDeadline, !(try store.pendingLocalChanges()).isEmpty {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(upload.lastPathComponent).path))
        XCTAssertTrue(try store.pendingLocalChanges().isEmpty)
        try await runtime.importFile(at: upload)
        try await runtime.waitForUpload(names: [upload.lastPathComponent], timeout: 8)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(upload.lastPathComponent)), uploaded)
        await runtime.stop()
        let reopened = try VaultFolderStore(rootURL: store.rootURL)
        let next = try VaultConnectedRuntime(store: reopened, dialer: transport, lookup: nil, localID: local)
        let snapshot = try await next.pairingSnapshot()
        XCTAssertTrue(snapshot.isPaired)
        let offline = await next.connectionStatus()
        XCTAssertEqual(offline, .offline)
        await next.reconnect()
        let reconnected = await next.connectionStatus()
        XCTAssertEqual(reconnected, .connected)
        let files = try await next.recentFiles(limit: 10)
        XCTAssertTrue(files.contains { $0.name == "Read me.txt" })
        await next.stop()
    }

    func testMacPullOfMultiBlockFile() async throws {
        let folder = directory.appendingPathComponent("LargeShared")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let expected = Data((0..<(BlockLayout.minimumBlockSize * 10)).map { UInt8($0 % 251) })
        try expected.write(to: folder.appendingPathComponent("From Mac.bin"))
        let server = try await LocalMacPeer(root: directory.appendingPathComponent("LargeMac"), folder: folder)
        defer { server.close() }
        let store = try VaultFolderStore(rootURL: directory.appendingPathComponent("LargePhone"))
        let transport = LunaVaultGoTransport(configuration: .init(stateDirectory: store.identityDirectory))
        let runtime = try VaultConnectedRuntime(store: store, dialer: transport, lookup: nil,
            localID: try transport.identity())
        try await runtime.pair(code: server.code.text)
        let progress = TransferProgressRecorder()
        let pulled = try await runtime.fileURL(named: "From Mac.bin") { await progress.record($0) }
        let values = await progress.values
        XCTAssertEqual(values.first?.completedBytes, 0)
        XCTAssertEqual(values.last?.completedBytes, Int64(expected.count))
        XCTAssertTrue(zip(values, values.dropFirst()).allSatisfy { $0.completedBytes < $1.completedBytes })
        XCTAssertEqual(try Data(contentsOf: pulled), expected)
        await runtime.stop()
    }

    func testPhotoFormatSettingsPersist() async throws {
        let store = try VaultFolderStore(rootURL: directory.appendingPathComponent("PhotoSettingsPhone"))
        let runtime = try VaultConnectedRuntime(store: store, dialer: RejectingDialer(), lookup: nil,
            localID: try DeviceID(bytes: Data(repeating: 1, count: 32)))
        let defaults = try await runtime.photoExportFormats()
        XCTAssertEqual(defaults.0, .jpeg)
        XCTAssertEqual(defaults.1, .mp4)
        try await runtime.setPhotoImageFormat(.original)
        try await runtime.setPhotoVideoFormat(.original)
        let reopened = try VaultFolderStore(rootURL: store.rootURL)
        XCTAssertEqual(try reopened.settings().photoImageFormat, .original)
        XCTAssertEqual(try reopened.settings().photoVideoFormat, .original)
    }

    func testCellularTriesRemoteRoutesBeforeHomeLANAndRestoresThemFromKeychain() async throws {
        let mac = try DeviceID(bytes: Data(repeating: 2, count: 32))
        let lan = VaultPeerAddress.tcp(host: "192.168.1.7", port: 49200)
        let direct = VaultPeerAddress.iroh(endpoint: String(repeating: "a", count: 64))
        let tailnet = VaultPeerAddress.tailscale(host: "100.64.0.7", port: 49200)
        let peer = VaultPeerRecord(deviceID: mac, name: "Mac", manualAddresses: [lan, tailnet, direct],
            folderID: "vault", lastConnectedAt: Date())
        let pairing = try LunaMacCredentials.Pairing(peer: peer)
        XCTAssertFalse(pairing.addresses.contains(direct.description))
        let data = try JSONEncoder().encode(pairing)
        let restored = try JSONDecoder().decode(LunaMacCredentials.Pairing.self, from: data).peer()
        let cellular = VaultAddressResolver(lookup: nil, isOnCellular: { true })
        let wifi = VaultAddressResolver(lookup: nil, isOnCellular: { false })
        let away = try await cellular.addresses(for: restored)
        let home = try await wifi.addresses(for: restored)
        XCTAssertEqual(away, [direct, tailnet, lan])
        XCTAssertEqual(home, [lan, direct, tailnet])
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacy.removeValue(forKey: "irohAddresses")
        let legacyPeer = try JSONDecoder().decode(LunaMacCredentials.Pairing.self,
            from: JSONSerialization.data(withJSONObject: legacy)).peer()
        let oldRoutes = try await cellular.addresses(for: legacyPeer)
        XCTAssertEqual(oldRoutes, [tailnet, lan])
    }

    func testNearbyLookupRepairsVerifiedLANRoutesAndSkipsCellularAndNewPairings() async throws {
        let mac = try DeviceID(bytes: Data(repeating: 2, count: 32))
        let stale = VaultPeerAddress.tcp(host: "192.168.1.5", port: 49200)
        let current = VaultPeerAddress.tcp(host: "mac.local.", port: 51000)
        let lookup = NearbyLookup(address: current)
        let wifi = VaultAddressResolver(lookup: lookup, isOnCellular: { false })
        let cellular = VaultAddressResolver(lookup: lookup, isOnCellular: { true })
        var peer = VaultPeerRecord(deviceID: mac, name: "Mac", manualAddresses: [stale])
        let unverified = try await wifi.addresses(for: peer)
        peer.lastConnectedAt = Date()
        let away = try await cellular.addresses(for: peer)
        let home = try await wifi.addresses(for: peer)
        XCTAssertEqual(unverified, [stale])
        XCTAssertEqual(away, [stale])
        XCTAssertEqual(home, [current, stale])
        let queries = await lookup.queries
        XCTAssertEqual(queries, [mac])
    }

    func testConcurrentBrowseAndReconnectShareOneDialAndKeepLastRemoteRoute() async throws {
        let folder = directory.appendingPathComponent("Files")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let mac = try await LocalMacPeer(root: directory.appendingPathComponent("Mac"), folder: folder)
        defer { mac.close() }
        let transport = LunaVaultGoTransport(configuration: .init(stateDirectory: directory.appendingPathComponent("PhoneIdentity")))
        let dialer = DelayedDialer(transport: transport)
        let store = try VaultFolderStore(rootURL: directory.appendingPathComponent("Phone"))
        let remote = VaultPeerAddress.iroh(endpoint: String(repeating: "a", count: 64))
        try store.savePeer(VaultPeerRecord(deviceID: mac.code.deviceID, name: "Mac",
            manualAddresses: mac.code.addresses + (1...24).map {
                .tcp(host: "192.168.1." + String($0), port: 49200)
            } + [remote], folderID: "vault", lastConnectedAt: Date()))
        let session = VaultSyncSession(store: store, dialer: dialer, lookup: nil, localDevice: try transport.identity())
        async let foreground: Void = session.start()
        async let locations = session.browseMac(VaultMacBrowseRequest(.locations))
        _ = try await foreground
        let listing = try await locations
        XCTAssertFalse(listing.entries.isEmpty)
        let calls = await dialer.calls
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(try XCTUnwrap(store.peer()).manualAddresses.contains(remote))
        await session.stop()
    }

    func testSessionDoesNotReportConnectedBeforeMacIndexArrives() async throws {
        let phone = try DeviceID(bytes: Data(repeating: 1, count: 32))
        let mac = try DeviceID(bytes: Data(repeating: 2, count: 32))
        let store = try VaultFolderStore(rootURL: directory.appendingPathComponent("Pending"))
        try store.savePeer(VaultPeerRecord(deviceID: mac, name: "Mac",
            manualAddresses: [.tcp(host: "localhost", port: 22000)], folderID: "vault"))
        let (clientStream, serverStream) = PipeByteStream.pair()
        let delegate = EmptyDelegate()
        let server = BEPConnection(stream: serverStream, peerDevice: phone,
            localHello: BEPHello(deviceName: "Mac", clientName: "Test", clientVersion: "1"), delegate: delegate)
        let session = VaultSyncSession(store: store, dialer: StreamDialer(stream: clientStream), lookup: nil, localDevice: phone)
        async let serverHello = server.start()
        try await session.start()
        _ = try await serverHello
        let pending = await session.currentState
        XCTAssertEqual(pending, .syncing)
        XCTAssertNil(try store.peer()?.lastConnectedAt)
        try await server.send(clusterConfig: BEPClusterConfig(folders: [BEPFolder(id: "vault", label: "Vault",
            devices: [BEPDevice(id: mac, name: "Mac"), BEPDevice(id: phone, name: "Phone")])]))
        try await server.send(index: BEPIndex(folder: "vault", files: [], lastSequence: 0, isUpdate: false))
        try await session.waitForInitialIndex(timeout: 1)
        let connected = await session.currentState
        XCTAssertEqual(connected, .connected)
        XCTAssertNotNil(try store.peer()?.lastConnectedAt)
        await session.stop()
        await server.close(reason: "Test ended")
    }

    func testRealTLSRejectsWrongMacIdentity() async throws {
        let folder = directory.appendingPathComponent("Shared")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let server = try await LocalMacPeer(root: directory.appendingPathComponent("Mac"), folder: folder)
        defer { server.close() }
        let transport = LunaVaultGoTransport(configuration: .init(stateDirectory: directory.appendingPathComponent("PhoneIdentity")))
        let wrong = try DeviceID(bytes: Data(repeating: 99, count: 32))
        do {
            let stream = try await transport.dial(XCTUnwrap(server.code.addresses.first), expecting: wrong)
            stream.close()
            XCTFail("A route must never override the certificate identity")
        } catch { }
    }

    func testHelloTimeoutActuallyClosesBlockedStream() async throws {
        let (client, server) = PipeByteStream.pair()
        defer { server.close() }
        let delegate = EmptyDelegate()
        var timing = BEPConnectionTiming(); timing.helloTimeout = 0.1
        let connection = BEPConnection(stream: client, peerDevice: try DeviceID(bytes: Data(repeating: 1, count: 32)),
            localHello: BEPHello(deviceName: "Phone", clientName: "Test", clientVersion: "1"), delegate: delegate, timing: timing)
        let start = Date()
        do { try await connection.start(); XCTFail("A silent peer must time out") } catch { }
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    func testPerFileSentBytesCountAfterABlockResponse() async throws {
        let phone = try DeviceID(bytes: Data(repeating: 1, count: 32))
        let mac = try DeviceID(bytes: Data(repeating: 2, count: 32))
        let store = try VaultFolderStore(rootURL: directory.appendingPathComponent("Progress"))
        try store.savePeer(VaultPeerRecord(deviceID: mac, name: "Mac",
            manualAddresses: [.tcp(host: "localhost", port: 22000)], folderID: "vault", lastConnectedAt: Date()))
        let (clientStream, serverStream) = PipeByteStream.pair()
        let delegate = EmptyDelegate()
        let server = BEPConnection(stream: serverStream, peerDevice: phone,
            localHello: BEPHello(deviceName: "Mac", clientName: "Test", clientVersion: "1"), delegate: delegate)
        let session = VaultSyncSession(store: store, dialer: StreamDialer(stream: clientStream), lookup: nil, localDevice: phone)
        async let hello = server.start()
        try await session.start()
        _ = try await hello
        try await server.send(clusterConfig: BEPClusterConfig(folders: [BEPFolder(id: "vault", label: "Vault",
            devices: [BEPDevice(id: mac, name: "Mac"), BEPDevice(id: phone, name: "Phone")])]))
        try await server.send(index: BEPIndex(folder: "vault", files: [], isUpdate: false))
        try await session.waitForInitialIndex(timeout: 1)
        let source = directory.appendingPathComponent("progress.bin")
        let contents = Data(repeating: 7, count: 64 * 1_024)
        try contents.write(to: source)
        let file = try await session.addFile(at: source, named: source.lastPathComponent)
        let received = try await server.request(folder: "vault", name: file.name,
                                                block: XCTUnwrap(file.blocks.first), blockNo: 0)
        XCTAssertEqual(received, contents)
        let deadline = Date().addingTimeInterval(1)
        var sent = await session.sentBytesByFile[file.name]
        while Date() < deadline, sent != Int64(contents.count) {
            try await Task.sleep(for: .milliseconds(10))
            sent = await session.sentBytesByFile[file.name]
        }
        XCTAssertEqual(sent, Int64(contents.count))
        await session.stop(); await server.close(reason: "Test ended")
    }

    func testNextUploadDoesNotReannouncePreviouslyConfirmedLargeFile() async throws {
        let folder = directory.appendingPathComponent("Shared")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let phone = try DeviceID(bytes: Data(repeating: 1, count: 32))
        let mac = try DeviceID(bytes: Data(repeating: 2, count: 32))
        let store = try VaultFolderStore(rootURL: directory.appendingPathComponent("Phone"))
        try store.savePeer(VaultPeerRecord(deviceID: mac, name: "Mac",
            manualAddresses: [.tcp(host: "localhost", port: 22000)], folderID: "vault", lastConnectedAt: Date()))
        let index = try CompanionIndex(databaseURL: directory.appendingPathComponent("Mac.sqlite"))
        let delegate = CompanionBEPDelegate(rootURL: folder, index: index, localDevice: mac, folderID: "vault")
        let (phoneStream, macStream) = PipeByteStream.pair()
        let server = BEPConnection(stream: macStream, peerDevice: phone,
            localHello: BEPHello(deviceName: "Mac", clientName: "Test", clientVersion: "1"), delegate: delegate)
        let session = VaultSyncSession(store: store, dialer: StreamDialer(stream: phoneStream), lookup: nil, localDevice: phone)
        async let hello = server.start()
        try await session.start()
        _ = try await hello
        try await server.send(clusterConfig: BEPClusterConfig(folders: [BEPFolder(id: "vault", label: "Vault",
            devices: [BEPDevice(id: mac, name: "Mac"), BEPDevice(id: phone, name: "Phone")])]))
        try await server.send(index: BEPIndex(folder: "vault", files: [], isUpdate: false))
        delegate.startServing(server)
        try await session.waitForInitialIndex(timeout: 1)
        do {
            let first = directory.appendingPathComponent("large.bin")
            let contents = Data(repeating: 7, count: 16 * 1024 * 1024)
            try contents.write(to: first)
            _ = try await session.addFile(at: first, named: "large.bin")
            try await waitForConfirmation(in: store)
            XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("large.bin")), contents)

            // A previously confirmed file must not be re-read or re-applied on
            // the next import. An independent Mac edit makes that visible.
            let edited = Data("Edited on Mac after confirmation".utf8)
            try edited.write(to: folder.appendingPathComponent("large.bin"))
            let second = directory.appendingPathComponent("next.bin")
            try Data("Next file".utf8).write(to: second)
            _ = try await session.addFile(at: second, named: "next.bin")
            try await waitForConfirmation(in: store)
            XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("next.bin")), Data("Next file".utf8))
            XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("large.bin")), edited)
            XCTAssertTrue(try store.pendingLocalChanges().isEmpty)
        } catch {
            await session.stop()
            await server.close(reason: "Test ended")
            throw error
        }
        await session.stop()
        await server.close(reason: "Test ended")
    }

    private func waitForConfirmation(in store: VaultFolderStore) async throws {
        let deadline = Date().addingTimeInterval(3)
        while try !store.pendingLocalChanges().isEmpty {
            guard Date() < deadline else { throw VaultSyncSessionError.uploadPending }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func testInitialIndexTimeoutClosesSessionSoNextStartCanRedial() async throws {
        let phone = try DeviceID(bytes: Data(repeating: 1, count: 32))
        let mac = try DeviceID(bytes: Data(repeating: 2, count: 32))
        let store = try VaultFolderStore(rootURL: directory.appendingPathComponent("Timeout"))
        try store.savePeer(VaultPeerRecord(deviceID: mac, name: "Mac",
            manualAddresses: [.tcp(host: "localhost", port: 22000)], folderID: "vault", lastConnectedAt: Date()))
        let (clientStream, serverStream) = PipeByteStream.pair()
        let delegate = EmptyDelegate()
        let server = BEPConnection(stream: serverStream, peerDevice: phone,
            localHello: BEPHello(deviceName: "Mac", clientName: "Test", clientVersion: "1"), delegate: delegate)
        let session = VaultSyncSession(store: store, dialer: StreamDialer(stream: clientStream), lookup: nil, localDevice: phone)
        async let hello = server.start()
        try await session.start()
        _ = try await hello
        do {
            try await session.waitForInitialIndex(timeout: 0.05)
            XCTFail("Silent Mac must time out")
        } catch let error as VaultSyncSessionError { XCTAssertEqual(error, .initialIndexTimedOut) }
        let connected = await session.isConnected
        XCTAssertFalse(connected, "A timed-out session must not be reused by start()")
        let state = await session.currentState
        XCTAssertEqual(state, .offline("Initial index timed out"))
        await server.close(reason: "Test ended")
    }

    func testCloseUnblocksAStalledWrite() async throws {
        let (clientStream, serverStream) = PipeByteStream.pair()
        let stream = ControlledWriteStream(base: clientStream)
        let delegate = EmptyDelegate()
        let connection = BEPConnection(stream: stream, peerDevice: try DeviceID(bytes: Data(repeating: 1, count: 32)),
            localHello: BEPHello(deviceName: "Phone", clientName: "Test", clientVersion: "1"), delegate: delegate)
        try await serverStream.write(BEPFraming.encodeHello(BEPHello(deviceName: "Mac", clientName: "Test", clientVersion: "1")))
        try await connection.start()
        stream.mode = .stall
        let started = Date()
        await connection.close(reason: "Reconnect stalled transfer")
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        let closed = await connection.isClosed
        XCTAssertTrue(closed)
        serverStream.close()
    }

    func testWriteFailureImmediatelyClosesConnection() async throws {
        let (clientStream, serverStream) = PipeByteStream.pair()
        let stream = ControlledWriteStream(base: clientStream)
        let delegate = EmptyDelegate()
        let connection = BEPConnection(stream: stream, peerDevice: try DeviceID(bytes: Data(repeating: 1, count: 32)),
            localHello: BEPHello(deviceName: "Phone", clientName: "Test", clientVersion: "1"), delegate: delegate)
        try await serverStream.write(BEPFraming.encodeHello(BEPHello(deviceName: "Mac", clientName: "Test", clientVersion: "1")))
        try await connection.start()
        stream.mode = .fail
        do { try await connection.send(clusterConfig: BEPClusterConfig(folders: [])); XCTFail("Write should fail") }
        catch { }
        let closed = await connection.isClosed
        XCTAssertTrue(closed, "A failed announcement must trigger reconnect rather than leave the session connected")
        serverStream.close()
    }

    func testRollingBlockWindowIsBoundedAndDoesNotWaitForSlowFirstBlock() async throws {
        let bytes = Data(repeating: 7, count: 24 * BlockLayout.minimumBlockSize)
        let blocks = BlockLayout.blocks(for: bytes).blocks
        let probe = TransferWindowProbe(bytes: bytes)
        var output = Data(count: bytes.count)
        try await BEPBlockTransfer.receive(blocks: blocks, request: { index, block in
            try await probe.read(index, block: block)
        }, write: { _, block, data in
            output.replaceSubrange(Int(block.offset)..<(Int(block.offset) + data.count), with: data)
        })
        XCTAssertEqual(output, bytes)
        let peak = await probe.peak
        let refilled = await probe.refilledBeforeFirstCompleted
        XCTAssertGreaterThan(peak, 1)
        XCTAssertLessThanOrEqual(peak, BEPBlockTransfer.maximumOutstandingRequests)
        XCTAssertTrue(refilled)
    }

    func testLargeBlocksLimitWindowToThirtyTwoMiB() async throws {
        let bytes = Data(repeating: 7, count: 3 * BlockLayout.maximumBlockSize)
        let blocks = BlockLayout.blocks(for: bytes, blockSize: BlockLayout.maximumBlockSize).blocks
        let probe = TransferWindowProbe(bytes: bytes)
        var received = 0
        try await BEPBlockTransfer.receive(blocks: blocks, request: { index, block in
            try await probe.read(index, block: block)
        }, write: { _, _, data in received += data.count })
        let peak = await probe.peak
        XCTAssertEqual(peak, 2)
        XCTAssertEqual(received, bytes.count)
    }

    func testBlockWindowLatencyBenchmark() async throws {
        let bytes = Data(repeating: 5, count: 32 * BlockLayout.minimumBlockSize)
        let blocks = BlockLayout.blocks(for: bytes).blocks
        let request: @Sendable (Int, BlockInfo) async throws -> Data = { _, block in
            try await Task.sleep(for: .milliseconds(20))
            return bytes.subdata(in: Int(block.offset)..<(Int(block.offset) + Int(block.size)))
        }
        let serialStart = Date()
        for (index, block) in blocks.enumerated() {
            let data = try await request(index, block)
            XCTAssertEqual(SHA256Digest.hash(data), block.hash)
        }
        let serialSeconds = Date().timeIntervalSince(serialStart)
        let windowStart = Date()
        var received = 0
        try await BEPBlockTransfer.receive(blocks: blocks, request: request,
                                           write: { _, _, data in received += data.count })
        let windowSeconds = Date().timeIntervalSince(windowStart)
        XCTAssertEqual(received, bytes.count)
        print("Vault 4 MiB / 20 ms simulated request latency: serial=\(serialSeconds)s window=\(windowSeconds)s speedup=\(serialSeconds / windowSeconds)x")
    }

    func testCorruptBlockIsNeverWritten() async throws {
        let bytes = Data([1, 2, 3])
        let blocks = BlockLayout.blocks(for: bytes).blocks
        var writes = 0
        do {
            try await BEPBlockTransfer.receive(blocks: blocks,
                request: { _, _ in Data([3, 2, 1]) }, write: { _, _, _ in writes += 1 })
            XCTFail("Corrupt bytes must be rejected")
        } catch let error as BEPRequestError { XCTAssertEqual(error, .hashMismatch) }
        XCTAssertEqual(writes, 0)
    }

    func testBlockRequestTimesOutEvenWhilePingsContinue() async throws {
        let phone = try DeviceID(bytes: Data(repeating: 1, count: 32))
        let mac = try DeviceID(bytes: Data(repeating: 2, count: 32))
        let (clientStream, serverStream) = PipeByteStream.pair()
        let clientDelegate = EmptyDelegate()
        let serverDelegate = SlowDelegate()
        var clientTiming = BEPConnectionTiming()
        clientTiming.requestTimeout = 0.1
        clientTiming.pingInterval = 0.02
        clientTiming.timerTick = 0.01
        var serverTiming = BEPConnectionTiming()
        serverTiming.pingInterval = 0.02
        serverTiming.timerTick = 0.01
        let client = BEPConnection(stream: clientStream, peerDevice: mac,
            localHello: BEPHello(deviceName: "Phone", clientName: "Test", clientVersion: "1"),
            delegate: clientDelegate, timing: clientTiming)
        let server = BEPConnection(stream: serverStream, peerDevice: phone,
            localHello: BEPHello(deviceName: "Mac", clientName: "Test", clientVersion: "1"),
            delegate: serverDelegate, timing: serverTiming)
        async let hello = server.start()
        try await client.start()
        _ = try await hello
        try await client.send(clusterConfig: BEPClusterConfig(folders: []))
        try await server.send(clusterConfig: BEPClusterConfig(folders: []))
        let block = BlockInfo(offset: 0, size: 1, hash: SHA256Digest.hash(Data([7])))
        do {
            _ = try await client.request(folder: "vault", name: "slow.bin", block: block, blockNo: 0)
            XCTFail("An unanswered block must not wait forever")
        } catch let error as BEPStreamError {
            XCTAssertEqual(error, .timedOut)
        }
        let closed = await client.isClosed
        XCTAssertTrue(closed)
        await server.close(reason: "Test ended")
    }

    func testMacRescanPreservesConfirmedVersionAndDeletion() throws {
        let folder = directory.appendingPathComponent("Rescan")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("archive.zip")
        try Data(repeating: 7, count: 128).write(to: url)
        let scanner = CompanionFolderScanner(rootURL: folder, deviceShortID: 22)
        let index = try CompanionIndex(databaseURL: directory.appendingPathComponent("RescanIndex.sqlite"))
        let initial = try XCTUnwrap(scanner.scan().first?.info)
        var received = initial
        received.version = VersionVector(counters: [VersionCounter(id: 11, value: 123)])
        received.sequence = 12
        try index.upsert(CompanionFileRecord(info: received))

        try index.reconcileScan(scanner.scan(), deviceShortID: 22)
        XCTAssertEqual(try index.file(named: received.name)?.version, received.version)

        try FileManager.default.removeItem(at: url)
        try index.reconcileScan(scanner.scan(), deviceShortID: 22)
        let deleted = try XCTUnwrap(index.file(named: received.name))
        XCTAssertTrue(deleted.deleted)
        XCTAssertNoThrow(try deleted.validateForWire())
        XCTAssertEqual(deleted.version.value(for: 11), 123)
        XCTAssertGreaterThan(deleted.version.value(for: 22), 0)

        try index.reconcileScan(scanner.scan(), deviceShortID: 22)
        XCTAssertEqual(try index.file(named: received.name)?.version, deleted.version)
        let reopened = try CompanionIndex(databaseURL: directory.appendingPathComponent("RescanIndex.sqlite"))
        XCTAssertEqual(try reopened.file(named: received.name)?.deleted, true)
    }

    func testMacResumesVerifiedBlocksAndReportsTheirProgress() async throws {
        let phone = try DeviceID(bytes: Data(repeating: 1, count: 32))
        let mac = try DeviceID(bytes: Data(repeating: 2, count: 32))
        let folder = directory.appendingPathComponent("Resume")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let first = Data(repeating: 3, count: BlockLayout.minimumBlockSize)
        let second = Data(repeating: 4, count: BlockLayout.minimumBlockSize)
        let bytes = first + second
        let layout = BlockLayout.blocks(for: bytes)
        let version = VersionVector(counters: [VersionCounter(id: phone.shortID, value: 1)])
        let file = BEPFileInfo(name: "archive.zip", size: Int64(bytes.count), modifiedS: 1_700_000_000,
            modifiedBy: phone.shortID, noPermissions: true, version: version,
            blockSize: Int32(layout.blockSize), blocks: layout.blocks,
            blocksHash: BlockLayout.blocksHash(layout.blocks))
        let nameHash = SHA256Digest.hash(Data(file.name.utf8)).map { String(format: "%02x", $0) }.joined()
        let versionHash = SHA256Digest.hash(version.storageBytes).map { String(format: "%02x", $0) }.joined()
        let partial = folder.appendingPathComponent(".luna-upload-\(nameHash)-\(versionHash)")
        try first.write(to: partial)
        let index = try CompanionIndex(databaseURL: directory.appendingPathComponent("ResumeIndex.sqlite"))
        let macDelegate = CompanionBEPDelegate(rootURL: folder, index: index, localDevice: mac, folderID: "vault")
        let phoneDelegate = SecondBlockOnlyDelegate(bytes: second)
        let (phoneStream, macStream) = PipeByteStream.pair()
        let phoneConnection = BEPConnection(stream: phoneStream, peerDevice: mac,
            localHello: BEPHello(deviceName: "Phone", clientName: "Test", clientVersion: "1"), delegate: phoneDelegate)
        let macConnection = BEPConnection(stream: macStream, peerDevice: phone,
            localHello: BEPHello(deviceName: "Mac", clientName: "Test", clientVersion: "1"), delegate: macDelegate)
        async let hello = macConnection.start()
        try await phoneConnection.start()
        _ = try await hello
        try await phoneConnection.send(clusterConfig: BEPClusterConfig(folders: []))
        try await macConnection.send(clusterConfig: BEPClusterConfig(folders: []))
        macDelegate.startServing(macConnection)
        try await phoneConnection.send(index: BEPIndex(folder: "vault", files: [file], isUpdate: true))
        let destination = folder.appendingPathComponent(file.name)
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline && !FileManager.default.fileExists(atPath: destination.path) {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(try Data(contentsOf: destination), bytes)
        XCTAssertFalse(phoneDelegate.requestedFirstBlock)
        XCTAssertTrue(phoneDelegate.resumedBlockIndexes.contains(0))
        await phoneConnection.close(reason: "Test ended")
        await macConnection.close(reason: "Test ended")
    }
}

private actor NearbyLookup: VaultPeerLookup, VaultNearbyPeerLookup {
    let address: VaultPeerAddress
    private(set) var queries: [DeviceID] = []
    init(address: VaultPeerAddress) { self.address = address }
    func nearbyAddress(for device: DeviceID) async -> VaultPeerAddress? {
        queries.append(device)
        return address
    }
    func lookup(_ device: DeviceID) async throws -> VaultDiscoveryResult {
        XCTFail("A known pairing should not trigger public discovery")
        return VaultDiscoveryResult(addresses: [], seen: nil)
    }
}

private actor DelayedDialer: VaultPeerDialing {
    let transport: LunaVaultGoTransport
    private(set) var calls = 0
    init(transport: LunaVaultGoTransport) { self.transport = transport }
    func dial(_ address: VaultPeerAddress, expecting device: DeviceID) async throws -> any BEPByteStream {
        calls += 1
        guard case .tcp("127.0.0.1", _) = address else { throw VaultTransportError.notSupported }
        try await Task.sleep(for: .milliseconds(100))
        return try await transport.dial(address, expecting: device)
    }
}

private actor RecordingCommandPeer: BEPConnectionDelegate {
    let generation = UUID()
    private(set) var script: String?
    private(set) var automatic: VaultMacCommand.Manifest?
    private(set) var input: String?
    private var supportsAutomaticCommands: Bool?

    func enableAutomaticCommands() { supportsAutomaticCommands = true }

    func connection(_ connection: BEPConnection, didReceive clusterConfig: BEPClusterConfig) async {}
    func connection(_ connection: BEPConnection, didReceive index: BEPIndex) async {}
    func connection(_ connection: BEPConnection, didCloseWith error: Error?) async {}

    func connection(_ connection: BEPConnection, serve request: BEPRequest) async -> Result<Data, BEPErrorCode> {
        guard request.folder == VaultMacCommand.folder,
              let request = try? VaultMacCommand.Request(wire: request) else { return .failure(.noSuchFile) }
        var reply = VaultMacCommand.Reply()
        reply.generation = generation
        switch request.operation {
        case .probe: reply.supportsAutomaticCommands = supportsAutomaticCommands
        case .reserveAutomatic(_, let manifest): automatic = manifest
        case .reserve(_, let manifest): script = manifest.script
        case .submit(let id):
            var job = VaultMacCommand.Snapshot(id: id)
            job.state = .succeeded
            reply.job = job
        case .terminalStart(let id, _, _): reply.terminal = .init(id: id, ended: false)
        case .terminalWrite(_, _, let encoded): input = encoded
        default: return .failure(.noSuchFile)
        }
        guard let data = try? JSONEncoder().encode(reply) else { return .failure(.invalidFile) }
        return .success(data)
    }
}

private struct RejectingDialer: VaultPeerDialing {
    func dial(_ address: VaultPeerAddress, expecting: DeviceID) async throws -> any BEPByteStream {
        throw VaultTransportError.unreachable("Test Mac is offline")
    }
}
private final class EmptyDelegate: BEPConnectionDelegate, @unchecked Sendable {
    func connection(_ connection: BEPConnection, didReceive clusterConfig: BEPClusterConfig) async {}
    func connection(_ connection: BEPConnection, didReceive index: BEPIndex) async {}
    func connection(_ connection: BEPConnection, serve request: BEPRequest) async -> Result<Data, BEPErrorCode> { .failure(.noSuchFile) }
    func connection(_ connection: BEPConnection, didCloseWith error: Error?) async {}
}

private final class SlowDelegate: BEPConnectionDelegate, @unchecked Sendable {
    func connection(_ connection: BEPConnection, didReceive clusterConfig: BEPClusterConfig) async {}
    func connection(_ connection: BEPConnection, didReceive index: BEPIndex) async {}
    func connection(_ connection: BEPConnection, serve request: BEPRequest) async -> Result<Data, BEPErrorCode> {
        try? await Task.sleep(for: .seconds(1))
        return .success(Data([7]))
    }
    func connection(_ connection: BEPConnection, didCloseWith error: Error?) async {}
}

private final class SecondBlockOnlyDelegate: BEPConnectionDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let bytes: Data
    private var firstRequested = false
    private var resumed: [Int] = []
    init(bytes: Data) { self.bytes = bytes }
    var requestedFirstBlock: Bool { lock.lock(); defer { lock.unlock() }; return firstRequested }
    var resumedBlockIndexes: [Int] { lock.lock(); defer { lock.unlock() }; return resumed }
    func connection(_ connection: BEPConnection, didReceive clusterConfig: BEPClusterConfig) async {}
    func connection(_ connection: BEPConnection, didReceive index: BEPIndex) async {}
    func connection(_ connection: BEPConnection, didReceive downloadProgress: BEPDownloadProgress) async {
        lock.withLock { resumed += downloadProgress.updates.flatMap(\.blockIndexes) }
    }
    func connection(_ connection: BEPConnection, serve request: BEPRequest) async -> Result<Data, BEPErrorCode> {
        if request.blockNo == 0 {
            lock.withLock { firstRequested = true }
            return .failure(.noSuchFile)
        }
        return .success(bytes)
    }
    func connection(_ connection: BEPConnection, didCloseWith error: Error?) async {}
}

/// Real Go TLS sockets on loopback; uses the production companion file delegate.
/// No discovery, tailnet, cloud account, or user folder is touched.
private final class LocalMacPeer: @unchecked Sendable {
    let code: VaultPairingCode
    private let listener: LunaVaultGoListener
    private var task: Task<Void, Never>?
    private let lock = NSLock()
    private var sessions: [(BEPConnection, CompanionBEPDelegate)] = []

    init(root: URL, folder: URL, account: CompanionAccountGate? = nil, clients: ClientStartupRecorder? = nil) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let transport = LunaVaultGoTransport(configuration: .init(stateDirectory: root.appendingPathComponent("Identity")))
        let identity = try transport.identity()
        listener = try await transport.listen(bindAddress: "127.0.0.1:0")
        let addresses = await listener.announcedAddresses.compactMap(VaultPeerAddress.init(syncthingURL:))
        code = VaultPairingCode(deviceID: identity, addresses: addresses)
        let listener = self.listener
        task = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let peer = try await listener.accept()
                    guard let self else { peer.stream.close(); return }
                    if let account {
                        guard account.allows(peer.device, pairingOpen: true),
                              account.approve(peer.device, generation: account.generation) else { peer.stream.close(); continue }
                    }
                    let index = try CompanionIndex(databaseURL: root.appendingPathComponent("index.sqlite"))
                    try index.replace(with: CompanionFolderScanner(rootURL: folder, deviceShortID: identity.shortID).scan())
                    let delegate = CompanionBEPDelegate(rootURL: folder, index: index, localDevice: identity, folderID: "vault", clientStarted: { clients?.record($0) })
                    let connection = BEPConnection(stream: peer.stream, peerDevice: peer.device,
                        localHello: BEPHello(deviceName: "Mac", clientName: "Test", clientVersion: "1",
                            connectionAddresses: addresses.map(\.description)), delegate: delegate)
                    self.retain(connection, delegate)
                    _ = try await connection.start()
                    try await connection.send(clusterConfig: BEPClusterConfig(folders: [BEPFolder(id: "vault", label: "Vault",
                        devices: [BEPDevice(id: identity, name: "Mac"), BEPDevice(id: peer.device, name: "Phone")])]))
                    let files = try index.all()
                    delegate.startServing(connection)
                    try await connection.send(index: BEPIndex(folder: "vault", files: files,
                        lastSequence: files.map(\.sequence).max() ?? 0, isUpdate: false))
                } catch { return }
            }
        }
    }
    private func retain(_ connection: BEPConnection, _ delegate: CompanionBEPDelegate) {
        lock.lock(); sessions.append((connection, delegate)); lock.unlock()
    }
    func close() {
        task?.cancel(); listener.close()
        lock.lock(); let current = sessions; sessions = []; lock.unlock()
        for (connection, _) in current { Task { await connection.close(reason: "Test ended") } }
    }
}

private struct StreamDialer: VaultPeerDialing {
    let stream: any BEPByteStream
    func dial(_ address: VaultPeerAddress, expecting: DeviceID) async throws -> any BEPByteStream { stream }
}

private actor TransferWindowProbe {
    let bytes: Data
    var active = 0
    var peak = 0
    var firstCompleted = false
    var refilledBeforeFirstCompleted = false
    init(bytes: Data) { self.bytes = bytes }
    func read(_ index: Int, block: BlockInfo) async throws -> Data {
        active += 1
        peak = max(peak, active)
        defer { active -= 1 }
        if index >= BEPBlockTransfer.maximumOutstandingRequests, !firstCompleted {
            refilledBeforeFirstCompleted = true
        }
        try await Task.sleep(for: .milliseconds(index == 0 ? 200 : 10))
        if index == 0 { firstCompleted = true }
        return bytes.subdata(in: Int(block.offset)..<(Int(block.offset) + Int(block.size)))
    }
}

private final class ControlledWriteStream: BEPByteStream, @unchecked Sendable {
    enum Mode { case normal, fail, stall }
    private let base: any BEPByteStream
    private let lock = NSLock()
    private var storedMode: Mode = .normal
    private var closed = false
    private var pending: [CheckedContinuation<Void, Error>] = []
    var mode: Mode {
        get { lock.withLock { storedMode } }
        set { lock.withLock { storedMode = newValue } }
    }
    init(base: any BEPByteStream) { self.base = base }
    func read(exactly count: Int) async throws -> Data { try await base.read(exactly: count) }
    func write(_ data: Data) async throws {
        switch mode {
        case .normal: try await base.write(data)
        case .fail: throw BEPStreamError.closed
        case .stall:
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.withLock {
                    if closed { continuation.resume(throwing: BEPStreamError.closed) }
                    else { pending.append(continuation) }
                }
            }
        }
    }
    func close() {
        let waiters = lock.withLock { () -> [CheckedContinuation<Void, Error>] in
            closed = true
            defer { pending.removeAll() }
            return pending
        }
        base.close()
        waiters.forEach { $0.resume(throwing: BEPStreamError.closed) }
    }
}


private final class MemoryMacCredentials: LunaMacCredentialStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: LunaMacCredentials?
    func load() throws -> LunaMacCredentials? { lock.withLock { stored } }
    func save(_ credentials: LunaMacCredentials) throws { lock.withLock { stored = credentials } }
}

private final class ClientStartupRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = Set<LunaMacClient>()
    var clients: Set<LunaMacClient> { lock.withLock { stored } }
    func record(_ client: LunaMacClient) { lock.withLock { _ = stored.insert(client) } }
}

final class UnifiedMacConnectionTests: XCTestCase {
    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("UnifiedMacTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    func testTwoDevicesRestoreOneIdentityAnnounceAppsRejectOutsiderAndShareDisconnect() async throws {
        let credentials = MemoryMacCredentials(), account = CompanionAccountGate(), clients = ClientStartupRecorder()
        let folder = root.appendingPathComponent("Files")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let mac = try await LocalMacPeer(root: root.appendingPathComponent("Mac"), folder: folder, account: account, clients: clients)
        defer { mac.close() }
        let firstStore = try VaultFolderStore(rootURL: root.appendingPathComponent("iPhone"))
        let first = try LunaMacConnection.makeRuntime(client: .vault, store: firstStore, credentials: credentials)
        try await first.pair(code: mac.code.text)
        let firstSnapshot = try await first.pairingSnapshot()
        XCTAssertEqual(account.trustedDevice?.description, firstSnapshot.localDeviceID)
        // A second physical device has a different filesystem and no local pairing.
        let secondStore = try VaultFolderStore(rootURL: root.appendingPathComponent("iPad"))
        let second = try LunaMacConnection.makeRuntime(client: .music, store: secondStore, credentials: credentials)
        let secondSnapshot = try await second.pairingSnapshot()
        XCTAssertTrue(secondSnapshot.isPaired)
        XCTAssertEqual(secondSnapshot.localDeviceID, firstSnapshot.localDeviceID)
        await second.reconnect()
        let secondStatus = await second.connectionStatus()
        XCTAssertEqual(secondStatus, .connected)
        XCTAssertEqual(clients.clients, [.vault, .music])
        let sharedVault = try LunaMacConnection.makeRuntime(client: .vault, store: secondStore, credentials: credentials)
        await sharedVault.reconnect()
        XCTAssertEqual(clients.clients, Set(LunaMacClient.allCases))
        // A different iCloud Keychain cannot replace the approved identity.
        let outsider = try LunaMacConnection.makeRuntime(client: .vault,
            store: VaultFolderStore(rootURL: root.appendingPathComponent("OtherAccount")), credentials: MemoryMacCredentials())
        do { try await outsider.pair(code: mac.code.text); XCTFail("Allowed a second account") } catch { }
        XCTAssertEqual(account.trustedDevice?.description, firstSnapshot.localDeviceID)
        try await first.removePairing()
        let disconnected = try await second.pairingSnapshot()
        XCTAssertFalse(disconnected.isPaired)
        XCTAssertNil(try secondStore.peer())
        XCTAssertNil(try credentials.load()?.pairing)
        // Vault shares this iPad's SQLite store with Music but still has its
        // own live session: the missing row must revoke that session too.
        do { _ = try await sharedVault.macStorage(); XCTFail("Vault retained access after shared disconnect") } catch { }
        let vaultStatus = await sharedVault.connectionStatus()
        XCTAssertEqual(vaultStatus, .notPaired)
        await first.stop(); await second.stop(); await sharedVault.stop(); await outsider.stop()
    }

    func testCredentialsArrivingWhileAppIsOpenRestoreWithoutResettingLocalCursors() async throws {
        let credentials = MemoryMacCredentials()
        let secondStore = try VaultFolderStore(rootURL: root.appendingPathComponent("Second"))
        let second = try LunaMacConnection.makeRuntime(client: .vault, store: secondStore, credentials: credentials)
        let original = try await second.pairingSnapshot()
        XCTAssertFalse(original.isPaired)
        let source = root.appendingPathComponent("SourceIdentity")
        let transport = LunaVaultGoTransport(configuration: .init(stateDirectory: source))
        let sharedID = try transport.identity()
        let peer = VaultPeerRecord(deviceID: try DeviceID(bytes: Data(repeating: 44, count: 32)), name: "My Mac",
            manualAddresses: [.tcp(host: "127.0.0.1", port: 49200)], folderID: "vault", folderLabel: "Vault", lastConnectedAt: Date())
        let identity = LunaMacIdentityStore(root: root, credentials: credentials)
        try identity.publish(peer: peer, identityDirectory: source, expectedID: sharedID)
        let restored = try await second.pairingSnapshot()
        XCTAssertTrue(restored.isPaired)
        XCTAssertNotEqual(original.localDeviceID, restored.localDeviceID)
        XCTAssertEqual(restored.localDeviceID, sharedID.description)
        var local = try XCTUnwrap(secondStore.peer())
        local.theirIndexID = 123; local.theirMaxSequence = 99; local.ourIndexID = 456
        try secondStore.savePeer(local)
        try identity.publish(peer: peer, identityDirectory: source, expectedID: sharedID)
        _ = try await second.pairingSnapshot()
        XCTAssertEqual(try secondStore.peer()?.theirIndexID, 123)
        XCTAssertEqual(try secondStore.peer()?.theirMaxSequence, 99)
        XCTAssertEqual(try secondStore.peer()?.ourIndexID, 456)
        await second.stop()
    }

    func testOnlyVerifiedPairingsCanBePublishedAndCloudIdentityCannotBeOverwritten() throws {
        let credentials = MemoryMacCredentials()
        let identity = LunaMacIdentityStore(root: root, credentials: credentials)
        let source = root.appendingPathComponent("Identity")
        let transport = LunaVaultGoTransport(configuration: .init(stateDirectory: source))
        let id = try transport.identity()
        var peer = VaultPeerRecord(deviceID: try DeviceID(bytes: Data(repeating: 3, count: 32)), name: "Mac")
        XCTAssertThrowsError(try identity.publish(peer: peer, identityDirectory: source, expectedID: id))
        XCTAssertNil(try credentials.load())
        peer.lastConnectedAt = Date()
        try identity.publish(peer: peer, identityDirectory: source, expectedID: id)
        let outsider = root.appendingPathComponent("OtherIdentity")
        let other = LunaVaultGoTransport(configuration: .init(stateDirectory: outsider))
        XCTAssertThrowsError(try identity.publish(peer: peer, identityDirectory: outsider, expectedID: other.identity()))
        XCTAssertEqual(try identity.restore()?.1.identity(), id)
    }

    func testStartupRequiresApprovalValidatesVersionAndCannotResumeAfterRevocation() async throws {
        let clients = ClientStartupRecorder()
        let mac = try DeviceID(bytes: Data(repeating: 7, count: 32))
        let phone = try DeviceID(bytes: Data(repeating: 8, count: 32))
        let index = try CompanionIndex(databaseURL: root.appendingPathComponent("startup.sqlite"))
        let delegate = CompanionBEPDelegate(rootURL: root, index: index, localDevice: mac,
            folderID: "vault", clientStarted: { clients.record($0) })
        let streams = PipeByteStream.pair()
        defer { streams.0.close(); streams.1.close() }
        let connection = BEPConnection(stream: streams.0, peerDevice: phone,
            localHello: BEPHello(deviceName: "Mac", clientName: "Luna Mac", clientVersion: "1"), delegate: delegate)
        let startup = try JSONEncoder().encode(LunaMacClientStartup(client: .vault))
        let request = BEPRequest(id: 1, folder: LunaMacClientStartup.folder,
            name: startup.base64EncodedString(), offset: 0, size: 0, hash: Data())
        if case .success = await delegate.connection(connection, serve: request) { XCTFail("Startup before approval") }
        XCTAssertTrue(clients.clients.isEmpty)
        delegate.startServing(connection)
        let unknown = BEPRequest(id: 2, folder: LunaMacClientStartup.folder,
            name: Data(#"{"version":2,"client":"code"}"#.utf8).base64EncodedString(), offset: 0, size: 0, hash: Data())
        if case .success = await delegate.connection(connection, serve: unknown) { XCTFail("Accepted unsupported protocol") }
        XCTAssertTrue(clients.clients.isEmpty)
        if case .failure = await delegate.connection(connection, serve: request) { XCTFail("Approved startup failed") }
        XCTAssertEqual(clients.clients, [.vault])
        delegate.revoke()
        delegate.startServing(connection)
        if case .success = await delegate.connection(connection, serve: request) { XCTFail("Revoked delegate reauthorized") }
    }

    func testAccountGateRequiresExplicitResetAndRejectsStaleApproval() throws {
        let first = try DeviceID(bytes: Data(repeating: 1, count: 32))
        let second = try DeviceID(bytes: Data(repeating: 2, count: 32))
        let gate = CompanionAccountGate()
        XCTAssertFalse(gate.allows(first, pairingOpen: false))
        let generation = gate.generation
        XCTAssertTrue(gate.approve(first, generation: generation))
        XCTAssertTrue(gate.allows(first, pairingOpen: false))
        XCTAssertFalse(gate.allows(second, pairingOpen: true))
        XCTAssertFalse(gate.approve(second, generation: generation))
        gate.reset()
        XCTAssertFalse(gate.approve(first, generation: generation))
        XCTAssertTrue(gate.approve(second, generation: gate.generation))
    }

    @MainActor func testRestoredPairingOpensVaultFilesAndOffersContinueInMusic() async throws {
        let credentials = MemoryMacCredentials()
        let source = root.appendingPathComponent("Identity")
        let transport = LunaVaultGoTransport(configuration: .init(stateDirectory: source))
        let peer = VaultPeerRecord(deviceID: try DeviceID(bytes: Data(repeating: 4, count: 32)), name: "Studio Mac",
            folderID: "vault", folderLabel: "Vault", lastConnectedAt: Date())
        try LunaMacIdentityStore(root: root, credentials: credentials).publish(peer: peer, identityDirectory: source, expectedID: transport.identity())
        for client in LunaMacClient.allCases {
            let store = try VaultFolderStore(rootURL: root.appendingPathComponent(client.rawValue))
            let runtime = try LunaMacConnection.makeRuntime(client: client, store: store, credentials: credentials)
            let domain = "UnifiedMacUITests." + UUID().uuidString
            let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
            defer { defaults.removePersistentDomain(forName: domain) }
            let content = UIViewController()
            let launch = LunaMacLaunchViewController(runtime: runtime, client: client, content: content, defaults: defaults)
            launch.loadViewIfNeeded()
            let navigation = try XCTUnwrap(launch.children.first as? UINavigationController)
            let connection = try XCTUnwrap(navigation.topViewController as? LunaMacConnectionViewController)
            connection.loadViewIfNeeded(); connection.beginAppearanceTransition(true, animated: false); connection.endAppearanceTransition()
            if client == .vault {
                for _ in 0..<100 where !launch.isShowingContent { try await Task.sleep(for: .milliseconds(10)) }
                XCTAssertTrue(defaults.bool(forKey: "LunaMac.Setup.vault"))
            } else {
                for _ in 0..<100 where connection.tableView.numberOfSections == 0 { try await Task.sleep(for: .milliseconds(10)) }
                XCTAssertEqual(connection.tableView.numberOfSections, 3)
                XCTAssertTrue(allLabels(connection.tableView.tableHeaderView).contains("Already connected"))
                connection.onContinue?()
            }
            XCTAssertTrue(launch.children.first === content)
            await runtime.stop()
        }
    }
    @MainActor private func allLabels(_ view: UIView?) -> [String] {
        guard let view else { return [] }
        return (view as? UILabel).flatMap(\.text).map { [$0] } ?? view.subviews.flatMap { allLabels($0) }
    }
}

private actor TransferProgressRecorder {
    var values: [VaultTransferProgress] = []
    func record(_ value: VaultTransferProgress) { values.append(value) }
}

private actor MacRangeProbe {
    var active = 0
    var peak = 0
    var firstCompleted = false
    var refilledBeforeFirst = false
    var stats = 0
    let changeVersion: Bool
    init(changeVersion: Bool = false) { self.changeVersion = changeVersion }
    func request(_ request: VaultMacBrowseRequest) async throws -> VaultMacBrowseResponse {
        if request.operation == .stat {
            stats += 1
            return VaultMacBrowseResponse(entries: [VaultMacBrowseEntry(path: "/test.bin", name: "test.bin",
                isDirectory: false, size: Int64(12 * VaultMacBrowseProtocol.chunkSize), modifiedAt: .distantPast,
                version: changeVersion && stats > 1 ? "changed" : "v1")])
        }
        let index = Int(request.offset) / VaultMacBrowseProtocol.chunkSize
        active += 1; peak = max(active, peak)
        defer { active -= 1 }
        if index >= VaultMacFileTransfer.maximumOutstandingRequests && !firstCompleted { refilledBeforeFirst = true }
        try await Task.sleep(for: .milliseconds(index == 0 ? 150 : 5))
        if index == 0 { firstCompleted = true }
        return VaultMacBrowseResponse(data: Data(repeating: UInt8(index), count: request.length))
    }
}
