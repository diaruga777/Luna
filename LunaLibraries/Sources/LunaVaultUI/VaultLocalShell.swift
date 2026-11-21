import Darwin
import Foundation
import LunaVaultBEP

/// The app supplies the in-process interpreter. Library callers never need the
/// Go archive to build the shared Vault UI.
public struct VaultLocalShell: Sendable {
    public struct Request: Encodable, Sendable {
        public let script: String
        public let arguments: [String]
        public let environment: [String: String]
        public let workspace: String
    }

    public struct Output: Decodable, Sendable {
        public let exitCode: Int32
        public let output: String
        public let truncated: Bool
        public let timedOut: Bool
        public let error: String?
    }

    let run: @Sendable (URL, Request) async throws -> Output
    let openTerminal: @Sendable (URL) throws -> Int32

    public init(run: @escaping @Sendable (URL, Request) async throws -> Output,
                openTerminal: @escaping @Sendable (URL) throws -> Int32) {
        self.run = run
        self.openTerminal = openTerminal
    }
}

final class VaultLocalTerminal {
    private let descriptor: Int32
    private(set) var ended = false
    private(set) var controller: UUID?
    private var transcript = Data()

    init(descriptor: Int32) {
        self.descriptor = descriptor
        var enabled: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
    }

    deinit { Darwin.close(descriptor) }

    func attach(_ controller: UUID) { self.controller = controller }

    func read(offset: Int64) throws -> Data {
        guard offset >= 0, offset <= transcript.count else {
            throw VaultMacCommand.Failure("The terminal output changed.")
        }
        if !ended, offset == transcript.count {
            var buffer = [UInt8](repeating: 0, count: 16 * 1024)
            let count = recv(descriptor, &buffer, buffer.count, MSG_DONTWAIT)
            if count > 0 {
                transcript.append(contentsOf: buffer.prefix(count))
                if transcript.count >= 4 * 1024 * 1024 { close() }
            } else if count == 0 {
                ended = true
            } else if errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR {
                close()
            }
        }
        let start = Int(offset)
        return transcript.subdata(in: start..<min(transcript.count, start + VaultMacCommand.blockSize))
    }

    func write(_ data: Data, from controller: UUID, offset: Int) throws -> Int {
        guard self.controller == controller, !ended else {
            throw VaultMacCommand.Failure("Take control to use this terminal.")
        }
        let written = data.withUnsafeBytes {
            send(descriptor, $0.baseAddress?.advanced(by: offset), data.count - offset, MSG_DONTWAIT)
        }
        if written >= 0 { return written }
        if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR { return 0 }
        close()
        throw VaultMacCommand.Failure("The terminal ended.")
    }

    func close() {
        ended = true
        shutdown(descriptor, SHUT_RDWR)
    }
}
