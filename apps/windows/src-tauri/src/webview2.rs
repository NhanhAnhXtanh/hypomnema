//! Setting the session cookie in WebView2 and opening the server.
//!
//! The session cookie is HttpOnly, so no page script can set it (OpenClaw's Tauri app injects its auth through
//! an initialization script, `apps/linux/src-tauri/src/main.rs:83-119`, which this cookie rules out); WebView2's
//! cookie manager (`ICoreWebView2_2::CookieManager`) sets it natively. A domain without a leading dot makes it
//! a host-only cookie: it is sent to the server's host and to no other.

use crate::session::Session;
use tauri::WebviewWindow;
use webview2_com::Microsoft::Web::WebView2::Win32::{
    ICoreWebView2_2, COREWEBVIEW2_COOKIE_SAME_SITE_KIND_LAX,
};
use windows_core::{Interface, HSTRING, PCWSTR};

pub fn open_signed_in(webview: &WebviewWindow, session: &Session) -> Result<(), String> {
    let origin = session.origin_url()?;
    let host = origin
        .host_str()
        .ok_or("The server has no host.")?
        .to_string();
    let secure = origin.scheme() == "https";
    let session = session.clone();
    let (done, result) = std::sync::mpsc::channel();
    webview
        .with_webview(move |platform| {
            let outcome = (|| -> windows_core::Result<()> {
                // SAFETY: WebView2's COM objects are used on the webview's own thread, where with_webview runs.
                unsafe {
                    let core = platform.controller().CoreWebView2()?;
                    let manager = core.cast::<ICoreWebView2_2>()?.CookieManager()?;
                    let name = HSTRING::from(session.cookie_name.as_str());
                    let value = HSTRING::from(session.cookie_value.as_str());
                    let domain = HSTRING::from(host.as_str());
                    let path = HSTRING::from("/");
                    let cookie = manager.CreateCookie(
                        PCWSTR(name.as_ptr()),
                        PCWSTR(value.as_ptr()),
                        PCWSTR(domain.as_ptr()),
                        PCWSTR(path.as_ptr()),
                    )?;
                    cookie.SetIsHttpOnly(true)?;
                    cookie.SetIsSecure(secure)?;
                    cookie.SetSameSite(COREWEBVIEW2_COOKIE_SAME_SITE_KIND_LAX)?;
                    if let Some(expires) = session.expires {
                        cookie.SetExpires(expires as f64)?;
                    }
                    manager.AddOrUpdateCookie(&cookie)?;
                    let target = HSTRING::from(origin.as_str());
                    core.Navigate(PCWSTR(target.as_ptr()))?;
                }
                Ok(())
            })();
            let _ = done.send(outcome.map_err(|error| error.message().to_string()));
        })
        .map_err(|error| error.to_string())?;
    result
        .recv()
        .map_err(|_| "The window closed before the server opened.".to_string())?
}
