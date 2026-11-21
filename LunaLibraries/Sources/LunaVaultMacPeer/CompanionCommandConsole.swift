#if os(macOS)
import Foundation
import LunaVaultBEP

/// Incremental UTF-8 and ECMA-48 filtering. Keep a separate decoder for each
/// pipe so a stderr byte cannot break a stdout character or escape sequence.
struct CompanionCommandText {
    private enum Escape { case normal, escape, sequence, controlString, stringEscape, intermediate }
    private var escape = Escape.normal
    private var pending = Data()

    mutating func decode(_ chunk: Data, end: Bool = false) -> String {
        var bytes = pending
        for byte in chunk {
            switch escape {
            case .normal:
                if byte == 27 { escape = .escape }
                else if byte >= 32 && byte != 127 || byte == 9 || byte == 10 || byte == 13 { bytes.append(byte) }
            case .escape:
                switch byte {
                case 91: escape = .sequence
                case 93, 80, 94, 95, 88: escape = .controlString
                case 32...47: escape = .intermediate
                default: escape = .normal
                }
            case .sequence:
                if (64...126).contains(byte) { escape = .normal }
            case .controlString:
                if byte == 7 { escape = .normal }
                else if byte == 27 { escape = .stringEscape }
            case .stringEscape: escape = byte == 92 ? .normal : .controlString
            case .intermediate:
                if byte >= 48 { escape = .normal }
            }
        }
        pending.removeAll(keepingCapacity: true)
        if !end, !bytes.isEmpty {
            var index = bytes.count - 1
            while index > 0 && bytes[index] & 0xc0 == 0x80 && bytes.count - index < 4 { index -= 1 }
            let lead = bytes[index]
            let length = (0xc2...0xdf).contains(lead) ? 2 : (0xe0...0xef).contains(lead) ? 3 : (0xf0...0xf4).contains(lead) ? 4 : 1
            if bytes.count - index < length {
                pending = Data(bytes[index...])
                bytes.removeLast(bytes.count - index)
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

final class CompanionCommandConsole: @unchecked Sendable {
    static let captureLimit: Int64 = 32 * 1024 * 1024
    private let lock = NSLock()
    private let raw: [FileHandle]
    private let transcript: FileHandle
    private let readable: FileHandle
    private var decoders = [CompanionCommandText(), CompanionCommandText()]
    private var current = Data()
    private var last = Data()
    private var carriageReturn = false
    private var captured: Int64 = 0
    private var readableSize: Int64 = 0
    private var failure: String?

    init(files: CompanionCommandFiles) throws {
        raw = try ["stdout", "stderr"].map {
            try files.openFile("logs/\($0)", flags: O_CREAT | O_EXCL | O_WRONLY, createParent: true)
        }
        transcript = try files.openFile("logs/transcript.bin", flags: O_CREAT | O_EXCL | O_WRONLY)
        readable = try files.openFile("logs/console.txt", flags: O_CREAT | O_EXCL | O_RDWR)
        // Frames are stream (0 stdout, 1 stderr), UInt32 big-endian size, raw bytes.
        try transcript.write(contentsOf: Data("LUNA-TRANSCRIPT-1\n".utf8))
    }

    func append(stream: Int, data: Data) -> Bool {
        lock.withLock {
            guard failure == nil else { return false }
            let count = Int(min(Int64(data.count), Self.captureLimit - captured))
            do {
                if count > 0 {
                    let chunk = Data(data.prefix(count))
                    try raw[stream].write(contentsOf: chunk)
                    var length = UInt32(count).bigEndian
                    let header = Data([UInt8(stream)]) + withUnsafeBytes(of: &length) { Data($0) }
                    try transcript.write(contentsOf: header + chunk)
                    captured += Int64(count)
                    let text = decoders[stream].decode(chunk)
                    try consume(text)
                }
                if count < data.count { failure = "Console capture reached 32 MB." }
            } catch { failure = "Luna Mac ran out of space or couldn’t save the console." }
            return failure == nil
        }
    }

    private func consume(_ text: String) throws {
        var lines = Data()
        for byte in text.utf8 {
            switch byte {
            case 10:
                lines.append(current); lines.append(10)
                updateLast()
                current.removeAll(keepingCapacity: true)
                carriageReturn = false
            case 13: carriageReturn = true
            default:
                if carriageReturn { current.removeAll(keepingCapacity: true); carriageReturn = false }
                // Retain a useful suffix for unusually long unbroken output.
                if current.count >= 2 * VaultMacCommand.inlineLimit, byte & 0xc0 != 0x80 {
                    let cut = current.dropFirst(VaultMacCommand.inlineLimit).prefix(while: { $0 & 0xc0 == 0x80 }).count
                    let count = VaultMacCommand.inlineLimit + cut
                    lines.append(current.prefix(count))
                    current.removeFirst(count)
                }
                current.append(byte)
            }
        }
        if !lines.isEmpty {
            try readable.seekToEnd()
            try readable.write(contentsOf: lines)
            readableSize += Int64(lines.count)
        }
    }

    private func updateLast() {
        if !String(decoding: current, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            last = current
        }
    }

    func finish() {
        lock.withLock {
            do {
                for stream in decoders.indices {
                    let tail = decoders[stream].decode(Data(), end: true)
                    try consume(tail)
                }
                if !current.isEmpty {
                    try readable.seekToEnd()
                    try readable.write(contentsOf: current)
                    readableSize += Int64(current.count)
                    updateLast()
                    current.removeAll()
                }
            } catch { failure = "Luna Mac couldn’t save the end of the console." }
            raw.forEach { try? $0.close() }
            try? transcript.close()
        }
    }

    func snapshot(_ job: inout VaultMacCommand.Snapshot) {
        lock.withLock {
            job.consoleSize = readableSize
            let offset = max(0, readableSize - Int64(VaultMacCommand.inlineLimit))
            var suffix = (try? read(offset: offset, size: VaultMacCommand.inlineLimit)) ?? Data()
            suffix.append(current)
            job.consoleTruncated = offset > 0 || suffix.count > VaultMacCommand.inlineLimit || failure != nil
            job.console = Self.utf8Suffix(suffix, maxSize: VaultMacCommand.inlineLimit)
            job.finalLine = Self.utf8Suffix(last, maxSize: VaultMacCommand.inlineLimit)
            if let failure { job.message = failure }
        }
    }

    func range(_ offset: Int64) throws -> Data {
        try lock.withLock { try read(offset: offset, size: VaultMacCommand.blockSize) }
    }

    private func read(offset: Int64, size: Int) throws -> Data {
        guard offset >= 0, offset <= readableSize else { throw VaultMacCommand.Failure("Invalid console offset.") }
        try readable.seek(toOffset: UInt64(offset))
        return try readable.read(upToCount: min(size, Int(readableSize - offset))) ?? Data()
    }

    static func utf8Suffix(_ data: Data, maxSize: Int) -> String {
        let suffix = data.suffix(maxSize).drop(while: { $0 & 0xc0 == 0x80 })
        return String(decoding: suffix, as: UTF8.self)
    }
}
#endif
