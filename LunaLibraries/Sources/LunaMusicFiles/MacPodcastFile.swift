import Foundation

public struct MacPodcastFile: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case downloading, ready, failed }

    public let id: String
    public let version: String
    public let title: String
    public let author: String?
    public let filename: String
    public let createdAt: Date
    public var size: Int64?
    public let duration: Double?
    public var progress: Double?
    public var state: State
    public var error: String?

    public init(id: String, version: String, title: String, author: String? = nil, filename: String,
                createdAt: Date, size: Int64? = nil, duration: Double? = nil, progress: Double? = nil,
                state: State, error: String? = nil) {
        self.id = id
        self.version = version
        self.title = title
        self.author = author
        self.filename = filename
        self.createdAt = createdAt
        self.size = size
        self.duration = duration
        self.progress = progress
        self.state = state
        self.error = error
    }
}
