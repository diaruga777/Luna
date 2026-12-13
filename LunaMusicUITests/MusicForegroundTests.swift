import XCTest

final class MusicForegroundTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "com.hsanabria.luna.music")
        app.launchArguments = ["-LunaMusic.browsingPodcasts", "NO", "-LunaMusic.activeMedia", "music", "-LunaMac.Setup.music", "YES"]
        app.launch()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if springboard.alerts.firstMatch.waitForExistence(timeout: 2) {
            let alert = springboard.alerts.firstMatch
            if alert.buttons["Allow"].exists { alert.buttons["Allow"].tap() }
            else if alert.buttons["OK"].exists { alert.buttons["OK"].tap() }
        }
    }

    private func dismissRootSearch() {
        let close = app.buttons["Close Search"]
        if close.exists { close.tap() }
    }

    private func episodeRow(_ title: String) -> XCUIElement {
        app.cells.containing(.any, identifier: title).firstMatch
    }

    private func allowPodcastNotificationsIfPrompted() {
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = system.alerts.buttons["Allow"]
        if allow.waitForExistence(timeout: 3) { allow.tap() }
    }

    private func setPodcastQueueVisible(_ visible: Bool) {
        let button = app.buttons["podcasts.playback.queueButton"]
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        let value = visible ? "Shown" : "Hidden"
        if button.value as? String != value {
            button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        XCTAssertEqual(button.value as? String, value)
    }

    private var upcomingEpisodes: XCUIElementQuery {
        app.tables["Upcoming Episodes"].cells
    }

    private func queuedEpisode(_ title: String) -> XCUIElement {
        upcomingEpisodes.matching(NSPredicate(format: "label BEGINSWITH %@", title + ", ")).firstMatch
    }

    func testReaderRowOpensTextSavesAndWarmAndColdReaderLinks() {
        let podcasts = app.buttons["media.library.podcasts"]
        XCTAssertTrue(podcasts.waitForExistence(timeout: 5)); podcasts.tap()
        let reader = app.staticTexts["Luna Reader"]
        XCTAssertTrue(reader.waitForExistence(timeout: 5), "Install Luna Reader on this simulator before this integration check")
        reader.tap()
        XCTAssertTrue(app.searchFields["podcasts.reader.search"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["Luna Reader"].exists)
        let browser = XCTAttachment(screenshot: app.screenshot()); browser.name = "Luna Reader text saves"; browser.lifetime = .keepAlways; add(browser)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.staticTexts["Luna Reader"].waitForExistence(timeout: 5))
        let root = XCTAttachment(screenshot: app.screenshot()); root.name = "Podcasts with Reader icon"; root.lifetime = .keepAlways; add(root)
        app.open(URL(string: "lunamusic://reader")!)
        XCTAssertTrue(app.searchFields["podcasts.reader.search"].waitForExistence(timeout: 5))
        app.terminate()
        app.open(URL(string: "lunamusic://reader")!)
        XCTAssertTrue(app.searchFields["podcasts.reader.search"].waitForExistence(timeout: 5))
    }

    func testSavedItemLinkCreatesReadoutAndShowsItInPodcastQueue() throws {
        app.open(URL(string: "lunamusic://reader")!)
        let cells = app.cells.matching(NSPredicate(format: "identifier BEGINSWITH %@", "podcasts.reader.save."))
        guard cells.firstMatch.waitForExistence(timeout: 5) else { throw XCTSkip("Save text in Luna Reader before this cross-app integration check.") }
        let cell = cells.firstMatch
        let saveID = String(cell.identifier.dropFirst("podcasts.reader.save.".count))
        XCTAssertNotNil(UUID(uuidString: saveID))
        let title = cell.staticTexts.element(boundBy: 0).label
        app.open(URL(string: "lunamusic://reader?save=\(saveID)")!)
        XCTAssertTrue(app.staticTexts["In Podcast Queue"].waitForExistence(timeout: 90))
        let screenshot = XCTAttachment(screenshot: app.screenshot()); screenshot.name = "Reader save added to queue"; screenshot.lifetime = .keepAlways; add(screenshot)
        app.navigationBars.buttons["Podcast Queue"].tap()
        XCTAssertTrue(app.staticTexts[title].firstMatch.waitForExistence(timeout: 5))
    }

    func testPodcastsNavigationAndPlaybackSettings() {
        dismissRootSearch()
        let podcasts = app.buttons["media.library.podcasts"]
        XCTAssertTrue(podcasts.waitForExistence(timeout: 5)); podcasts.tap()
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        let sections = app.segmentedControls["podcasts.sections"]
        XCTAssertFalse(sections.exists)
        XCTAssertTrue(app.staticTexts["Latest Episodes"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Saved"].exists)
        XCTAssertTrue(app.staticTexts["Downloaded"].exists)
        XCTAssertTrue(app.searchFields["podcasts.search"].waitForExistence(timeout: 5))
        let more = app.buttons["Podcast Options"]
        XCTAssertTrue(more.waitForExistence(timeout: 5)); more.tap()
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.staticTexts["Skip Back"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["15 seconds"].exists)
        XCTAssertTrue(app.staticTexts["30 seconds"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot()); screenshot.name = "Podcast playback settings"; screenshot.lifetime = .keepAlways; add(screenshot)
        revealMacConnection(beside: "Playback")
        app.navigationBars.buttons.element(boundBy: 0).tap()
    }

    func testPodcastFollowNotificationBellAndSavedPreference() throws {
        guard let base = ProcessInfo.processInfo.environment["LUNA_PODCAST_FIXTURE_URL"] else { throw XCTSkip("Run with the local podcast fixture server.") }
        let url = base + "?notification-bell=" + UUID().uuidString
        func openFeed() {
            dismissRootSearch()
            app.buttons["media.library.podcasts"].tap()
            app.buttons["Podcast Options"].tap()
            app.buttons["Follow a Show by URL"].tap()
            let field = app.alerts.textFields.firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 3)); field.tap(); field.typeText(url)
            app.alerts.buttons["Follow"].tap()
            let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            if springboard.alerts.firstMatch.waitForExistence(timeout: 3), springboard.alerts.buttons["Allow"].exists {
                springboard.alerts.buttons["Allow"].tap()
            }
            XCTAssertTrue(app.navigationBars.buttons["Following"].waitForExistence(timeout: 10))
        }
        openFeed()
        let bell = app.buttons["podcast.notifications"]
        XCTAssertTrue(bell.waitForExistence(timeout: 5))
        XCTAssertEqual(bell.value as? String, "On")
        bell.tap()
        expectation(for: NSPredicate(format: "value == 'Off'"), evaluatedWith: bell)
        waitForExpectations(timeout: 5)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Followed podcast notification bell muted"; screenshot.lifetime = .keepAlways; add(screenshot)
        app.terminate(); app.launch()
        openFeed()
        XCTAssertEqual(bell.value as? String, "Off", "Mute must survive relaunch and refollow by URL")
        bell.tap()
        expectation(for: NSPredicate(format: "value == 'On'"), evaluatedWith: bell)
        waitForExpectations(timeout: 5)
        app.navigationBars.buttons["Following"].tap()
        XCTAssertTrue(app.navigationBars.buttons["Follow"].waitForExistence(timeout: 5))
        XCTAssertFalse(bell.exists, "Bell only belongs to followed shows")
    }

    @MainActor func testNotificationAddToQueueKeepsCurrentPodcastPlaying() async throws {
        guard let base = ProcessInfo.processInfo.environment["LUNA_PODCAST_FIXTURE_URL"],
              let server = URL(string: base)?.deletingLastPathComponent() else {
            throw XCTSkip("Run with the local podcast fixture server.")
        }
        let fixtureID = UUID().uuidString
        let newTitle = "New Episode " + fixtureID.prefix(8)
        let queuedTitle = "Queued " + fixtureID.prefix(8)
        let feed = server.appendingPathComponent("notification-feed.xml").absoluteString + "?" + fixtureID
        let publish = try XCTUnwrap(URL(string: server.appendingPathComponent("publish-notification-fixture").absoluteString + "?" + fixtureID))
        dismissRootSearch()
        app.buttons["media.library.podcasts"].tap()
        app.buttons["Podcast Options"].tap()
        app.buttons["Follow a Show by URL"].tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3)); field.tap(); field.typeText(feed)
        app.alerts.buttons["Follow"].tap()

        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if springboard.alerts.buttons["Allow"].waitForExistence(timeout: 3) {
            springboard.alerts.buttons["Allow"].tap()
        }
        let playing = app.cells.containing(.button, identifier: "Playing Now").firstMatch
        XCTAssertTrue(playing.waitForExistence(timeout: 10))
        XCTAssertTrue(playing.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Downloaded'")).firstMatch.waitForExistence(timeout: 15))
        playing.buttons["Episode Actions"].tap(); app.collectionViews.buttons["Play"].tap()
        XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 5))
        app.buttons["Open Now Playing"].tap()
        let queueButton = app.buttons["podcasts.playback.queueButton"]
        if queueButton.value as? String == "Hidden" { queueButton.tap() }
        let clear = app.buttons["Clear Queue"]
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        if clear.isEnabled { clear.tap() }
        app.buttons["Close Now Playing"].tap()

        let queued = app.cells.containing(.button, identifier: queuedTitle).firstMatch
        queued.buttons["Episode Actions"].tap(); app.buttons["Add to Queue"].tap()
        let (_, response) = try await URLSession.shared.data(from: publish)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)

        let table = app.tables.firstMatch
        table.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15))
            .press(forDuration: 0.1, thenDragTo: table.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)))
        XCTAssertTrue(app.buttons[newTitle].waitForExistence(timeout: 10))
        let banner = springboard.staticTexts[newTitle].firstMatch
        if banner.waitForExistence(timeout: 2) {
            let start = banner.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 120)))
        } else {
            // The banner can disappear before XCTest observes it. Its action
            // is also available from the delivered notification.
            let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.005))
            let middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.55))
            top.press(forDuration: 0.05, thenDragTo: middle)
            let notification = springboard.descendants(matching: .any)
                .matching(NSPredicate(format: "label CONTAINS %@", newTitle)).firstMatch
            XCTAssertTrue(notification.waitForExistence(timeout: 5), springboard.debugDescription)
            notification.press(forDuration: 1)
        }
        let action = springboard.buttons["Add to Queue"]
        XCTAssertTrue(action.waitForExistence(timeout: 5), springboard.debugDescription)
        action.tap()
        XCTAssertNotEqual(app.state, .notRunning)
        app.activate()

        app.buttons["Open Now Playing"].tap()
        XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Playing Now"].exists)
        let elapsed = app.staticTexts["podcasts.playback.elapsed"]
        let elapsedAfterTap = elapsed.label
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label != %@", elapsedAfterTap), object: elapsed)], timeout: 5)
        if queueButton.value as? String == "Hidden" { queueButton.tap() }
        XCTAssertTrue(queuedEpisode(newTitle).waitForExistence(timeout: 5))
        XCTAssertEqual(upcomingEpisodes.count, 2)
        XCTAssertTrue(upcomingEpisodes.element(boundBy: 0).label.hasPrefix(queuedTitle + ", "))
        XCTAssertTrue(upcomingEpisodes.element(boundBy: 1).label.hasPrefix(newTitle + ", "))
    }

    func testPodcastFeedShowsProgressWhileLoading() throws {
        guard let base = ProcessInfo.processInfo.environment["LUNA_PODCAST_FIXTURE_URL"] else { throw XCTSkip("Run with the local podcast fixture server.") }
        dismissRootSearch()
        app.buttons["media.library.podcasts"].tap()
        app.buttons["Podcast Options"].tap()
        app.buttons["Follow a Show by URL"].tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3)); field.tap()
        field.typeText(base + "?loading-test=" + UUID().uuidString)
        app.alerts.buttons["Follow"].tap()
        let spinner = app.activityIndicators["podcasts.actionLoading"]
        XCTAssertTrue(spinner.waitForExistence(timeout: 1))
        let screenshot = XCTAttachment(screenshot: app.screenshot()); screenshot.name = "Podcast feed loading"; screenshot.lifetime = .keepAlways; add(screenshot)
        XCTAssertTrue(episodeRow("Fixture Episode Two").waitForExistence(timeout: 10))
        XCTAssertTrue(app.navigationBars.buttons["Following"].waitForExistence(timeout: 5))
        XCTAssertFalse(spinner.exists)
        app.navigationBars.buttons["Following"].tap()
    }

    func testLargePodcastArchiveScrollAndDeferredEpisodeMenu() throws {
        guard let base = ProcessInfo.processInfo.environment["LUNA_PODCAST_FIXTURE_URL"],
              let feed = URL(string: base)?.deletingLastPathComponent().appendingPathComponent("large-feed.xml") else {
            throw XCTSkip("Run with the local podcast fixture server.")
        }
        dismissRootSearch()
        app.buttons["media.library.podcasts"].tap()
        app.buttons["Podcast Options"].tap()
        app.buttons["Follow a Show by URL"].tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3)); field.tap()
        field.typeText(feed.absoluteString + "?archive=" + UUID().uuidString)
        app.alerts.buttons["Follow"].tap()
        allowPodcastNotificationsIfPrompted()
        XCTAssertTrue(episodeRow("Archive Episode 1999").waitForExistence(timeout: 20))
        let description = app.buttons["podcasts.description.expand"]
        XCTAssertTrue(description.waitForExistence(timeout: 5))
        XCTAssertEqual(description.label, "More")
        description.tap()
        XCTAssertEqual(description.label, "Less")
        description.tap()
        XCTAssertEqual(description.label, "More")
        let table = app.tables.firstMatch
        table.swipeUp(); table.swipeUp(); table.swipeUp()
        XCTAssertFalse(episodeRow("Archive Episode 1999").isHittable)
        // Return to a known row without asking XCTest to enumerate 2,000 cells.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02)).tap()
        let episode = episodeRow("Archive Episode 1999")
        XCTAssertTrue(episode.waitForExistence(timeout: 5))
        let showScreenshot = XCTAttachment(screenshot: app.screenshot())
        showScreenshot.name = "Large podcast archive after scrolling"; showScreenshot.lifetime = .keepAlways; add(showScreenshot)
        episode.buttons["Episode Actions"].tap()
        XCTAssertTrue(app.buttons["Episode Details"].waitForExistence(timeout: 3))
        app.buttons["Episode Details"].tap()
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 3))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Large podcast archive episode details"; screenshot.lifetime = .keepAlways; add(screenshot)
    }

    func testPodcastFeedFollowAutoDownloadAndEpisodeActions() throws {
        guard let feedURL = ProcessInfo.processInfo.environment["LUNA_PODCAST_FIXTURE_URL"] else { throw XCTSkip("Run with the local podcast fixture server.") }
        dismissRootSearch()
        app.buttons["media.library.podcasts"].tap()
        app.buttons["Podcast Options"].tap()
        app.buttons["Follow a Show by URL"].tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3)); field.tap(); field.typeText(feedURL + "?episode-actions=" + UUID().uuidString)
        app.alerts.buttons["Follow"].tap()
        allowPodcastNotificationsIfPrompted()
        XCTAssertTrue(episodeRow("Fixture Episode Two").waitForExistence(timeout: 15))
        XCTAssertTrue(app.navigationBars.buttons["Following"].exists)
        let downloaded = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Downloaded' AND label CONTAINS '0:30'")).firstMatch
        XCTAssertTrue(downloaded.waitForExistence(timeout: 20))
        let episode = episodeRow("Fixture Episode One")
        episode.buttons["Episode Actions"].tap()
        if app.buttons["Mark as Unplayed"].exists {
            app.buttons["Mark as Unplayed"].tap()
            episode.buttons["Episode Actions"].tap()
        }
        app.buttons["Mark as Played"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Played'")).firstMatch.waitForExistence(timeout: 3))
        let screenshot = XCTAttachment(screenshot: app.screenshot()); screenshot.name = "Podcast followed feed and offline episode"; screenshot.lifetime = .keepAlways; add(screenshot)
        episode.buttons["Episode Actions"].tap(); app.collectionViews.buttons["Play"].tap()
        app.buttons["Open Now Playing"].tap()
        XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 10))
        app.buttons["Pause"].tap()
        let position = app.sliders["Episode Position"]
        XCTAssertTrue(position.isHittable)
        position.adjust(toNormalizedSliderPosition: 0.5)
        let elapsed = app.staticTexts["podcasts.playback.elapsed"]
        let sought = NSPredicate(format: "label MATCHES '0:1[456]' ")
        expectation(for: sought, evaluatedWith: elapsed)
        waitForExpectations(timeout: 5)
        let pausedPosition = elapsed.label
        XCUIDevice.shared.press(.home); app.activate()
        XCTAssertTrue(app.buttons["Play"].waitForExistence(timeout: 5))
        XCTAssertEqual(elapsed.label, pausedPosition)
        app.buttons["Skip Back 15 Seconds"].tap()
        expectation(for: NSPredicate(format: "label MATCHES '0:0[01]'"), evaluatedWith: elapsed)
        waitForExpectations(timeout: 5)
        position.adjust(toNormalizedSliderPosition: 0.5)
        app.buttons["Playback Speed"].tap(); app.buttons["1.5×"].tap()
        XCTAssertEqual(app.buttons["Playback Speed"].value as? String, "1.5 times")
        app.buttons["Sleep Timer"].tap(); app.buttons["When Current Episode Ends"].tap()
        XCTAssertEqual(app.buttons["Sleep Timer"].value as? String, "When Current Episode Ends")
        app.buttons["Sleep Timer"].tap(); app.buttons["Off"].tap()
        app.buttons["Episode Actions"].tap()
        XCTAssertTrue(app.buttons["Switch to Music"].exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.3)).tap()
        setPodcastQueueVisible(true)
        let clear = app.buttons["Clear Queue"]
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        if clear.isEnabled { clear.tap() }
        XCTAssertTrue(app.staticTexts["Your Queue Is Empty"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Continue Playing"].exists)
        app.buttons["Episode Actions"].tap()
        XCTAssertTrue(app.buttons["Switch to Music"].exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.3)).tap()
        let queueScreenshot = XCTAttachment(screenshot: app.screenshot())
        queueScreenshot.name = "Podcast explicit queue and Music switch"; queueScreenshot.lifetime = .keepAlways; add(queueScreenshot)
        app.buttons["Close Now Playing"].tap()
        let next = episodeRow("Fixture Episode Two")
        next.buttons["Episode Actions"].tap()
        app.buttons["Add to Queue"].tap()
        app.buttons["Open Now Playing"].tap()
        setPodcastQueueVisible(true)
        let queued = queuedEpisode("Fixture Episode Two")
        XCTAssertTrue(queued.waitForExistence(timeout: 5))
        queued.press(forDuration: 1)
        XCTAssertTrue(app.buttons["Remove from Queue"].waitForExistence(timeout: 3))
        app.buttons["Remove from Queue"].tap()
        XCTAssertTrue(app.staticTexts["Your Queue Is Empty"].waitForExistence(timeout: 5))
        app.buttons["Close Now Playing"].tap()
        app.navigationBars.buttons["Following"].tap()
        app.navigationBars.buttons["BackButton"].tap()
        app.buttons["media.library.music"].tap()
        XCTAssertTrue(app.buttons["media.library.podcasts"].waitForExistence(timeout: 5))
    }

    func testDownloadedPodcastResumesAfterColdRelaunch() throws {
        guard let feedURL = ProcessInfo.processInfo.environment["LUNA_PODCAST_FIXTURE_URL"] else { throw XCTSkip("Run with the local podcast fixture server.") }
        dismissRootSearch()
        app.buttons["media.library.podcasts"].tap()
        app.buttons["Podcast Options"].tap()
        app.buttons["Follow a Show by URL"].tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap(); field.typeText(feedURL + "?cold-start=" + UUID().uuidString)
        app.alerts.buttons["Follow"].tap()
        allowPodcastNotificationsIfPrompted()
        XCTAssertTrue(episodeRow("Fixture Episode Two").waitForExistence(timeout: 15))
        let downloaded = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Downloaded' AND label CONTAINS '0:30'")).firstMatch
        XCTAssertTrue(downloaded.waitForExistence(timeout: 20))
        episodeRow("Fixture Episode Two").buttons["Episode Actions"].tap()
        app.collectionViews.buttons["Play"].tap()
        app.buttons["Open Now Playing"].tap()
        let elapsed = app.staticTexts["podcasts.playback.elapsed"]
        expectation(for: NSPredicate(format: "label != '0:00'"), evaluatedWith: elapsed)
        waitForExpectations(timeout: 5)
        app.buttons["Pause"].tap()
        app.sliders["Episode Position"].adjust(toNormalizedSliderPosition: 0.5)
        expectation(for: NSPredicate(format: "label MATCHES '0:1[456]'"), evaluatedWith: elapsed)
        waitForExpectations(timeout: 5)
        let pausedPosition = elapsed.label
        app.terminate()
        app.launchArguments = ["-LunaMusic.browsingPodcasts", "YES", "-LunaMusic.activeMedia", "podcasts", "-LunaMac.Setup.music", "YES"]
        app.launch()
        XCTAssertTrue(app.buttons["Open Now Playing"].waitForExistence(timeout: 5))
        app.buttons["Open Now Playing"].tap()
        XCTAssertEqual(elapsed.label, pausedPosition)
        XCTAssertTrue(app.buttons["Play"].exists)
        app.buttons["Play"].tap()
        expectation(for: NSPredicate(format: "label != %@", pausedPosition), evaluatedWith: elapsed)
        waitForExpectations(timeout: 3)
        XCTAssertNotEqual(app.buttons["Pause"].value as? String, "Loading Audio")
        app.buttons["Pause"].tap()
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Downloaded podcast resumed after cold launch"; screenshot.lifetime = .keepAlways; add(screenshot)
    }

    func testRootSearchAndFirstRowStayInPlaceWhenFocusChanges() {
        for (fieldID, firstRow, optionsLabel) in [
            ("music.library.search", "Playlists", "Music Options"),
            ("podcasts.search", "Home", "Podcast Options")
        ] {
            let search = app.searchFields[fieldID]
            let row = app.staticTexts[firstRow]
            let close = app.buttons["Close Search"]
            let options = app.buttons[optionsLabel]
            XCTAssertTrue(close.waitForExistence(timeout: 5))
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
            XCTAssertTrue(row.isHittable)
            let searchFrame = search.frame
            let rowFrame = row.frame
            let buttonFrame = close.frame
            XCTAssertLessThan(searchFrame.maxX, buttonFrame.minX)

            close.tap()
            XCTAssertTrue(options.waitForExistence(timeout: 5))
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
            XCTAssertEqual(search.frame, searchFrame)
            XCTAssertEqual(row.frame, rowFrame)
            XCTAssertEqual(options.frame, buttonFrame)

            search.tap()
            XCTAssertTrue(close.waitForExistence(timeout: 5))
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
            XCTAssertEqual(search.frame, searchFrame)
            XCTAssertEqual(row.frame, rowFrame)
            XCTAssertEqual(close.frame, buttonFrame)

            if fieldID == "music.library.search" {
                app.buttons["media.library.podcasts"].tap()
            } else {
                app.typeText("Example")
                let scope = app.segmentedControls["podcasts.search.scope"]
                XCTAssertTrue(scope.exists)
                let scopeFrame = scope.frame
                app.keyboards.buttons["Search"].tap()
                XCTAssertTrue(options.waitForExistence(timeout: 5))
                XCTAssertEqual(search.value as? String, "Example")
                XCTAssertEqual(scope.frame, scopeFrame)
                search.tap()
                XCTAssertTrue(close.waitForExistence(timeout: 5))
                close.tap()
                XCTAssertTrue(row.waitForExistence(timeout: 5))
                XCTAssertFalse(app.segmentedControls["podcasts.search.scope"].exists)
            }
        }
    }

    func testRootOptionsAndDownloadedFilters() {
        dismissRootSearch()
        XCTAssertTrue(app.buttons["media.library.podcasts"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Downloaded"].exists)
        XCTAssertFalse(app.tabBars.firstMatch.exists)
        app.buttons["Music Options"].tap()
        app.buttons["Downloaded"].tap()
        for category in ["Playlists", "Artists", "Albums", "Songs"] {
            app.staticTexts[category].tap()
            XCTAssertTrue(app.navigationBars[category].waitForExistence(timeout: 5))
            app.navigationBars.buttons["Music Filters and Sort"].tap()
            let downloaded = app.buttons["Downloaded"]
            XCTAssertTrue(downloaded.isSelected, "\(category) should inherit the library filter")
            downloaded.tap()
            XCTAssertFalse(app.staticTexts["No Downloaded Music"].exists)
            app.navigationBars.buttons["Library"].tap()
        }
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Music player switch and Downloaded filter"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testPodcastBrowsingSurvivesForegroundAndSearchLinkReturnsToMusic() {
        relaunchIntoPodcasts()
        let sections = app.segmentedControls["podcasts.sections"]
        XCTAssertFalse(sections.exists)
        XCTAssertTrue(app.staticTexts["Latest Episodes"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Saved"].exists)
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.staticTexts["Latest Episodes"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Saved"].exists)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.open(URL(string: "lunamusic://search")!)
        XCTAssertTrue(app.searchFields["music.library.search"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(sections.exists)
    }

    func testLibrarySwitchTransfersSearchFocusAndKeepsSwitchersCircular() {
        let musicSearch = app.searchFields["music.library.search"]
        XCTAssertTrue(musicSearch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        musicSearch.typeText("NoSuchSongLuna")
        let podcasts = app.buttons["media.library.podcasts"]
        XCTAssertEqual(podcasts.frame.width, podcasts.frame.height, accuracy: 1)
        podcasts.tap()
        let podcastSearch = app.searchFields["podcasts.search"]
        XCTAssertTrue(podcastSearch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        // Type without tapping search again: keyboard visibility alone does not
        // prove the destination field became first responder.
        XCTAssertEqual(podcastSearch.value as? String, "NoSuchSongLuna")
        app.typeText("Podcast")
        XCTAssertEqual(podcastSearch.value as? String, "NoSuchSongLunaPodcast")
        let music = app.buttons["media.library.music"]
        XCTAssertEqual(music.frame.width, music.frame.height, accuracy: 1)
        music.tap()
        XCTAssertTrue(musicSearch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(musicSearch.value as? String, "NoSuchSongLunaPodcast")
        app.typeText("Again")
        XCTAssertEqual(musicSearch.value as? String, "NoSuchSongLunaPodcastAgain")
        podcasts.tap()
        XCTAssertTrue(podcastSearch.waitForExistence(timeout: 5))
        XCTAssertEqual(podcastSearch.value as? String, "NoSuchSongLunaPodcastAgain")
        app.typeText("Twice")
        XCTAssertEqual(podcastSearch.value as? String, "NoSuchSongLunaPodcastAgainTwice")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Focused podcast search and circular music switcher"
        screenshot.lifetime = .keepAlways; add(screenshot)
        app.keyboards.buttons["Search"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        music.tap()
        XCTAssertTrue(musicSearch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.keyboards.firstMatch.exists)
    }

    func testPlayerPillsSwitchSurfacesAndPreserveNavigation() {
        let podcastPill = app.buttons["media.library.podcasts"]
        XCTAssertTrue(podcastPill.waitForExistence(timeout: 5))
        let open = app.buttons["Open Now Playing"]
        XCTAssertLessThan(open.frame.maxX, podcastPill.frame.minX)
        podcastPill.tap()
        XCTAssertTrue(app.staticTexts["Latest Episodes"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Saved"].exists)
        XCTAssertFalse(app.segmentedControls["podcasts.sections"].exists)
        let musicPill = app.buttons["media.library.music"]
        XCTAssertLessThan(musicPill.frame.maxX, open.frame.minX)
        app.staticTexts["Downloaded"].tap()
        XCTAssertTrue(app.navigationBars["Downloaded"].waitForExistence(timeout: 5))
        musicPill.tap()
        XCTAssertTrue(app.staticTexts["Playlists"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.tables.cells.containing(.staticText, identifier: "Podcasts").firstMatch.exists)
        podcastPill.tap()
        XCTAssertTrue(app.navigationBars["Downloaded"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let search = app.searchFields["podcasts.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5)); search.tap()
        search.typeText("NoSuchPodcastLuna")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Saved"].exists)
        musicPill.tap()
        let musicSearch = app.searchFields["music.library.search"]
        XCTAssertTrue(musicSearch.waitForExistence(timeout: 5))
        XCTAssertEqual(musicSearch.value as? String, "NoSuchPodcastLuna")
        podcastPill.tap()
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, "NoSuchPodcastLuna")
        search.tap()
        let clear = app.buttons["Clear text"]
        XCTAssertTrue(clear.exists); clear.tap()
        XCTAssertTrue(app.staticTexts["Latest Episodes"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Saved"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Podcast root search and two-sided player bar"
        screenshot.lifetime = .keepAlways; add(screenshot)
        // Exercise the reverse switch while podcast search still owns the keyboard.
        musicPill.tap()
        XCTAssertTrue(app.staticTexts["Playlists"].waitForExistence(timeout: 5))
        podcastPill.tap()
        XCTAssertTrue(app.staticTexts["Latest Episodes"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Saved"].exists)
        app.buttons["Open Now Playing"].tap()
        XCTAssertTrue(app.buttons["Playback Speed"].waitForExistence(timeout: 5))
        app.buttons["Close Now Playing"].tap()
    }

    private func revealMacConnection(beside headerTitle: String) {
        let header = app.staticTexts[headerTitle]
        let connection = app.staticTexts["Luna Mac"]
        XCTAssertTrue(header.waitForExistence(timeout: 5))
        XCTAssertFalse(connection.exists)
        header.tap(withNumberOfTaps: 4, numberOfTouches: 1)
        XCTAssertFalse(connection.exists)
        header.tap(withNumberOfTaps: 5, numberOfTouches: 1)
        XCTAssertTrue(connection.waitForExistence(timeout: 5))
    }

    func testVaultCacheSettingsAndPlaylistSourceChoice() {
        dismissRootSearch()
        app.buttons["Music Options"].tap()
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5)); settings.tap()
        revealMacConnection(beside: "Music Sources")
        let stepper = app.steppers["Playlists to download automatically"]
        XCTAssertTrue(stepper.exists)
        for _ in 0..<10 { if stepper.buttons["Increment"].isEnabled { stepper.buttons["Increment"].tap() } }
        XCTAssertTrue(app.staticTexts["Top 10 playlists"].exists)
        for _ in 0..<10 { if stepper.buttons["Decrement"].isEnabled { stepper.buttons["Decrement"].tap() } }
        XCTAssertTrue(app.staticTexts["Top 0 playlists"].exists)
        for _ in 0..<3 { stepper.buttons["Increment"].tap() }
        XCTAssertTrue(app.staticTexts["Top 3 playlists"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Vault music cache settings"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.staticTexts["Playlists"].tap()
        app.navigationBars.buttons["Add"].tap()
        XCTAssertTrue(app.alerts["New Playlist"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.alerts.buttons["Apple Music"].exists)
        app.alerts.buttons["Audio Files"].tap()
        let name = app.alerts.textFields.firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 3)); name.typeText("Vault UI Test")
        app.alerts.buttons["Create"].tap()
        XCTAssertTrue(app.buttons["music.playlist.addMusic"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Download All Vault Songs"].exists)
        app.buttons["Playlist Options"].tap()
        app.buttons["Delete Playlist"].tap()
        XCTAssertFalse(app.staticTexts["Vault UI Test"].exists)
    }

    func testLaunchFocusesLibrarySearch() {
        let search = app.searchFields["music.library.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Playlists"].exists)
        app.typeText("Cold")
        XCTAssertEqual(search.value as? String, "Cold")
    }

    private func relaunchIntoPodcasts() {
        app.terminate()
        app.launchArguments = ["-LunaMusic.browsingPodcasts", "YES", "-LunaMac.Setup.music", "YES"]
        app.launch()
    }

    func testColdLaunchIntoPodcastsAcceptsTypingWithoutATap() {
        relaunchIntoPodcasts()
        let search = app.searchFields["podcasts.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        app.typeText("Podcast")
        XCTAssertEqual(search.value as? String, "Podcast")
    }

    func testForegroundClearsSearchAndFocusesKeyboard() {
        let search = app.searchFields["music.library.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        app.typeText("NoSuchSongLuna")
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Playlists"].waitForExistence(timeout: 5))
        app.typeText("Warm")
        XCTAssertEqual(search.value as? String, "Warm")
    }

    func testQueueLinkOverridesSearchOnWarmAndColdLaunch() {
        let url = URL(string: "lunamusic://queue")!
        app.open(url)
        XCTAssertTrue(app.otherElements["music.playback.queue"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        app.terminate()
        app.open(url)
        XCTAssertTrue(app.otherElements["music.playback.queue"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.keyboards.firstMatch.exists)
    }
    func testMusicPlayerRemembersQueueAndArtworkAcrossReopeningAndRelaunch() {
        checkPlayerViewRestoration(surface: "music")
    }

    func testPodcastPlayerRemembersQueueAndArtworkAcrossReopeningAndRelaunch() {
        checkPlayerViewRestoration(surface: "podcasts")
    }

    private func checkPlayerViewRestoration(surface: String) {
        func openPlayer() {
            if surface == "podcasts" {
                let podcasts = app.buttons["media.library.podcasts"]
                if podcasts.waitForExistence(timeout: 3) { podcasts.tap() }
            }
            let mini = app.buttons["Open Now Playing"]
            XCTAssertTrue(mini.waitForExistence(timeout: 5)); mini.tap()
        }
        openPlayer()
        let queueButton = app.buttons["\(surface).playback.queueButton"]
        XCTAssertTrue(queueButton.waitForExistence(timeout: 5))
        if !queueButton.isSelected { queueButton.tap() }
        for mode in ["queue", "nowPlaying"] {
            let identifier = "\(surface).playback.\(mode)"
            XCTAssertTrue(app.otherElements[identifier].waitForExistence(timeout: 5))
            app.buttons["Close Now Playing"].tap()
            openPlayer()
            XCTAssertTrue(app.otherElements[identifier].waitForExistence(timeout: 5))
            app.buttons["Close Now Playing"].tap()
            app.terminate(); app.launch()
            openPlayer()
            XCTAssertTrue(app.otherElements[identifier].waitForExistence(timeout: 5))
            if mode == "queue" { queueButton.tap() }
        }
    }

    func testDownwardDragDismissesBothPlayers() {
        dismissRootSearch()
        for surface in ["music", "podcasts"] {
            if surface == "podcasts" { app.buttons["media.library.podcasts"].tap() }
            for queue in [true, false] {
                app.buttons["Open Now Playing"].tap()
                let toggle = app.buttons["\(surface).playback.queueButton"]
                XCTAssertTrue(toggle.waitForExistence(timeout: 5))
                if toggle.isSelected != queue { toggle.tap() }
                if queue {
                    let header = app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.16))
                    header.press(forDuration: 0.05, thenDragTo: header.withOffset(CGVector(dx: 0, dy: 240)))
                    XCTAssertTrue(app.otherElements["\(surface).playback.nowPlaying"].waitForExistence(timeout: 4))
                    toggle.tap()
                }
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.35))
                let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.82))
                start.press(forDuration: 0.05, thenDragTo: end)
                XCTAssertTrue(toggle.waitForNonExistence(timeout: 4))
            }
        }
    }

    func testPlayerQueueKeepsControlsVisibleAndShowsPlaybackModes() {
        app.open(URL(string: "lunamusic://queue")!)
        XCTAssertTrue(app.otherElements["music.playback.queue"].waitForExistence(timeout: 5))
        let queueButton = app.buttons["music.playback.queueButton"]
        let play = app.buttons["Play"]
        let volume = app.otherElements["music.playback.volume"]
        XCTAssertTrue(queueButton.isHittable)
        XCTAssertFalse(app.buttons["media.playback.switchQueue"].exists)
        XCTAssertTrue(play.isHittable)
        let playbackFrame = play.frame
        let shuffle = app.buttons["Shuffle"]
        let wasSelected = shuffle.isSelected
        shuffle.tap()
        XCTAssertEqual(shuffle.isSelected, !wasSelected)
        shuffle.tap()
        XCTAssertEqual(shuffle.isSelected, wasSelected)
        let repeatButton = app.buttons["Repeat"]
        for _ in 0..<3 {
            repeatButton.tap()
            XCTAssertEqual(repeatButton.isSelected, (repeatButton.value as? String) != "Off")
        }
        queueButton.tap()
        XCTAssertTrue(app.otherElements["music.playback.nowPlaying"].waitForExistence(timeout: 5))
        XCTAssertFalse(queueButton.isSelected)
        XCTAssertTrue(queueButton.isHittable)
        XCTAssertEqual(play.frame.minY, playbackFrame.minY, accuracy: 1)
        if volume.exists { XCTAssertLessThan(volume.frame.maxY, app.frame.maxY) }
        let player = app.otherElements["music.playback.nowPlaying"]
        player.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: player.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)))
        XCTAssertTrue(app.otherElements["music.playback.queue"].waitForExistence(timeout: 5))
        XCTAssertTrue(queueButton.isSelected)
        XCTAssertTrue(play.isHittable)
        XCTAssertEqual(play.frame.minY, playbackFrame.minY, accuracy: 1)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Queue with fixed playback controls"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons["Close Now Playing"].tap()
        XCTAssertTrue(app.buttons["Open Now Playing"].waitForExistence(timeout: 5))
    }

}
