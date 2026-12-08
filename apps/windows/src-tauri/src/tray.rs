//! The tray icon: open the window, the Connection window, quit (OpenClaw `apps/linux/src-tauri/src/tray.rs:227-258`,
//! cut to Open, Connection Settings and Quit).

use tauri::menu::MenuBuilder;
use tauri::tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent};
use tauri::App;

const OPEN_ID: &str = "open";
const CONNECTION_ID: &str = "connection";
const QUIT_ID: &str = "quit";

pub fn build(app: &App) -> tauri::Result<()> {
    let menu = MenuBuilder::new(app)
        .text(OPEN_ID, "Open Hypomnema")
        .text(CONNECTION_ID, "Connection…")
        .separator()
        .text(QUIT_ID, "Quit Hypomnema")
        .build()?;
    TrayIconBuilder::with_id("hypomnema")
        .icon(tauri::image::Image::from_bytes(include_bytes!(
            "../icons/32x32.png"
        ))?)
        .tooltip("Hypomnema")
        .menu(&menu)
        .show_menu_on_left_click(false)
        .on_menu_event(|app, event| match event.id().as_ref() {
            OPEN_ID => crate::show_main(app),
            CONNECTION_ID => crate::show_connection(app),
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
    Ok(())
}
