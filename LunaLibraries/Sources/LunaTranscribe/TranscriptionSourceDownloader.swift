//
//  TranscriptionSourceDownloader.swift
//  LunaTranscribe
//

import Foundation
import LunaModels

/// Fetches an audio recording to a temporary local file for transcription.
public protocol TranscriptionSourceDownloading {
    func download(_ request: TranscriptionRequest, to destination: URL) async throws
}

public final class URLSessionTranscriptionDownloader: TranscriptionSourceDownloading {
    public static let maxBytes: Int64 = 2 * 1024 * 1024 * 1024

    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func download(_ request: TranscriptionRequest, to destination: URL) async throws {
        guard request.mediaKind == .audio || request.audioURL != nil else {
            throw TranscriptionError.noAudioTrack
        }
        var urlRequest = URLRequest(url: request.fetchURL)
        urlRequest.timeoutInterval = 60
        for (name, value) in request.requestHeaders {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }

        do {
            let (bytes, response) = try await session.bytes(for: urlRequest)
            defer { bytes.task.cancel() }
            if let http = response as? HTTPURLResponse {
                switch http.statusCode {
                case 200..<300: break
                case 401, 403, 410: throw TranscriptionError.sourceUnavailable
                default: throw TranscriptionError.httpStatus(http.statusCode)
                }
            }
            guard response.mimeType?.lowercased().hasPrefix("audio/") == true else {
                throw TranscriptionError.noAudioTrack
            }
            guard response.expectedContentLength <= Self.maxBytes else {
                throw TranscriptionError.tooLarge
            }

            let directory = destination.deletingLastPathComponent()
            let temporary = directory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: temporary) }
            try Data().write(to: temporary)
            let file = try FileHandle(forWritingTo: temporary)
            defer { try? file.close() }

            var buffer = Data()
            let capacity = 64 * 1024
            buffer.reserveCapacity(capacity)
            var total: Int64 = 0
            for try await byte in bytes {
                total += 1
                guard total <= Self.maxBytes else { throw TranscriptionError.tooLarge }
                buffer.append(byte)
                if buffer.count == capacity {
                    try file.write(contentsOf: buffer)
                    buffer.removeAll(keepingCapacity: true)
                }
            }
            try file.write(contentsOf: buffer)
            if FileManager.default.fileExists(atPath: destination.path) {
                _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)
            } else {
                try FileManager.default.moveItem(at: temporary, to: destination)
            }
        } catch let error as TranscriptionError {
            throw error
        } catch {
            throw TranscriptionError.transport(error.localizedDescription)
        }
    }
}
