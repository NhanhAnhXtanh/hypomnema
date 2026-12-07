# Windows app

- Native (`src-tauri`) owns the connection page (`ui/`), the session in the Windows credential store and its
  WebView2 cookie (`src/session.rs`, `src/webview2.rs`), the link policy (`src/navigation.rs`) and the tray.
- The server's web client (`web/`) owns every product screen and setting. Add none to `ui/` or to Rust; the app
  reaches the control plane only through the Client API, as `web/` does.
- The server's pages get no Tauri command: `capabilities/connection.json` grants `resume` and `sign_in` to the
  bundled page alone. A new command is declared in `build.rs` and granted there, never to a remote origin.
- Run from `apps/windows/src-tauri`. Build: `cargo build`. Test: `cargo test`. Lint:
  `cargo clippy --all-targets -- -D warnings`. Format: `cargo fmt --check`. The installer:
  `npx --yes @tauri-apps/cli@2.13.0 build --ci`. All of them need Windows; on Linux, `cargo check --target
  x86_64-pc-windows-msvc` checks types only. CI's `Windows app` job runs all of these.
- Screenshots: CI's smoke test (`tests/smoke.mjs`, run by `.github/workflows/ci.yml` `Windows app`) drives the built
  app over WebView2's DevTools port and saves each step's PNG to the `hypomnema-windows-screenshots` artifact; add a
  step there for a changed screen. Elevated processes ignore `WEBVIEW2_*` variables, so CI turns the port on with
  the machine-wide WebView2 policy key.
- Never run the app's tests or the smoke test against the production control plane (`hypomnema.vadan.app`) or a
  real account: use `tests/fake-server.mjs` on localhost.
