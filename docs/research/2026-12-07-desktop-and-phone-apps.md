# Desktop and phone apps

On 2026-12-07 the owner asked for a desktop app to control the platform from his Mac and Windows machines, with the
platform still running when his computer is off, and later an iPhone app. This note reads how ten projects ship
desktop and phone apps next to a server, and which UI toolkits they use.

Revisions read, cloned into `.tmp/`: t3code, Orca, Hermes (`hermes-agent-latest`), OpenClaw 43b561c8e
(2026-12-05), goclaw e10bb13 (2026-12-07), Omnara 390ca92 (2026-12-05), Coder, hyprnote 80b5ceb (2026-11-17),
Cap 4bac6f6 (2026-11-18), look 1e73180 (2026-12-03). Framework facts are from the official docs of Tauri, Slint and
Dioxus (through Context7, 2026-12-07).

## One control plane or two

The owner's need decided this: the platform must keep working while his computer is off, so the control plane stays
on the server. The desktop app is a client of it and, while the computer is on, a Node that lets agents use the
computer's files and apps. No data is synchronized; the server holds it.

| Project | Desktop and server | Source |
|---|---|---|
| OpenClaw | The Mac app runs a local gateway or connects to a remote one (`local`, `remote`); in remote mode the Mac still offers its capabilities to the remote gateway as a node | `apps/macos/Sources/OpenClaw/AppState.swift:1612-1618`, `docs/platforms/mac/remote.md:14-21` |
| t3code | The desktop bundles a local server and adds remote environments; a remote-only setting runs no local server. Environments never share state ("not a sync promise") | `apps/desktop/src/settings/DesktopAppSettings.ts:31,72,99`, `docs/internals/01_architecture.md:25-28`, `docs/internals/05_remote.md:9-11` |
| Orca | A local backend in the app, plus paired remote servers (`orca serve`, a pairing code); each host keeps its own agents | `src/main/backend-desktop/backend-supervisor.ts:40`, `src/main/server/serve-pairing-output.ts`, `skill-guides/orca-cli.md:78` |
| Hermes | Runs `hermes serve` locally or connects to a remote gateway; switching a connection clears the other's state | `apps/desktop/README.md:123-218` |
| Omnara | No desktop app; a laptop runs the `omnarad` daemon against the server, which is the source of truth | `README.md:193-194`, `cmd/daemon/main.go` |
| Coder | Coder Desktop is a client (VPN and file sync) of one deployment; no local server | `docs/workspaces/desktop/index.md:21-40` |
| goclaw Lite | Embeds the gateway with SQLite; no remote server; a cut-down edition | `ui/desktop/app.go:56-77`, `README.md:100-109` |

None of them synchronizes data between two instances.

## UI toolkit

| Project | Desktop | Phone | Source |
|---|---|---|---|
| t3code | Electron wrapping its web UI | React Native | `AGENTS.md:118`, `apps/desktop/package.json:28,41` |
| Orca | Electron; native helpers in Swift (menu bar, computer use), Rust (file watcher sidecar) and C++ (Windows) | Expo / React Native, paired by QR | `package.json:335-336`, `native/`, `mobile/package.json:38,71` |
| Hermes | Electron | none read | `apps/desktop/package.json:129,198` |
| OpenClaw | Swift on macOS, embedding the web Control UI in a WebView by default (native chat is "experimental" on Mac); WinUI "Windows Hub" in its own repository; a Tauri app as the Windows backup | Swift, native chat and a node (camera, screen, location), on the App Store | `docs/platforms/mac/webchat.md:10-13`, `docs/platforms/windows.md:10-25`, `docs/platforms/ios.md` |
| OpenClaw shared code | `apps/shared/OpenClawKit` (`OpenClawChatUI`, `OpenClawProtocol`) is used by both the Mac and the iPhone app; the Mac's native chat view reuses it | | `apps/shared/OpenClawKit/Sources/`, `apps/macos/Sources/OpenClaw/NativeConversationView.swift` |
| goclaw | Wails, with a desktop UI separate from its web UI | none | `ui/desktop`, `ui/web` |
| hyprnote | Tauri, shipped for macOS (including a Mac App Store configuration), Windows and Linux | Expo | `apps/desktop/src-tauri/tauri.conf.app-store.json`, `README.md:81`, `apps/mobile` |
| Cap | GPUI ("no Tauri, no webview"), replacing its Tauri app after 0.6.0; still uses Tauri's bundler and updater format | Swift (`apps/mobile-ios`) | `apps/desktop-gpui/README.md:3-8,88-103,153-170`; PR #3529 |
| look | A Rust core (`core/`) under a SwiftUI app on macOS (through a C ABI, `bridge/ffi`) and a GPUI shell on Windows and Linux; "no browser engine in the process"; the Mac app is the design source of truth | none | `docs/architecture.md:7-13`, `bridge/ffi/Cargo.toml:11`, `apps/linows/gpui/Cargo.toml:36` |

Framework facts:

- Tauri renders the web UI in the system's WebView: WebView2 (Chromium) on Windows, WKWebView on macOS
  (tauri.app, "Webview Versions", "Process Model").
- Slint draws its own widgets; its `native` style is an alias for `cupertino` on macOS and `fluent` on Windows, which
  emulate those looks (docs.slint.dev, "Widget Styles").
- Dioxus desktop renders in the system WebView; its native renderer (Blitz) is experimental (dioxuslabs.com, Desktop
  guide and Project Structure).
- GPUI is used from a fork of Zed by Cap (`apps/desktop-gpui/Cargo.toml:34`) and as the community crate `gpui-ce`
  0.3.0 by look, which patches it further (`apps/linows/Cargo.toml:72`).
- No Rust toolkit read here uses the real native controls of both macOS and Windows.

Why Cap left Tauri is not written in its README or in PR #3529. The code suggests two reasons, which are an
inference: playing video at 60 frames a second (the GPUI README measures playback), and patching Tauri's window layer
(`vendor/tao`, `vendor/tauri-nspanel`, removed with the Tauri app).

## Hypomnema today

- The control plane builds for Windows and macOS (`GOOS=windows` and `GOOS=darwin` `go build ./cmd/hypomnema` succeed
  on main, 2026-12-07) but is released for Linux only (`deploy/release/release-controlplane.sh:30`) and updates
  itself only under systemd (`internal/controlplane/selfupdate/update_other.go:10`).
- The node is released for Linux and macOS (`deploy/release/release-node.sh:16`), runs as a launchd service on macOS
  (issue #2154) and builds for Windows (`make cross-build-check`), but has no Windows release.
- The web client already has phone layouts, checked in CI.

## Decided

The owner chose (2026-12-07): the control plane stays on the server; Swift for the Mac and the iPhone, sharing one
Swift package (after OpenClaw's `OpenClawKit`); Tauri for Windows, wrapping the web client (after hyprnote and
OpenClaw's Windows backup); the Mac and Windows side by side, the iPhone after. Electron was refused by the owner. The design is in the
issue that cites this note.
