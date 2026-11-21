import Foundation
import LunaVaultBEP

/// An in-process peer for Vault's review demo. It has no listener, discovery,
/// credentials, or access to the phone's real Vault.
public actor VaultDemoMac: VaultPeerDialing {
    public nonisolated let phoneRoot: URL
    public nonisolated let macID: DeviceID
    public nonisolated let phoneID: DeviceID

    public static let address = VaultPeerAddress.tcp(host: "demo.invalid", port: 22000)
    public static let folderID = "vault"
    public static let name = "Demo Mac"
    public static let welcomeFile = "Welcome.txt"
    private static let lorem = Data("""
        Lorem ipsum dolor sit amet, consectetur adipiscing elit. Sed do eiusmod tempor incididunt ut labore et dolore magna aliqua.

        Ut enim ad minim veniam, quis nostrud exercitation ullamco laboris nisi ut aliquip ex ea commodo consequat.
        """.utf8)
    private let vault: URL
    private let index: CompanionIndex
    private let commands = DemoCommands()
    private var active: (stream: PipeByteStream, delegate: Session)?

    public init(temporaryDirectory: URL) throws {
        let root = temporaryDirectory.appendingPathComponent("VaultDemo-\(UUID())", isDirectory: true)
        let vault = root.appendingPathComponent("Mac/Vault", isDirectory: true)
        macID = try DeviceID(bytes: SHA256Digest.hash(Data(UUID().uuidString.utf8)))
        phoneID = try DeviceID(bytes: SHA256Digest.hash(Data(UUID().uuidString.utf8)))
        self.vault = vault
        phoneRoot = root.appendingPathComponent("iPhone", isDirectory: true)
        do {
            for name in [Self.welcomeFile, "Projects/Field Notes.txt", "Projects/Reading List.txt", "Reference/Research.txt"] {
                let file = vault.appendingPathComponent(name)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Self.lorem.write(to: file)
            }
            let index = try CompanionIndex(databaseURL: root.appendingPathComponent("Mac/index.sqlite"))
            try index.replace(with: CompanionFolderScanner(rootURL: vault, deviceShortID: macID.shortID).scan())
            self.index = index
        } catch {
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }

    deinit {
        active?.delegate.files.revoke()
        active?.stream.close()
    }

    public func dial(_ address: VaultPeerAddress, expecting expected: DeviceID) async throws -> any BEPByteStream {
        guard address == Self.address, expected == macID else { throw VaultTransportError.notSupported }
        active?.delegate.files.revoke()
        active?.stream.close()
        let (phone, mac) = PipeByteStream.pair()
        let files = CompanionBEPDelegate(rootURL: vault, index: index, localDevice: expected, folderID: Self.folderID)
        let delegate = Session(files: files, commands: commands)
        active = (mac, delegate)
        let connection = BEPConnection(stream: mac, peerDevice: phoneID,
            localHello: BEPHello(deviceName: Self.name, clientName: "Luna Mac", clientVersion: "1"), delegate: delegate)
        let config = BEPClusterConfig(folders: [BEPFolder(id: Self.folderID, label: "Vault",
            devices: [BEPDevice(id: expected, name: Self.name), BEPDevice(id: phoneID, name: "Luna Vault")])])
        Task { [index] in
            do {
                try await connection.start()
                try await connection.send(clusterConfig: config)
                let records = try index.all()
                files.startServing(connection)
                try await connection.send(index: BEPIndex(folder: Self.folderID, files: records,
                    lastSequence: records.map(\.sequence).max() ?? 0, isUpdate: false))
            } catch { await connection.close(reason: "Demo connection closed") }
        }
        return phone
    }

    private final class Session: BEPConnectionDelegate {
        let files: CompanionBEPDelegate
        let commands: DemoCommands

        init(files: CompanionBEPDelegate, commands: DemoCommands) {
            self.files = files
            self.commands = commands
        }

        func connection(_ connection: BEPConnection, didReceive clusterConfig: BEPClusterConfig) async {}
        func connection(_ connection: BEPConnection, didReceive index: BEPIndex) async {
            await files.connection(connection, didReceive: index)
        }
        func connection(_ connection: BEPConnection, didCloseWith error: Error?) async {
            await files.connection(connection, didCloseWith: error)
        }

        func connection(_ connection: BEPConnection, serve request: BEPRequest) async -> Result<Data, BEPErrorCode> {
            do {
                switch request.folder {
                case VaultDemoMac.folderID, LunaMacClientStartup.folder:
                    return await files.connection(connection, serve: request)
                case VaultMacCommand.folder:
                    return .success(try await commands.respond(to: request))
                case LunaMacStorageProtocol.folder:
                    let disk = LunaMacStorageVolume(id: "demo", name: "Macintosh HD", totalBytes: 500_000_000_000,
                        freeBytes: 321_000_000_000, categories: [.files: 800_000_000, .appData: 45_000_000])
                    return .success(try JSONEncoder().encode(LunaMacStorageResponse(snapshot: .init(volumes: [disk]))))
                case VaultMacBrowseProtocol.folder:
                    return .success(try JSONEncoder().encode(Self.browse(request)))
                default:
                    return .failure(.noSuchFile)
                }
            } catch { return .failure(.invalidFile) }
        }

        // Absolute paths are virtual. Never interpret them as iPhone URLs.
        static let locations = ["Desktop", "Documents", "Downloads"].map {
            VaultMacBrowseEntry(path: "/Users/demo/\($0)", name: $0, isDirectory: true, size: 0, modifiedAt: .distantPast)
        }
        static let documents = zip(locations, ["Ideas.txt", "Sample Document.txt", "Sample Download.txt"]).map { folder, name in
            VaultMacBrowseEntry(path: folder.path + "/" + name, name: name, isDirectory: false,
                size: Int64(VaultDemoMac.lorem.count), modifiedAt: Date(), version: "1")
        }

        private static func browse(_ wire: BEPRequest) throws -> VaultMacBrowseResponse {
            let request = try VaultMacBrowseRequest(encodedName: wire.name)
            switch request.operation {
            case .locations:
                return .init(entries: locations)
            case .list:
                guard locations.contains(where: { $0.path == request.path }), request.offset >= 0 else { break }
                return .init(entries: request.offset == 0 ? documents.filter {
                    ($0.path as NSString).deletingLastPathComponent == request.path
                } : [])
            case .stat:
                if let file = documents.first(where: { $0.path == request.path }) { return .init(entries: [file]) }
            case .read:
                let text = VaultDemoMac.lorem
                guard documents.contains(where: { $0.path == request.path && $0.version == request.version }),
                      request.length > 0, request.length <= text.count,
                      request.offset >= 0, request.offset <= Int64(text.count - request.length) else { break }
                let start = Int(request.offset)
                return .init(data: text.subdata(in: start..<(start + request.length)))
            }
            return .init(error: "This item isn’t available on the demo Mac.")
        }
    }

    /// An allowlist of read-only replies. No operation invokes a process or
    /// forwards input to another service.
    private actor DemoCommands {
        let generation = UUID()
        let transcript = Data("Last login: Demo session\r\n\r\ndemo@demo-mac ~ % ".utf8)
        var terminalID: UUID?

        func respond(to wire: BEPRequest) throws -> Data {
            let request = try VaultMacCommand.Request(wire: wire)
            var reply = VaultMacCommand.Reply()
            reply.generation = generation
            switch request.operation {
            case .probe:
                break
            case .recent:
                reply.jobs = []
            case .paths(let prefix, let offset):
                let paths = (Session.locations + Session.documents).map(\.path).filter { $0.hasPrefix(prefix) }
                reply.paths = .init(paths: offset == 0 ? paths : [], next: nil)
            case .terminalStart(let id, _, _):
                terminalID = id
                reply.terminal = .init(id: id, ended: false)
            case .terminalAttach(let id, _), .terminalStatus(let id):
                reply.terminal = .init(id: id, ended: terminalID != id)
            case .terminalRead(let id, let offset):
                if terminalID == id, offset >= 0, offset <= transcript.count {
                    return VaultMacCommand.block(Data(transcript.dropFirst(Int(offset))))
                }
                reply.error = "This demo terminal has ended."
            default:
                reply.error = "Commands are disabled in demo mode."
            }
            return try JSONEncoder().encode(reply)
        }
    }
}
