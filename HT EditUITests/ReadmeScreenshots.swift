//
//  ReadmeScreenshots.swift
//  HT EditUITests
//
//  Captures the screenshots shown in README.md. Each one is attached to the
//  result bundle as "readme-<name>"; `.github/workflows/screenshots.yml`
//  exports them to docs/screenshots/<name>.png and commits them.
//
//  Run locally: ⌘U with only this class selected, then open the result
//  bundle's attachments.
//

import XCTest

final class ReadmeScreenshots: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// The editor before anything is imported.
    @MainActor
    func testEmptyState() throws {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.buttons["importButton"].waitForExistence(timeout: 15))
        Thread.sleep(forTimeInterval: 0.5)
        capture(app, as: "empty-state")
    }

    /// The speaker video twice on one timeline: the clip sidebar, the
    /// clip-boundary line, the removed (dimmed) parts and the live settings.
    @MainActor
    func testLandscapeTimeline() throws {
        let app = launchAndWaitForAnalysis(copies: 2)
        capture(app, as: "landscape")
    }

    /// The speaker video: vertical, so the player sits beside the timeline.
    @MainActor
    func testPortraitLayout() throws {
        let app = launchAndWaitForAnalysis(copies: 1)
        capture(app, as: "portrait")
    }

    // MARK: Helpers

    /// The speaker video bundled with the UI tests (`Fixtures/speaker.mp4`).
    static var speakerVideo: URL? {
        let bundle = Bundle(for: ReadmeScreenshots.self)
        return bundle.url(forResource: "speaker", withExtension: "mp4")
            ?? bundle.url(forResource: "speaker", withExtension: "mp4", subdirectory: "Fixtures")
    }

    @MainActor
    private func launchAndWaitForAnalysis(copies clips: Int) -> XCUIApplication {
        let app = XCUIApplication()
        // The fake transcriber stands in for Antigravity, as in the other UI tests.
        app.launchArguments = ["-UITestFakeTranscription", "1"]
        guard let video = Self.speakerVideo else {
            XCTFail("speaker.mp4 isn't in the UI test bundle")
            return app
        }
        app.launchEnvironment["UITestMedia"] = Array(repeating: video.path(percentEncoded: false), count: clips).joined(separator: "\n")
        app.launch()

        XCTAssertTrue(app.timeline.waitForExistence(timeout: 30), "Timeline didn't appear")
        // The clip sidebar starts hidden; show it for the screenshots.
        app.showSidebar()
        XCTAssertTrue(app.clipRows.element(boundBy: clips - 1).waitForExistence(timeout: 30), "Clips didn't appear")

        let analyzing = app.staticTexts["Analyzing audio…"]
        let finished = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: analyzing)
        XCTAssertEqual(XCTWaiter().wait(for: [finished], timeout: 30), .completed, "Still analyzing")

        let player = app.descendants(matching: .any).matching(identifier: "playerView").firstMatch
        XCTAssertTrue(player.waitForExistence(timeout: 10), "Player view not found")

        // Let the first frame and the waveform finish drawing.
        Thread.sleep(forTimeInterval: 1.5)
        return app
    }

    @MainActor
    private func capture(_ app: XCUIApplication, as name: String) {
        let window = app.windows.firstMatch
        let screenshot = window.exists ? window.screenshot() : app.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot, quality: .original)
        attachment.name = "readme-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
