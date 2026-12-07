#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

//! Hypomnema for Windows: a window on the server's web client, a tray icon, and a connection page.
//!
//! The app bundles only its connection page; the product's UI is always the server's, reached as `web/` reaches
//! it, through the Client API and its session cookie. Laid out after OpenClaw's Tauri app
//! (`apps/linux/src-tauri`): a remote dashboard in the main webview, a tray with Open and Quit, and a window
//! that hides on close.

mod navigation;
mod server;
mod session;
mod tray;
#[cfg(target_os = "windows")]
mod webview2;

use navigation::{Decision, NewWindow, Policy};
use serde::Serialize;
use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;
use tauri::webview::NewWindowResponse;
use tauri::{AppHandle, Manager, WebviewUrl, WebviewWindowBuilder};
use tauri_plugin_opener::OpenerExt;
use url::Url;

pub const MAIN: &str = "main";
const SIGN_IN_PREFIX: &str = "sign-in-";

#[derive(Default)]
struct AppState {
    /// Each window's navigation policy, by its label.
    policies: Mutex<HashMap<String, Policy>>,
    sign_in_windows: AtomicU64,
}

impl AppState {
    fn server(&self) -> Option<Url> {
        self.policies
            .lock()
            .expect("policies")
            .get(MAIN)
            .and_then(|policy| policy.server.clone())
    }
}

fn open_external(app: &AppHandle, url: &Url) {
    if app.opener().open_url(url.as_str(), None::<&str>).is_err() {
        eprintln!("Could not open a link in the default browser.");
    }
}

fn navigation_allowed(app: &AppHandle, label: &str, url: &Url) -> bool {
    let decision = app
        .state::<AppState>()
        .policies
        .lock()
        .expect("policies")
        .entry(label.to_string())
        .or_default()
        .navigation(url);
    match decision {
        Decision::Allow => true,
        Decision::OpenExternal => {
            open_external(app, url);
            false
        }
        Decision::Deny => false,
    }
}

fn new_window_requested(app: &AppHandle, url: Url) -> NewWindowResponse<tauri::Wry> {
    let server = app.state::<AppState>().server();
    match navigation::new_window(server.as_ref(), &url) {
        NewWindow::SignIn => {
            if let Some(server) = server {
                if let Err(error) = open_sign_in_window(app, server, url) {
                    eprintln!("Could not open the sign-in window: {error}");
                }
            }
        }
        NewWindow::OpenExternal => open_external(app, &url),
        NewWindow::Deny => {}
    }
    NewWindowResponse::Deny
}

fn window_builder<'a>(
    app: &'a AppHandle,
    label: &str,
    url: WebviewUrl,
) -> WebviewWindowBuilder<'a, tauri::Wry, AppHandle> {
    let navigation_app = app.clone();
    let navigation_label = label.to_string();
    let new_window_app = app.clone();
    WebviewWindowBuilder::new(app, label, url)
        .on_navigation(move |url| navigation_allowed(&navigation_app, &navigation_label, url))
        .on_new_window(move |url, _| new_window_requested(&new_window_app, url))
}

/// A window of its own for a sign-in that comes back to the server, as a browser opens target=_blank: the
/// main window's page keeps waiting for it, and the window shares the session cookie.
fn open_sign_in_window(app: &AppHandle, server: Url, url: Url) -> tauri::Result<()> {
    let state = app.state::<AppState>();
    let label = format!(
        "{SIGN_IN_PREFIX}{}",
        state.sign_in_windows.fetch_add(1, Ordering::Relaxed)
    );
    state
        .policies
        .lock()
        .expect("policies")
        .insert(label.clone(), Policy::returning_to(server));
    window_builder(app, &label, WebviewUrl::External(url))
        .title("Sign in")
        .inner_size(720.0, 800.0)
        .build()?;
    Ok(())
}

fn open_main(app: &AppHandle, session: &session::Session) -> Result<(), String> {
    let origin = session.origin_url()?;
    app.state::<AppState>()
        .policies
        .lock()
        .expect("policies")
        .insert(MAIN.to_string(), Policy::showing(origin));
    let window = app
        .get_webview_window(MAIN)
        .ok_or("The main window is gone.")?;
    #[cfg(target_os = "windows")]
    {
        webview2::open_signed_in(&window, session)
    }
    #[cfg(not(target_os = "windows"))]
    {
        let _ = window;
        Err("Only the Windows build sets the session cookie.".to_string())
    }
}

#[derive(Serialize)]
struct Resumed {
    /// The saved server, to fill the address in.
    server: Option<String>,
    /// Why the saved session did not open.
    problem: Option<String>,
    /// The window is on its way to the server.
    opened: bool,
}

/// Opens the saved session, when there is one the server still knows.
#[tauri::command]
async fn resume(app: AppHandle) -> Resumed {
    let saved = match session::load() {
        Ok(Some(saved)) => saved,
        Ok(None) => {
            return Resumed {
                server: None,
                problem: None,
                opened: false,
            }
        }
        Err(problem) => {
            return Resumed {
                server: None,
                problem: Some(problem),
                opened: false,
            }
        }
    };
    let server = Some(saved.origin.clone());
    let problem = match session::check(&saved).await {
        session::Check::Valid => match open_main(&app, &saved) {
            Ok(()) => {
                return Resumed {
                    server,
                    problem: None,
                    opened: true,
                }
            }
            Err(problem) => problem,
        },
        session::Check::Ended => {
            let _ = session::forget();
            "Your session on this server ended. Sign in again.".to_string()
        }
        session::Check::Unreachable(problem) => problem,
    };
    Resumed {
        server,
        problem: Some(problem),
        opened: false,
    }
}

#[tauri::command]
async fn sign_in(
    app: AppHandle,
    server: String,
    username: String,
    password: String,
) -> Result<(), String> {
    let server = server::normalize(&server)?;
    let session = session::sign_in(&server, &username, &password).await?;
    session::save(&session)?;
    open_main(&app, &session)
}

fn show_main(app: &AppHandle) {
    if let Some(window) = app.get_webview_window(MAIN) {
        let _ = window.show();
        let _ = window.unminimize();
        let _ = window.set_focus();
    }
}

fn main() {
    tauri::Builder::default()
        // A second launch shows the running app's window instead of a second tray icon.
        .plugin(tauri_plugin_single_instance::init(|app, _, _| {
            show_main(app)
        }))
        .plugin(tauri_plugin_opener::init())
        .manage(AppState::default())
        .invoke_handler(tauri::generate_handler![resume, sign_in])
        .setup(|app| {
            window_builder(app.handle(), MAIN, WebviewUrl::App("index.html".into()))
                .title("Hypomnema")
                .inner_size(1200.0, 800.0)
                .min_inner_size(720.0, 520.0)
                .center()
                .build()?;
            tray::build(app)?;
            Ok(())
        })
        .on_window_event(|window, event| match event {
            // Closing the window keeps the app in the tray (OpenClaw main.rs, CloseRequested).
            tauri::WindowEvent::CloseRequested { api, .. } if window.label() == MAIN => {
                api.prevent_close();
                let _ = window.hide();
            }
            tauri::WindowEvent::Destroyed if window.label().starts_with(SIGN_IN_PREFIX) => {
                window
                    .app_handle()
                    .state::<AppState>()
                    .policies
                    .lock()
                    .expect("policies")
                    .remove(window.label());
            }
            _ => {}
        })
        .run(tauri::generate_context!())
        .expect("Hypomnema failed to start");
}
