import XCTest

@testable import HypomnemaKit

final class ReleaseCheckTests: XCTestCase {
    func testOnlyANewerStableMacReleaseIsReported() throws {
        let json = Data(
            #"""
            [
              {"tag_name": "v0.40.0", "html_url": "https://github.com/kl3inIT/hypomnema/releases/tag/v0.40.0", "draft": false, "prerelease": false},
              {"tag_name": "mac-v0.3.0", "html_url": "https://github.com/kl3inIT/hypomnema/releases/tag/mac-v0.3.0", "draft": false, "prerelease": true},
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
}
