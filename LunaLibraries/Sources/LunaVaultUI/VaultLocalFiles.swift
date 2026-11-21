import Foundation
import LunaVaultBEP

/// User documents live separately from the sync cache, indexing data, pairing
/// credentials, and command history. Only this directory is mounted in the shell.
public struct VaultLocalFiles: Sendable {
    public let root: URL
    private static let prefix = "\u{1}local/"

    init(storeRoot: URL) throws {
        let root = storeRoot.appendingPathComponent("Local Files", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        self.root = root
    }

    static func name(for reference: String) -> String? {
        guard reference.hasPrefix(prefix) else { return nil }
        return String(reference.dropFirst(prefix.count))
    }

    func location() -> VaultPresentedFile {
        .init(id: Self.prefix, name: "Local Files", path: Self.prefix,
              modifiedAt: .distantPast, isDirectory: true, isDownloaded: true)
    }

    private static let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
                                                    .contentModificationDateKey, .fileSizeKey]
    private static let textExtensions: Set<String> = ["txt", "md", "csv", "tsv", "log", "json", "html", "sh"]

    func children(of path: String) throws -> [VaultPresentedFile] {
        try FileManager.default.contentsOfDirectory(at: url(for: path), includingPropertiesForKeys: Array(Self.keys),
                                                    options: .skipsHiddenFiles).compactMap(present)
    }

    func search(_ query: String, limit: Int) throws -> [VaultPresentedFile] {
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(Self.keys),
                                                          options: .skipsHiddenFiles) else { return [] }
        var matches: [VaultPresentedFile] = []
        while let url = files.nextObject() as? URL {
            try Task.checkCancellation()
            if (try? url.resourceValues(forKeys: Self.keys).isSymbolicLink) == true {
                files.skipDescendants()
                continue
            }
            guard let file = present(url) else { continue }
            let matchesName = String(url.path.dropFirst(root.path.count + 1)).localizedCaseInsensitiveContains(query)
            if matchesName || matchesText(file, url: url, query: query) {
                matches.append(file)
                if matches.count == limit { break }
            }
        }
        return matches
    }

    private func matchesText(_ file: VaultPresentedFile, url: URL, query: String) -> Bool {
        guard !file.isDirectory, file.byteCount <= 256 * 1024,
              Self.textExtensions.contains(url.pathExtension.lowercased()),
              let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 256 * 1024),
              let text = String(data: data, encoding: .utf8) else { return false }
        return text.localizedCaseInsensitiveContains(query)
    }

    private func present(_ url: URL) -> VaultPresentedFile? {
        let name = String(url.path.dropFirst(root.path.count + 1))
        guard let values = try? url.resourceValues(forKeys: Self.keys), values.isSymbolicLink != true,
              values.isDirectory == true || values.isRegularFile == true,
              (try? VaultMacCommand.components(name)) != nil else { return nil }
        let reference = Self.prefix + name
        return VaultPresentedFile(id: reference, name: url.lastPathComponent, path: reference,
            modifiedAt: values.contentModificationDate ?? .distantPast, byteCount: Int64(values.fileSize ?? 0),
            isDirectory: values.isDirectory == true, isDownloaded: true)
    }

    func url(for name: String) throws -> URL {
        var result = root
        if name.isEmpty { return result }
        for part in try VaultMacCommand.components(name) {
            result.appendPathComponent(part)
            let values = try result.resourceValues(forKeys: [.isSymbolicLinkKey])
            guard values.isSymbolicLink != true else { throw CocoaError(.fileReadUnsupportedScheme) }
        }
        return result
    }

    public func importItem(at source: URL, named name: String) throws {
        let parts = try VaultMacCommand.components(name)
        let fileManager = FileManager.default
        let staging = root.deletingLastPathComponent().appendingPathComponent(".local-import-\(UUID())")
        defer { try? fileManager.removeItem(at: staging) }
        let type = try source.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard type.isSymbolicLink != true, type.isDirectory == true || type.isRegularFile == true else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        try fileManager.copyItem(at: source, to: staging)
        if type.isDirectory == true, let entries = fileManager.enumerator(at: staging, includingPropertiesForKeys: [.isSymbolicLinkKey]) {
            for case let item as URL in entries {
                if try item.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
                    entries.skipDescendants()
                    try fileManager.removeItem(at: item)
                }
            }
        }
        try Task.checkCancellation()
        var parent = root
        for part in parts.dropLast() {
            parent.appendPathComponent(part, isDirectory: true)
            do { try fileManager.createDirectory(at: parent, withIntermediateDirectories: false) }
            catch let error as CocoaError where error.code == .fileWriteFileExists {}
            let values = try parent.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
        }
        let base = parts[parts.count - 1] as NSString
        for index in 0..<1_000 {
            let filename = index == 0 ? base as String : base.deletingPathExtension + " \(index + 1)" +
                (base.pathExtension.isEmpty ? "" : "." + base.pathExtension)
            let destination = parent.appendingPathComponent(filename)
            do {
                try fileManager.moveItem(at: staging, to: destination)
                return
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }
}
