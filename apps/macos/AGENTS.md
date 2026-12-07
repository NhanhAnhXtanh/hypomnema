# Mac app

Learned from OpenClaw `apps/macos/AGENTS.md`. Read [`../shared/AGENTS.md`](../shared/AGENTS.md) too.

- Native owns only what the server cannot: the Connection window (server address, sign-in, sign-out), the session in
  the Keychain and its cookie in the WKWebView, the navigation policy, the menu bar item, the main menu, and the
  notify-only update check. The server's web client owns every product screen and setting: never add product UI or
  Client API data views in Swift.
- The app reaches the control plane only through the Client API (`api/openapi.yaml`), through `HypomnemaKit`.
- A Mac release is tagged `mac-v<version>` and never marked latest: the node installer reads `releases/latest`.
- The project is generated: `xcodegen generate --spec apps/macos/project.yml` (XcodeGen 2.46.0; the
  `.xcodeproj` is not committed). Edit `project.yml`, never the project.
- Build: `xcodebuild build -project apps/macos/Hypomnema.xcodeproj -scheme Hypomnema -destination platform=macOS`.
- Test: the shared package's `swift test` (see `../shared/AGENTS.md`) and the UI test,
  `xcodebuild test -project apps/macos/Hypomnema.xcodeproj -scheme Hypomnema -destination platform=macOS`, with
  `TEST_RUNNER_HYPOMNEMA_SERVER`, `TEST_RUNNER_HYPOMNEMA_USERNAME` and `TEST_RUNNER_HYPOMNEMA_PASSWORD` naming the
  server `UITests/stub-server.py` serves (`python3 apps/macos/UITests/stub-server.py 8765 owner stub-password`).
- Format and lint: `make swift-format`, then `make swift-lint` (swift-format, bundled with the Swift toolchain;
  config `apps/.swift-format`). CI runs `make swift-lint`.
- Workers have no Mac: the `Mac app` job of `.github/workflows/ci.yml` is where the app is built and tested. Push,
  read the job's log, fix.
- Screenshots: the UI test keeps each as an `XCTAttachment` named `<n>-<what>`; the job exports them from the result
  bundle with `xcrun xcresulttool export attachments` (the sandboxed test runner may not write outside its
  container) into the `hypomnema-macos-screenshots` artifact, beside the unsigned app in `hypomnema-macos-app`. Add a
  screen by adding a `screenshot("<n>-<what>", of:)` call.
- Never run the app's tests, or the app under test, against the production control plane or the owner's account:
  use the stub server, or a control plane you started for the test.
- Unsigned: ad-hoc signature only, no Developer ID, notarization or Sparkle until the owner decides.
