import XCTest

/// Opens the built app against the stand-in server the CI job starts (stub-server.py) and takes the screenshots the
/// pull request shows: each tab and status of the Connection window, the saved servers, About, the signed-in web
/// view, the GitHub App's page after an install's return, the menu bar item, and a reopen (issue #2316). The server,
/// user name and password come from the job: TEST_RUNNER_HYPOMNEMA_* in xcodebuild's environment reach the runner
/// without the prefix.
final class HypomnemaUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testConnectSwitchServersAndStaySignedIn() throws {
        let environment = ProcessInfo.processInfo.environment
        let server = try XCTUnwrap(environment["HYPOMNEMA_SERVER"], "HYPOMNEMA_SERVER is not set")
        let username = try XCTUnwrap(environment["HYPOMNEMA_USERNAME"])
        let password = try XCTUnwrap(environment["HYPOMNEMA_PASSWORD"])
        // The same stand-in under another origin: a second saved server with no session of its own.
        let otherServer = server.replacingOccurrences(of: "127.0.0.1", with: "localhost")

        let app = XCUIApplication()
        app.launchEnvironment["HYPOMNEMA_RELEASES_URL"] = "\(server)/test/releases"
        app.launch()

        // Connection: empty, unreachable, then filled and tested.
        let connection = app.windows["connection-window"]
        XCTAssertTrue(connection.waitForExistence(timeout: 20), "the Connection window did not open")
        XCTAssertTrue(connection.staticTexts["Not connected"].waitForExistence(timeout: 10))
        screenshot("01-connection-empty", of: connection)

        replaceText(of: connection.textFields["server"], with: "http://127.0.0.1:9")
        connection.buttons["test"].click()
        XCTAssertTrue(connection.staticTexts["Unreachable"].waitForExistence(timeout: 30), "no unreachable status")
        screenshot("02-connection-unreachable", of: connection)

        replaceText(of: connection.textFields["server"], with: server)
        replaceText(of: connection.textFields["server-name"], with: "Lab")
        replaceText(of: connection.textFields["username"], with: username)
        connection.secureTextFields["password"].click()
        connection.secureTextFields["password"].typeText(password)
        connection.buttons["test"].click()
        XCTAssertTrue(connection.staticTexts["Signed out"].waitForExistence(timeout: 20), "no signed-out status")
        screenshot("03-connection-filled", of: connection)

        connection.buttons["sign-in"].click()
        let main = app.windows["main-window"]
        XCTAssertTrue(main.waitForExistence(timeout: 20), "the main window did not open after signing in")
        XCTAssertTrue(
            main.webViews.staticTexts["Signed in as \(username)"].waitForExistence(timeout: 20),
            "the web view did not carry the session cookie")
        screenshot("04-signed-in-web-view", of: main)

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
        screenshot("05-github-app-installed", of: main)

        openConnection(app)
        XCTAssertTrue(connection.staticTexts["Connected"].waitForExistence(timeout: 20), "no connected status")
        screenshot("06-connection-connected", of: connection)

        // Servers: add a second, switch to it (signed out there), switch back (signed in), remove it.
        pane("Servers", of: connection).click()
        connection.buttons["add-server"].click()
        let newServer = app.textFields["new-server"]
        XCTAssertTrue(newServer.waitForExistence(timeout: 10), "the Add Server sheet did not open")
        newServer.click()
        newServer.typeText(otherServer)
        app.textFields["new-server-name"].click()
        app.textFields["new-server-name"].typeText("Lab on localhost")
        app.buttons["save-server"].click()
        let connectOther = connection.buttons["connect-Lab on localhost"]
        XCTAssertTrue(connectOther.waitForExistence(timeout: 10), "the second server was not saved")
        screenshot("07-servers-two-saved", of: connection)

        connectOther.click()
        XCTAssertTrue(main.waitForNonExistence(timeout: 10), "the first server's window stayed open")
        XCTAssertTrue(connection.staticTexts["Signed out"].waitForExistence(timeout: 20))
        pane("Servers", of: connection).click()
        connection.buttons["connect-Lab"].click()
        XCTAssertTrue(main.waitForExistence(timeout: 20), "switching back did not open the signed-in window")
        XCTAssertTrue(main.webViews.staticTexts["Signed in as \(username)"].waitForExistence(timeout: 20))

