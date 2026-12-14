import XCTest
@testable import LunaPodcastCore

final class PodcastLinkTests: XCTestCase {
    func testAppleLinks() throws {
        let link = try XCTUnwrap(ApplePodcastLink(URL(string: "https://podcasts.apple.com/au/podcast/some-more-news/id1364825229?uo=4&i=1000807031974&t=70")!))
        XCTAssertEqual(ApplePodcastLink.pastedURL("  podcasts.apple.com/podcast/id123 ")?.absoluteString, "https://podcasts.apple.com/podcast/id123")
        XCTAssertEqual(link.country, "au")
        XCTAssertEqual(link.showID, "1364825229")
        XCTAssertEqual(link.episodeID, "1000807031974")
        let episode = try XCTUnwrap(ApplePodcastLink.url(showID: link.showID, episodeID: link.episodeID))
        XCTAssertEqual(ApplePodcastLink(episode)?.episodeID, link.episodeID)
        let show = try XCTUnwrap(ApplePodcastLink.url(showID: link.showID))
        XCTAssertEqual(show.absoluteString, "https://podcasts.apple.com/podcast/id1364825229")
        XCTAssertNil(ApplePodcastLink(show)?.episodeID)
        for bad in ["podcasts.apple.com.fake/id1", "podcasts.apple.com/id1?i=", "podcasts.apple.com/id1?i=2&i=3", "podcasts.apple.com/id-1"] {
            XCTAssertNil(ApplePodcastLink(URL(string: "https://" + bad)!))
        }
    }

    func testFeedSharingRetainsOriginalAddressAcrossRedirects() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LinkResponse.self]
        let client = PodcastFeedClient(session: URLSession(configuration: configuration))
        let url = URL(string: "https://example.com/feed")!
        let response = try await client.fetch(PodcastShow(feedURL: url, title: ""))
        XCTAssertEqual(response.feed?.show.feedURL, url)
        XCTAssertEqual(response.feed?.episodes.first?.mediaURL.absoluteString, "https://cdn.example.com/audio.mp3")
    }

    func testOlderEpisodeRequiresExactShowAndEpisodeIDs() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LinkResponse.self]
        let directory = PodcastDirectory(session: URLSession(configuration: configuration))
        let link = try XCTUnwrap(ApplePodcastLink(URL(string: "https://podcasts.apple.com/podcast/older-episode/id123?i=789")!))
        let row = try await directory.resolve(link, country: "us")
        XCTAssertEqual(row.id, "789")
        XCTAssertEqual(row.collectionID, "123")
    }

    func testDirectoryEpisodeRoundTrip() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LinkResponse.self]
        let directory = PodcastDirectory(session: URLSession(configuration: configuration))
        let url = URL(string: "https://podcasts.apple.com/podcast/id123?i=456")!
        let row = try await directory.resolve(ApplePodcastLink(url)!, country: "us")
        let show = PodcastShow(feedURL: row.feedURL!, title: "News")
        let episode = PodcastEpisode(showID: show.id, guid: "stable", title: "News", publishedAt: Date(), mediaURL: URL(string: "https://example.com/new.mp3")!)
        XCTAssertEqual(row.match(in: [episode]), episode)
        let shared = try await directory.appleURL(show: show, episode: episode, country: "us")
        XCTAssertEqual(shared, url)
    }
}

private final class LinkResponse: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        if url.host == "example.com" {
            let redirected = URL(string: "https://cdn.example.com/show.xml")!
            let xml = #"<rss><channel><title>News</title><item><title>News</title><enclosure url="audio.mp3" type="audio/mpeg"/></item></channel></rss>"#
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: redirected, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(xml.utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let episode = url.query?.contains("entity=podcastEpisode") == true
        let json = url.query?.contains("term=older") == true
            ? #"{"results":[{"collectionId":999,"trackId":789},{"collectionId":123,"trackId":789,"kind":"podcast-episode"}]}"#
            : episode
            ? #"{"results":[{"collectionId":123,"trackId":456,"kind":"podcast-episode","episodeGuid":"stable","feedUrl":"https://example.com/feed"}]}"#
            : #"{"results":[{"collectionId":123,"trackId":123,"feedUrl":"https://example.com/feed"}]}"#
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
