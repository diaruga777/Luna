#if os(macOS)
import Darwin
import Foundation
import CryptoKit
import LunaVaultBEP

/// Job-relative operations never follow symlinks, including intermediate
/// directories. The script itself runs with the user's ordinary Mac access.
public final class CompanionCommandFiles: @unchecked Sendable {
    let url: URL
    private let fd: Int32

    public init(_ url: URL) throws {
        self.url = url
        fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Self.ioError() }
    }

    deinit { close(fd) }

    public func parent(of path: String, create: Bool = false, _ body: (Int32, String) throws -> Void) throws {
        let parts = try VaultMacCommand.components(path)
        var current = fd
        defer { if current != fd { close(current) } }
        for name in parts.dropLast() {
            if create, mkdirat(current, name, 0o700) != 0 && errno != EEXIST { throw Self.ioError() }
            let next = openat(current, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { throw Self.ioError() }
            if current != fd { close(current) }
            current = next
        }
        try body(current, parts[parts.count - 1])
    }

    public func openFile(_ path: String, flags: Int32 = O_RDONLY, createParent: Bool = false) throws -> FileHandle {
        var result: FileHandle?
        try parent(of: path, create: createParent) { parent, leaf in
            let file = openat(parent, leaf, flags | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, mode_t(0o600))
            guard file >= 0 else { throw Self.ioError() }
            do { _ = try Self.info(file); result = FileHandle(fileDescriptor: file, closeOnDealloc: true) }
            catch { close(file); throw error }
        }
        return result!
    }

    public func publish(_ partial: String, as path: String) throws {
        try parent(of: partial) { origin, name in
            try parent(of: path, create: true) { destination, leaf in
                guard renameatx_np(origin, name, destination, leaf, UInt32(RENAME_EXCL)) == 0 else { throw Self.ioError() }
            }
        }
    }

    public func remove(_ path: String) {
        try? parent(of: path) { origin, name in _ = unlinkat(origin, name, 0) }
    }

    static func absoluteFile(_ url: URL) throws -> FileHandle {
        // Open final-line files by descriptor and verify the actual opened
        // object. Intermediate aliases in user-owned Mac paths are normal.
        let file = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard file >= 0 else { throw ioError() }
        do { _ = try info(file); return FileHandle(fileDescriptor: file, closeOnDealloc: true) }
        catch { close(file); throw error }
    }

    public static func stamp(_ info: stat) -> String {
        let birth = info.st_birthtimespec
        let changed = info.st_mtimespec
        return "\(info.st_dev):\(info.st_ino):\(birth.tv_sec):\(birth.tv_nsec):\(changed.tv_sec):\(changed.tv_nsec):\(info.st_size)"
    }

    public static func info(_ descriptor: Int32) throws -> stat {
        var value = stat()
        guard fstat(descriptor, &value) == 0, value.st_mode & S_IFMT == S_IFREG else {
            throw VaultMacCommand.Failure("The command path isn’t a regular file.")
        }
        return value
    }

    public static func digest(_ file: FileHandle, limit: Int64 = VaultMacCommand.fileLimit,
                              writing destination: FileHandle? = nil) throws -> (Int64, Data) {
        var hasher = SHA256()
        var size: Int64 = 0
        try file.seek(toOffset: 0)
        while let block = try file.read(upToCount: 1 << 20), !block.isEmpty {
            try Task.checkCancellation()
            size += Int64(block.count)
            guard size <= limit else { throw VaultMacCommand.Failure("An output exceeded the available job storage.") }
            try destination?.write(contentsOf: block)
            hasher.update(data: block)
        }
        return (size, Data(hasher.finalize()))
    }

    public static func ioError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
#endif