        openConnection(app)
        pane("Servers", of: connection).click()
        connection.buttons["remove-Lab on localhost"].click()
        // The confirmation is a sheet on the window; app-wide, "Remove" also matches a Touch Bar button.
        let remove = connection.sheets.buttons["Remove"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 10), "Remove asked for no confirmation")
        remove.click()
        XCTAssertTrue(connectOther.waitForNonExistence(timeout: 10), "the second server was not removed")

        pane("About", of: connection).click()
        XCTAssertTrue(connection.staticTexts["about-version"].waitForExistence(timeout: 10))
        XCTAssertTrue(connection.images["about-icon"].exists)
        screenshot("08-about", of: connection)
        connection.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(connection.waitForNonExistence(timeout: 10))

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
        screenshot("09-menu-bar-item", of: nil)
        open.click()
        XCTAssertTrue(main.waitForExistence(timeout: 10), "Open did not bring the window back")

        // Quit and reopen: still signed in, from the Keychain, without the Connection window.
        app.terminate()
        app.launch()
        XCTAssertTrue(main.waitForExistence(timeout: 20), "not signed in after a reopen")
        XCTAssertTrue(main.webViews.staticTexts["Signed in as \(username)"].waitForExistence(timeout: 20))
        XCTAssertFalse(connection.exists)
        screenshot("10-reopened-signed-in", of: main)

        // The server stops taking the session: the Connection window says so.
        main.webViews.links["Expire the session"].click()
        XCTAssertTrue(main.webViews.staticTexts["Not signed in"].waitForExistence(timeout: 20))
        openConnection(app)
        XCTAssertTrue(connection.staticTexts["Session expired"].waitForExistence(timeout: 20), "no expired status")
        screenshot("11-connection-session-expired", of: connection)

        // Notify-only update check across paginated releases: up to date, update available (+ menu), error.
        try setReleasesMode("up_to_date", server: server)
        triggerCheckForUpdates(app)
        let alert = app.dialogs.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 20), "up-to-date alert did not appear")
        XCTAssertTrue(
            alert.staticTexts["Hypomnema 0.1.0 is the latest version."].waitForExistence(timeout: 10),
            "missing up-to-date text")
        screenshot("12-update-up-to-date", of: alert)
        alert.buttons["OK"].click()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 10))

        try setReleasesMode("available", server: server)
        triggerCheckForUpdates(app)
        XCTAssertTrue(alert.waitForExistence(timeout: 20), "update-available alert did not appear")
        XCTAssertTrue(
            alert.staticTexts["Hypomnema 0.2.0 is available. You have 0.1.0."].waitForExistence(timeout: 10),
            "missing update-available text")
        XCTAssertTrue(alert.buttons["Open Release Page"].exists, "missing Open Release Page button")
        screenshot("13-update-available", of: alert)
        alert.buttons["Later"].click()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 10))

        statusItem(of: app).click()
        let statusUpdate = app.menuItems["status-update"]
        XCTAssertTrue(statusUpdate.waitForExistence(timeout: 10), "no update item in the menu bar item's menu")
        screenshot("14-update-available-menu", of: nil)
        app.menuItems["status-connection"].click()

        try setReleasesMode("error", server: server)
        triggerCheckForUpdates(app)
        XCTAssertTrue(alert.waitForExistence(timeout: 20), "error alert did not appear")
        XCTAssertTrue(
            alert.staticTexts["Couldn't check for updates: HTTP 500"].waitForExistence(timeout: 10),
            "missing update error text")
        screenshot("15-update-error", of: alert)
        alert.buttons["OK"].click()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 10))

        // Quit from the menu bar item ends the app.
        statusItem(of: app).click()
        XCTAssertTrue(app.menuItems["status-quit"].waitForExistence(timeout: 10))
        app.menuItems["status-quit"].click()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 15), "Quit did not end the app")
    }

    @MainActor
    private func openConnection(_ app: XCUIApplication) {
        statusItem(of: app).click()
        let item = app.menuItems["status-connection"]
        XCTAssertTrue(item.waitForExistence(timeout: 10), "no Connection item in the menu bar item's menu")
        item.click()
        XCTAssertTrue(app.windows["connection-window"].waitForExistence(timeout: 10))
    }

    @MainActor
    private func triggerCheckForUpdates(_ app: XCUIApplication) {
        app.menuBars.menuBarItems["Hypomnema"].click()
        let item = app.menuItems["Check for Updates…"]
        XCTAssertTrue(item.waitForExistence(timeout: 10), "no Check for Updates item in the main menu")
        item.click()
    }

    private func setReleasesMode(_ mode: String, server: String) throws {
        let url = try XCTUnwrap(URL(string: "\(server)/test/releases-mode?mode=\(mode)"))
        _ = try Data(contentsOf: url)
    }

    @MainActor
    private func statusItem(of app: XCUIApplication) -> XCUIElement {
        let byID = app.statusItems["hypomnema-status-item"]
        return byID.exists ? byID : app.statusItems.firstMatch
    }

    /// A tab of the Connection window's toolbar, by its label; on a miss the test keeps the window's element tree.
    @MainActor
    private func pane(_ label: String, of window: XCUIElement) -> XCUIElement {
        let tab = window.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@ OR title == %@ OR identifier == %@", label, label, label))
            .firstMatch
        if !tab.waitForExistence(timeout: 10) {
            let tree = XCTAttachment(string: window.debugDescription)
            tree.name = "connection-window-tree"
            tree.lifetime = .keepAlways
            add(tree)
            XCTFail("no \(label) tab:\n\(window.debugDescription)")
        }
        return tab
    }

    @MainActor
    private func replaceText(of field: XCUIElement, with text: String) {
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText(text)
    }

    /// Keeps a screenshot in the test's results; the job exports it with `xcresulttool export attachments`, since the
    /// sandboxed test runner may not write outside its container.
    @MainActor
    private func screenshot(_ name: String, of element: XCUIElement?) {
        let shot = element?.screenshot() ?? XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
