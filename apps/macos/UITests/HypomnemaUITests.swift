import XCTest

/// Opens the built app against the stand-in server the CI job starts (stub-server.py), signs in once, and takes the
/// screenshots the pull request shows: the Connection window, the signed-in web view, the GitHub App's page after an
/// install's return, and the menu bar item (issue #2316). The server, user name and password come from the job: TEST_RUNNER_HYPOMNEMA_* in xcodebuild's
/// environment reach the runner without the prefix.
final class HypomnemaUITests: XCTestCase {
    private var server = ""
    private var username = ""
    private var password = ""

    override func setUpWithError() throws {
        continueAfterFailure = false
        let environment = ProcessInfo.processInfo.environment
        server = try XCTUnwrap(environment["HYPOMNEMA_SERVER"], "HYPOMNEMA_SERVER is not set")
        username = try XCTUnwrap(environment["HYPOMNEMA_USERNAME"])
        password = try XCTUnwrap(environment["HYPOMNEMA_PASSWORD"])
    }

    func testSignInOnceThenTheMenuBarItemAndAReopen() throws {
        let app = XCUIApplication()
        app.launch()

        let connection = app.windows["connection-window"]
        XCTAssertTrue(connection.waitForExistence(timeout: 20), "the Connection window did not open")
        let address = connection.textFields["server"]
        address.click()
        address.typeKey("a", modifierFlags: .command)
        address.typeText(server)
        connection.textFields["username"].click()
        connection.textFields["username"].typeText(username)
        connection.secureTextFields["password"].click()
        connection.secureTextFields["password"].typeText(password)
        screenshot("1-connection-window", of: connection)

        connection.buttons["sign-in"].click()
        let main = app.windows["main-window"]
        XCTAssertTrue(main.waitForExistence(timeout: 20), "the main window did not open after signing in")
        XCTAssertTrue(
            main.webViews.staticTexts["Signed in as \(username)"].waitForExistence(timeout: 20),
            "the web view did not carry the session cookie")
        screenshot("2-signed-in-web-view", of: main)

        // The GitHub App's page opens in the signed-in window from the menu bar item, and its install link's
        // return to the server (here straight to the callback, as GitHub would send it) carries the session.
        statusItem(of: app).click()
        let gitHubApp = app.menuItems["status-github-app"]
        XCTAssertTrue(gitHubApp.waitForExistence(timeout: 10), "no GitHub App item in the menu bar item's menu")
        gitHubApp.click()
        XCTAssertTrue(
            main.webViews.staticTexts["GitHub App page, signed in as \(username)"].waitForExistence(timeout: 20),
            "the GitHub App page did not open signed in")
        main.webViews.links["Install it on repositories, or change which"].click()
        XCTAssertTrue(
            main.webViews.staticTexts["Installed, signed in as \(username)"].waitForExistence(timeout: 20),
            "the install callback did not carry the session cookie")
        screenshot("5-github-app-installed", of: main)

        // Closing the window keeps the app and its menu bar item.
        main.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(main.waitForNonExistence(timeout: 10), "the main window did not close")
        XCTAssertNotEqual(app.state, .notRunning)
        let item = statusItem(of: app)
        XCTAssertTrue(item.waitForExistence(timeout: 10), "no menu bar item")
        item.click()
        let open = app.menuItems["status-open"]
        XCTAssertTrue(open.waitForExistence(timeout: 10), "the menu bar item's menu did not open")
        XCTAssertTrue(app.menuItems["status-quit"].exists)
        screenshot("3-menu-bar-item", of: nil)
        open.click()
        XCTAssertTrue(main.waitForExistence(timeout: 10), "Open did not bring the window back")

        // Quit and reopen: still signed in, from the Keychain, without the Connection window.
        app.terminate()
        app.launch()
        XCTAssertTrue(app.windows["main-window"].waitForExistence(timeout: 20), "not signed in after a reopen")
        XCTAssertTrue(
            app.windows["main-window"].webViews.staticTexts["Signed in as \(username)"]
                .waitForExistence(timeout: 20))
        XCTAssertFalse(app.windows["connection-window"].exists)
        screenshot("4-reopened-signed-in", of: app.windows["main-window"])

        // Quit from the menu bar item ends the app.
        statusItem(of: app).click()
        XCTAssertTrue(app.menuItems["status-quit"].waitForExistence(timeout: 10))
        app.menuItems["status-quit"].click()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 15), "Quit did not end the app")
    }

    private func statusItem(of app: XCUIApplication) -> XCUIElement {
        let byID = app.statusItems["hypomnema-status-item"]
        return byID.exists ? byID : app.statusItems.firstMatch
    }

    /// Keeps a screenshot in the test's results; the job exports it with `xcresulttool export attachments`, since the
    /// sandboxed test runner may not write outside its container.
    private func screenshot(_ name: String, of element: XCUIElement?) {
        let shot = element?.screenshot() ?? XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
