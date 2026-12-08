import Foundation
import XCTest

@testable import HypomnemaKit

final class ReleaseCheckTests: XCTestCase {
    func testOnlyANewerStableMacReleaseIsReported() throws {
        let json = Data(
            #"""
            [
              {"tag_name": "v0.40.0", "html_url": "https://github.com/kl3inIT/hypomnema/releases/tag/v0.40.0", "draft": false, "prerelease": false},
              {"tag_name": "windows-v0.99.0", "html_url": "https://github.com/kl3inIT/hypomnema/releases/tag/windows-v0.99.0", "draft": false, "prerelease": false},
              {"tag_name": "mac-v0.3.0", "html_url": "https://github.com/kl3inIT/hypomnema/releases/tag/mac-v0.3.0", "draft": false, "prerelease": true},
              {"tag_name": "mac-v0.4.0", "html_url": "https://github.com/kl3inIT/hypomnema/releases/tag/mac-v0.4.0", "draft": true, "prerelease": false},
              {"tag_name": "mac-v0.2.0", "html_url": "https://github.com/kl3inIT/hypomnema/releases/tag/mac-v0.2.0", "draft": false, "prerelease": false},
              {"tag_name": "mac-v0.10.0", "html_url": "https://github.com/kl3inIT/hypomnema/releases/tag/mac-v0.10.0", "draft": false, "prerelease": false},
              {"tag_name": "mac-v0.1.0", "html_url": "https://github.com/kl3inIT/hypomnema/releases/tag/mac-v0.1.0", "draft": false, "prerelease": false}
            ]
            """#.utf8)
        let newer = try XCTUnwrap(ReleaseCheck.newer(than: "0.1.0", json: json))
        XCTAssertEqual(newer.version, "0.10.0")
        XCTAssertEqual(newer.htmlURL.absoluteString, "https://github.com/kl3inIT/hypomnema/releases/tag/mac-v0.10.0")
        XCTAssertNil(try ReleaseCheck.newer(than: "0.10.0", json: json))
        XCTAssertNil(try ReleaseCheck.newer(than: "1.0", json: Data("[]".utf8)))
    }

    func testVersionsCompareByNumber() {
        XCTAssertTrue(ReleaseCheck.isVersion("1.10.0", newerThan: "1.9.0"))
        XCTAssertFalse(ReleaseCheck.isVersion("1.0", newerThan: "1.0.0"))
        XCTAssertFalse(ReleaseCheck.isVersion("0.9", newerThan: "1.0"))
    }

    func testCheckFollowsLinkHeaderAcrossPages() async {
        let page1 = URL(string: "https://api.github.com/repos/kl3inIT/hypomnema/releases?per_page=100")!
        let page2 = URL(string: "https://api.github.com/repos/kl3inIT/hypomnema/releases?per_page=100&page=2")!
        let page3 = URL(string: "https://api.github.com/repos/kl3inIT/hypomnema/releases?per_page=100&page=3")!

        let pages: [URL: ReleaseCheck.Page] = [
            page1: ReleaseCheck.Page(
                statusCode: 200,
                body: Data(
                    #"""
                    [
                      {"tag_name": "v0.9.183", "html_url": "https://github.com/kl3inIT/hypomnema/releases/tag/v0.9.183", "draft": false, "prerelease": false},
                      {"tag_name": "windows-v0.9.0", "html_url": "https://github.com/kl3inIT/hypomnema/releases/tag/windows-v0.9.0", "draft": false, "prerelease": false},
                      {"tag_name": "mac-v0.2.0", "html_url": "https://github.com/kl3inIT/hypomnema/releases/tag/mac-v0.2.0", "draft": false, "prerelease": false}
                    ]
                    """#.utf8),
                linkHeader: "<\(page2.absoluteString)>; rel=\"next\", <\(page3.absoluteString)>; rel=\"last\""
            ),
            page2: ReleaseCheck.Page(
                statusCode: 200,
                body: Data(
                    #"""
                    [
                      {"tag_name": "mac-v0.10.0", "html_url": "https://github.com/kl3inIT/hypomnema/releases/tag/mac-v0.10.0", "draft": false, "prerelease": false},
                      {"tag_name": "mac-v0.99.0", "html_url": "https://github.com/kl3inIT/hypomnema/releases/tag/mac-v0.99.0", "draft": false, "prerelease": true}
                    ]
                    """#.utf8),
                linkHeader: "<\(page1.absoluteString)>; rel=\"prev\", <\(page3.absoluteString)>; rel=\"next\""
            ),
            page3: ReleaseCheck.Page(
                statusCode: 200,
                body: Data(
                    #"""
                    [
                      {"tag_name": "mac-v0.1.0", "html_url": "https://github.com/kl3inIT/hypomnema/releases/tag/mac-v0.1.0", "draft": false, "prerelease": false}
                    ]
                    """#.utf8),
                linkHeader: "<\(page2.absoluteString)>; rel=\"prev\""
            ),
        ]

        let outcome = await ReleaseCheck.check(current: "0.1.0", firstURL: page1) { url in
            pages[url] ?? ReleaseCheck.Page(statusCode: 404, body: Data())
        }
        XCTAssertEqual(
            outcome,
            .updateAvailable(
                current: "0.1.0",
                release: ReleaseCheck.Release(
                    tagName: "mac-v0.10.0",
                    htmlURL: URL(string: "https://github.com/kl3inIT/hypomnema/releases/tag/mac-v0.10.0")!
                )
            )
        )
        XCTAssertEqual(outcome.message, "Hypomnema 0.10.0 is available. You have 0.1.0.")

        let upToDate = await ReleaseCheck.check(current: "0.10.0", firstURL: page1) { url in
            pages[url] ?? ReleaseCheck.Page(statusCode: 404, body: Data())
        }
        XCTAssertEqual(upToDate, .upToDate(current: "0.10.0"))
        XCTAssertEqual(upToDate.message, "Hypomnema 0.10.0 is the latest version.")
    }

    func testCheckReportsErrors() async {
        let url = ReleaseCheck.releasesURL
        let httpError = await ReleaseCheck.check(current: "0.1.0", firstURL: url) { _ in
            ReleaseCheck.Page(statusCode: 503, body: Data())
        }
        XCTAssertEqual(httpError, .error("HTTP 503"))
        XCTAssertEqual(httpError.message, "Couldn't check for updates: HTTP 503")

        struct FakeError: LocalizedError {
            var errorDescription: String? { "offline" }
        }
        let networkError = await ReleaseCheck.check(current: "0.1.0", firstURL: url) { _ in
            throw FakeError()
        }
        XCTAssertEqual(networkError, .error("offline"))
        XCTAssertEqual(networkError.message, "Couldn't check for updates: offline")

        let badJSON = await ReleaseCheck.check(current: "0.1.0", firstURL: url) { _ in
            ReleaseCheck.Page(statusCode: 200, body: Data("not-json".utf8))
        }
        if case .error(let detail) = badJSON {
            XCTAssertFalse(detail.isEmpty)
        } else {
            XCTFail("expected error for invalid JSON, got \(badJSON)")
        }
    }

    func testNextPageURLIgnoresCrossOriginAndNonNextLinks() {
        let origin = URL(string: "https://api.github.com/repos/kl3inIT/hypomnema/releases?per_page=100")!
        XCTAssertNil(ReleaseCheck.nextPageURL(from: nil, sameOriginAs: origin))
        XCTAssertNil(
            ReleaseCheck.nextPageURL(
                from: "<https://api.github.com/repos/kl3inIT/hypomnema/releases?page=1>; rel=\"prev\"",
                sameOriginAs: origin
            )
        )
        XCTAssertNil(
            ReleaseCheck.nextPageURL(
                from: "<https://evil.example/releases?page=2>; rel=\"next\"",
                sameOriginAs: origin
            )
        )
        XCTAssertEqual(
            ReleaseCheck.nextPageURL(
                from:
                    "<https://api.github.com/repos/kl3inIT/hypomnema/releases?page=1>; rel=\"prev\", "
                    + "<https://api.github.com/repos/kl3inIT/hypomnema/releases?page=2>; rel=\"next\"",
                sameOriginAs: origin
            ),
            URL(string: "https://api.github.com/repos/kl3inIT/hypomnema/releases?page=2")
        )
    }

    func testCheckStopsAtMaxPagesAndPropagatesSecondPageError() async {
        let page1 = URL(string: "https://api.github.com/repos/kl3inIT/hypomnema/releases?page=1")!
        let page2 = URL(string: "https://api.github.com/repos/kl3inIT/hypomnema/releases?page=2")!
        let secondPageError = await ReleaseCheck.check(current: "0.1.0", firstURL: page1) { url in
            if url == page1 {
                return ReleaseCheck.Page(
                    statusCode: 200,
                    body: Data("[]".utf8),
                    linkHeader: "<\(page2.absoluteString)>; rel=\"next\""
                )
            }
            return ReleaseCheck.Page(statusCode: 500, body: Data())
        }
        XCTAssertEqual(secondPageError, .error("HTTP 500"))

        let capped = await ReleaseCheck.check(current: "0.1.0", firstURL: page1, maxPages: 1) { _ in
            ReleaseCheck.Page(
                statusCode: 200,
                body: Data("[]".utf8),
                linkHeader: "<\(page2.absoluteString)>; rel=\"next\""
            )
        }
        XCTAssertEqual(capped, .upToDate(current: "0.1.0"))
    }
}
