import Foundation

public struct ApplePodcastLink: Equatable, Sendable {
    public let showID: String
    public let episodeID: String?
    public let country: String?
    private let slug: String?

    public static func pastedURL(_ text: String) -> URL? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return PodcastIdentity.webURL(value.lowercased().hasPrefix("podcasts.apple.com/") ? "https://" + value : value)
    }

    public init?(_ url: URL) {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.host?.lowercased() == "podcasts.apple.com",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let path = url.pathComponents.dropFirst()
        guard let last = path.last, last.hasPrefix("id"), Self.validID(String(last.dropFirst(2))) else { return nil }
        let items = components.queryItems?.filter { $0.name == "i" } ?? []
        guard items.isEmpty || (items.count == 1 && Self.validID(items.first?.value ?? "")) else { return nil }
        showID = String(last.dropFirst(2))
        episodeID = items.first?.value
        let name = path.dropLast().last
        slug = name == "podcast" ? nil : name
        country = path.first.flatMap { $0.range(of: "^[A-Za-z]{2}$", options: .regularExpression) == nil ? nil : $0.lowercased() }
    }

    // Short links redirect to a title-bearing URL. Use it only as a search hint.
    fileprivate func episodeTerm(session: URLSession) async throws -> String? {
        if let slug { return slug.replacingOccurrences(of: "-", with: " ") }
        guard let url = Self.url(showID: showID, episodeID: episodeID) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "HEAD"
        let (_, response) = try await session.data(for: request)
        guard let target = response.url, let link = Self(target),
              link.showID == showID, link.episodeID == episodeID else { return nil }
        return link.slug?.replacingOccurrences(of: "-", with: " ")
    }

    private static func validID(_ value: String) -> Bool {
        guard let number = Int64(value), number > 0 else { return false }
        return String(number) == value
    }

    public static func url(showID: String, episodeID: String? = nil) -> URL? {
        guard validID(showID), episodeID.map(validID) ?? true else { return nil }
        return URL(string: "https://podcasts.apple.com/podcast/id" + showID + (episodeID.map { "?i=" + $0 } ?? ""))
    }
}

extension PodcastDirectoryResult {
    public func requireFeedURL(country: String) async throws -> URL {
        if let feedURL { return feedURL }
        let shows = try await PodcastDirectory().lookup([collectionID], country: country)
        guard let url = shows.first(where: { $0.collectionID == collectionID })?.feedURL else {
            throw PodcastError("This publisher does not make its RSS feed available to other podcast apps.")
        }
        return url
    }

    public var appleURL: URL? {
        ApplePodcastLink.url(showID: collectionID, episodeID: id == collectionID ? nil : id)
    }

    public func match(in episodes: [PodcastEpisode]) -> PodcastEpisode? {
        if let episodeGUID, let match = episodes.first(where: { $0.guid == episodeGUID }) { return match }
        guard let episodeURL else { return nil }
        let matches = episodes.filter { $0.mediaURL == episodeURL }
        return matches.count == 1 ? matches.first : nil
    }
}

extension PodcastDirectory {
    public func resolve(_ link: ApplePodcastLink, country: String) async throws -> PodcastDirectoryResult {
        let region = link.country ?? country
        if let id = link.episodeID {
            let rows = try await episodes(showID: link.showID, country: region)
            func matches(_ row: PodcastDirectoryResult) -> Bool { row.id == id && row.collectionID == link.showID && row.id != row.collectionID }
            if let episode = rows.first(where: matches) { return episode }
            if let term = try await link.episodeTerm(session: session),
               let episode = try await search(term, episodes: true, country: region).first(where: matches) { return episode }
            throw PodcastError("This episode isn’t available in the Apple Podcasts directory.")
        }
        guard let show = try await lookup([link.showID], country: region).first(where: { $0.collectionID == link.showID }) else {
            throw PodcastError("Couldn’t find this show in Apple Podcasts.")
        }
        return show
    }

    public func appleURL(show: PodcastShow, episode: PodcastEpisode?, country: String) async throws -> URL {
        var id = show.directoryID
        if id == nil {
            // A feed address can contain subscription credentials. Search by title only.
            let shows = try await search(show.title, country: country)
            id = shows.first { result in
                guard let feed = result.feedURL else { return false }
                return feed == show.feedURL || PodcastIdentity.show(feed) == show.id
            }?.collectionID
        }
        guard let id, let url = ApplePodcastLink.url(showID: id) else {
            throw PodcastError("Couldn’t find this show in Apple Podcasts. You can share its RSS feed instead.")
        }
        guard let episode else { return url }
        func match(_ results: [PodcastDirectoryResult]) -> URL? {
            let rows = results.filter { $0.collectionID == id && $0.id != id }
            if let exact = rows.first(where: { $0.episodeGUID == episode.guid }) { return exact.appleURL }
            let matches = rows.filter { $0.episodeURL == episode.mediaURL }
            return matches.count == 1 ? matches.first?.appleURL : nil
        }
        if let url = match(try await episodes(showID: id, country: country)) { return url }
        // Lookup is limited to the most recent 200 episodes.
        if let url = match(try await search(episode.title, episodes: true, country: country)) { return url }
        throw PodcastError("Couldn’t find this episode in Apple Podcasts.")
    }
}
