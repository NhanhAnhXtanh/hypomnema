//! The tray icon: the Node's state and its actions first, then open the window, the Connection window, quit
//! (OpenClaw `apps/linux/src-tauri/src/tray.rs:84-89,227-258`: a status line, then the runtime's Start and Stop,
//! then Open, Connection Settings and Quit; cut to what the Mac app's menu bar shows, issue #2363). The menu is
//! made again when the Node's rows change, since a Tauri menu item cannot be hidden.

use crate::node_state::Row;
use tauri::menu::{Menu, MenuBuilder, MenuItemBuilder};
use tauri::tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent};
use tauri::{App, AppHandle, Manager, Wry};

const TRAY_ID: &str = "hypomnema";
const OPEN_ID: &str = "open";
const CONNECTION_ID: &str = "connection";
pub const QUIT_ID: &str = "quit";

/// An action's title with its first letter as its access key (`&`, Windows' menu mnemonic): each letter is unique
/// among the items shown at once (Stop and Start never are).
fn access_key(title: &str) -> String {
    format!("&{title}")
}

fn menu<M: Manager<Wry>>(manager: &M, rows: &[Row]) -> tauri::Result<Menu<Wry>> {
    let mut builder = MenuBuilder::new(manager);
    for (index, row) in rows.iter().enumerate() {
        builder = match row {
            // A text row shows an `&` of an error as itself, not as an access key.
            Row::Text(text) => builder.item(
                &MenuItemBuilder::with_id(format!("node-line-{index}"), text.replace('&', "&&"))
                    .enabled(false)
                    .build(manager)?,
            ),
            Row::Action { id, title } => builder.text(*id, access_key(title)),
        };
    }
    builder
        .separator()
        .text(OPEN_ID, access_key("Open Hypomnema"))
        .text(CONNECTION_ID, access_key("Connection…"))
        .separator()
        .text(QUIT_ID, access_key("Quit Hypomnema"))
        .build()
}

pub fn build(app: &App, rows: &[Row]) -> tauri::Result<()> {
    TrayIconBuilder::with_id(TRAY_ID)
        .icon(tauri::image::Image::from_bytes(include_bytes!(
            "../icons/32x32.png"
        ))?)
        .tooltip("Hypomnema")
        .menu(&menu(app, rows)?)
        .show_menu_on_left_click(false)
        .on_menu_event(|app, event| match event.id().as_ref() {
            OPEN_ID => crate::show_main(app),
            CONNECTION_ID => crate::show_connection(app),
            QUIT_ID => crate::quit(app),
            id => crate::node_action(app, id),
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

/// Shows the Node's new rows.
pub fn update(app: &AppHandle, rows: Vec<Row>) {
    let handle = app.clone();
    let _ = app.run_on_main_thread(move || {
        let Some(tray) = handle.tray_by_id(TRAY_ID) else {
            return;
        };
        match menu(&handle, &rows) {
            Ok(menu) => {
                let _ = tray.set_menu(Some(menu));
            }
            Err(error) => eprintln!("Could not show the Node's state in the tray: {error}"),
        }
    });
}
