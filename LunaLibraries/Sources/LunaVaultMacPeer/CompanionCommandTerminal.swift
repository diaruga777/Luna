#if os(macOS)
import Foundation
import LunaVaultBEP

/// Keep the complete PTY stream so a cold client can replay terminal state.
/// Ending at the byte limit avoids replaying from the middle of an escape.
final class CompanionCommandTerminal: @unchecked Sendable {
    static let replayLimit = 8 * 1024 * 1024
    let id: UUID
    let process: CompanionCommandProcess
    let created = ContinuousClock.now
    private let lock = NSLock()
    private var data = Data()
    private var ended = false

    init(id: UUID, cols: Int, rows: Int) throws {
        self.id = id
        process = try .shell(cols: cols, rows: rows)
    }

    func run() async {
        _ = await process.drain { [self] _, chunk in
            lock.withLock {
                guard data.count + chunk.count <= Self.replayLimit else { return false }
                data.append(chunk)
                return true
            }
        }
        lock.withLock { ended = true }
    }

    func descriptor() -> VaultMacCommand.Terminal {
        lock.withLock { .init(id: id, ended: ended, message: process.waitingHint) }
    }

    func read(offset: Int64) throws -> Data {
        try lock.withLock {
            guard offset >= 0, offset <= data.count else { throw VaultMacCommand.Failure("The terminal session has ended.") }
            return data.dropFirst(Int(offset)).prefix(VaultMacCommand.blockSize)
        }
    }
}
#endif
