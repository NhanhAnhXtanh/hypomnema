//! The tray icon: update notice, open the window, the Connection window, check for updates, quit
//! (OpenClaw `apps/linux/src-tauri/src/tray.rs:21-23,168-183,227-258`).

use crate::updates::Outcome;
use tauri::menu::{MenuBuilder, MenuItem};
use tauri::tray::{MouseButton, MouseButtonState, TrayIcon, TrayIconBuilder, TrayIconEvent};
use tauri::{App, AppHandle, Manager};

const UPDATE_NOTICE_ID: &str = "update-notice";
const OPEN_ID: &str = "open";
const CONNECTION_ID: &str = "connection";
const CHECK_UPDATES_ID: &str = "check-for-updates";
const QUIT_ID: &str = "quit";

pub struct TrayHandles {
    tray: TrayIcon<tauri::Wry>,
    update_notice: MenuItem<tauri::Wry>,
}

pub fn build(app: &App) -> tauri::Result<TrayHandles> {
    let update_notice =
        MenuItem::with_id(app, UPDATE_NOTICE_ID, "Up to date", false, None::<&str>)?;
    let menu = MenuBuilder::new(app)
        .item(&update_notice)
        .separator()
        .text(OPEN_ID, "Open Hypomnema")
        .text(CONNECTION_ID, "Connection…")
        .text(CHECK_UPDATES_ID, "Check for Updates…")
        .separator()
        .text(QUIT_ID, "Quit Hypomnema")
        .build()?;
    let tray = TrayIconBuilder::with_id("hypomnema")
        .icon(tauri::image::Image::from_bytes(include_bytes!(
            "../icons/32x32.png"
        ))?)
        .tooltip("Hypomnema")
        .menu(&menu)
        .show_menu_on_left_click(false)
        .on_menu_event(|app, event| match event.id().as_ref() {
            UPDATE_NOTICE_ID => crate::open_available_release(app),
            OPEN_ID => crate::show_main(app),
            CONNECTION_ID => crate::show_connection(app),
            CHECK_UPDATES_ID => crate::updates::spawn_check(app.clone(), true),
            QUIT_ID => app.exit(0),
            _ => {}
        })
        .on_tray_icon_event(|tray, event| {
            if matches!(
                event,
                TrayIconEvent::Click {
                    button: MouseButton::Left,
                    button_state: MouseButtonState::Up,
                    ..
                }
            ) {
                crate::show_main(tray.app_handle());
            }
        })
        .build(app)?;
    Ok(TrayHandles {
        tray,
        update_notice,
    })
}

pub fn set_checking(app: &AppHandle) {
    let handle = app.clone();
    if let Err(error) = app.run_on_main_thread(move || {
        if let Some(tray) = handle.try_state::<TrayHandles>() {
            let _ = tray.update_notice.set_text("Checking for updates…");
            let _ = tray.update_notice.set_enabled(false);
        }
    }) {
        eprintln!("Could not update tray status: {error}");
    }
}

pub fn refresh_update(app: &AppHandle, outcome: &Outcome) {
    let (label, enabled, tooltip) = match outcome {
        Outcome::UpdateAvailable { version, .. } => (
            format!("Hypomnema {version} is available…"),
            true,
            format!("Hypomnema — {version} available"),
        ),
        Outcome::UpToDate { current, .. } => (
            format!("Hypomnema {current} is up to date"),
            false,
            "Hypomnema".to_string(),
        ),
        Outcome::Error { .. } => (
            "Couldn't check for updates".to_string(),
            false,
            "Hypomnema".to_string(),
        ),
    };
    let handle = app.clone();
    if let Err(error) = app.run_on_main_thread(move || {
        if let Some(tray) = handle.try_state::<TrayHandles>() {
            let _ = tray.update_notice.set_text(label);
            let _ = tray.update_notice.set_enabled(enabled);
            let _ = tray.tray.set_tooltip(Some(tooltip));
        }
    }) {
        eprintln!("Could not refresh tray update notice: {error}");
    }
}
