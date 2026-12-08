//! Notify-only update check for the Windows app: reads GitHub Releases across pages (the `Link`
//! header) for the newest stable `windows-v*` tag, at most once every 12 hours unless asked from
//! the tray or About tab, and opens the release page in the browser. Nothing is downloaded or
//! installed (learned from look `apps/macos/look-app/Support/UpdateChecker.swift:7-12,32`; desktop
//! releases use their own tag prefix and are never marked latest, as OpenClaw keeps Windows off
//! `/releases/latest`, `apps/linux/src-tauri/src/updater/builder.rs:9-10`).

use serde::{Deserialize, Serialize};
use std::future::Future;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use std::time::{Duration, SystemTime, UNIX_EPOCH};
use tauri::{AppHandle, Manager};
use url::Url;

pub const TAG_PREFIX: &str = "windows-v";
pub const RELEASES_URL: &str =
    "https://api.github.com/repos/kl3inIT/hypomnema/releases?per_page=100";
pub const CHECK_INTERVAL_SECS: u64 = 12 * 60 * 60;
const MAX_PAGES: usize = 20;

#[derive(Clone, Debug, PartialEq, Eq, Deserialize, Serialize)]
pub struct Release {
    pub tag_name: String,
    pub html_url: String,
    #[serde(default)]
    pub draft: bool,
    #[serde(default)]
    pub prerelease: bool,
}

impl Release {
    pub fn version(&self) -> &str {
        self.tag_name
            .strip_prefix(TAG_PREFIX)
            .unwrap_or(&self.tag_name)
    }

    pub fn release_url(&self) -> Option<Url> {
        let url = Url::parse(&self.html_url).ok()?;
        matches!(url.scheme(), "https" | "http").then_some(url)
    }
}

pub struct Page {
    pub status: u16,
    pub body: Vec<u8>,
    pub link: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum Outcome {
    UpToDate {
        current: String,
        message: String,
    },
    UpdateAvailable {
        current: String,
        version: String,
        url: String,
        message: String,
    },
    Error {
        detail: String,
        message: String,
    },
}

impl Outcome {
    pub fn up_to_date(current: impl Into<String>) -> Self {
        let current = current.into();
        let message = format!("Hypomnema {current} is the latest version.");
        Self::UpToDate { current, message }
    }

    pub fn update_available(
        current: impl Into<String>,
        version: impl Into<String>,
        url: impl Into<String>,
    ) -> Self {
        let current = current.into();
        let version = version.into();
        let url = url.into();
        let message = format!("Hypomnema {version} is available. You have {current}.");
        Self::UpdateAvailable {
            current,
            version,
            url,
            message,
        }
    }

    pub fn error(detail: impl Into<String>) -> Self {
        let detail = detail.into();
        let message = if detail.is_empty() {
            "Couldn't check for updates.".to_string()
        } else {
            format!("Couldn't check for updates: {detail}")
        };
        Self::Error { detail, message }
    }
}

#[derive(Default)]
pub struct UpdateState {
    checking: AtomicBool,
    latest: Mutex<Option<Outcome>>,
}

impl UpdateState {
    pub fn latest(&self) -> Option<Outcome> {
        self.latest.lock().expect("update state").clone()
    }

    pub fn available_url(&self) -> Option<Url> {
        match self.latest.lock().expect("update state").as_ref() {
            Some(Outcome::UpdateAvailable { url, .. }) => {
                let parsed = Url::parse(url).ok()?;
                matches!(parsed.scheme(), "https" | "http").then_some(parsed)
            }
            _ => None,
        }
    }
}

struct CheckingGuard<'a>(&'a AtomicBool);

impl Drop for CheckingGuard<'_> {
    fn drop(&mut self) {
        self.0.store(false, Ordering::SeqCst);
    }
}

/// Numeric dotted-version comparison, "1.10.0" > "1.9.0"; missing or non-numeric parts count as 0
/// (look `UpdateChecker.swift`, `isVersion(_:newerThan:)`).
pub fn is_version_newer(lhs: &str, rhs: &str) -> bool {
    let parse = |version: &str| -> Vec<u64> {
        version
            .split('.')
            .map(|part| {
                let digits: String = part.chars().take_while(char::is_ascii_digit).collect();
                digits.parse::<u64>().unwrap_or(0)
            })
            .collect()
    };
    let a = parse(lhs);
    let b = parse(rhs);
    let count = a.len().max(b.len());
    for index in 0..count {
        let x = a.get(index).copied().unwrap_or(0);
        let y = b.get(index).copied().unwrap_or(0);
        if x != y {
            return x > y;
        }
    }
    false
}

/// The newest stable `windows-v*` release newer than `current`, if any.
pub fn newer<'a>(current: &str, releases: &'a [Release]) -> Option<&'a Release> {
    let mut best: Option<&'a Release> = None;
    for release in releases {
        if !release.tag_name.starts_with(TAG_PREFIX) || release.draft || release.prerelease {
            continue;
        }
        if release.release_url().is_none() {
            continue;
        }
        if !is_version_newer(release.version(), current) {
            continue;
        }
        if best.is_none_or(|prev| is_version_newer(release.version(), prev.version())) {
            best = Some(release);
        }
    }
    best
}

/// The `rel="next"` target from a GitHub Releases `Link` header, kept to the same origin.
pub fn next_page_url(link_header: Option<&str>, current: &Url) -> Option<Url> {
    let header = link_header?;
    for entry in header.split(',') {
        let mut parts = entry.split(';').map(str::trim);
        let target = parts.next()?;
        if !target.starts_with('<') || !target.ends_with('>') {
            continue;
        }
        let is_next = parts.any(|param| {
            let lower = param.to_ascii_lowercase();
            lower == "rel=\"next\"" || lower == "rel=next"
        });
        if !is_next {
            continue;
        }
        let raw = &target[1..target.len() - 1];
        let parsed = Url::parse(raw).ok()?;
        if matches!(parsed.scheme(), "https" | "http") && parsed.origin() == current.origin() {
            return Some(parsed);
        }
        return None;
    }
    None
}

pub fn should_check(last_check_epoch: Option<u64>, now_epoch: u64, force: bool) -> bool {
    if force {
        return true;
    }
    match last_check_epoch {
        Some(last) if last > 0 => now_epoch.saturating_sub(last) >= CHECK_INTERVAL_SECS,
        _ => true,
    }
}

/// Checks GitHub Releases starting at `first_url`, following `Link` `rel="next"` headers across
/// pages up to `max_pages`.
pub async fn check_with<F, Fut>(
    current: &str,
    first_url: Url,
    max_pages: usize,
    mut fetch: F,
) -> Outcome
where
    F: FnMut(Url) -> Fut,
    Fut: Future<Output = Result<Page, String>>,
{
    let mut next_url = Some(first_url);
    let mut pages = 0;
    let mut all = Vec::new();

    while let Some(url) = next_url {
        if pages >= max_pages {
            break;
        }
        pages += 1;
        let page = match fetch(url.clone()).await {
            Ok(page) => page,
            Err(detail) => return Outcome::error(detail),
        };
        if page.status != 200 {
            return Outcome::error(format!("HTTP {}", page.status));
        }
        let releases: Vec<Release> = match serde_json::from_slice(&page.body) {
            Ok(releases) => releases,
            Err(error) => return Outcome::error(error.to_string()),
        };
        all.extend(releases);
        next_url = next_page_url(page.link.as_deref(), &url);
    }

    match newer(current, &all) {
        Some(release) => Outcome::update_available(current, release.version(), &release.html_url),
        None => Outcome::up_to_date(current),
    }
}

fn now_epoch() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_secs())
        .unwrap_or(0)
}

fn last_check_path(app: &AppHandle) -> Option<PathBuf> {
    app.path()
        .app_local_data_dir()
        .ok()
        .map(|dir| dir.join("update-last-check"))
}

fn read_last_check(path: &Path) -> Option<u64> {
    std::fs::read_to_string(path).ok()?.trim().parse().ok()
}

fn write_last_check(path: &Path, epoch: u64) {
    if let Some(parent) = path.parent() {
        let _ = std::fs::create_dir_all(parent);
    }
    let _ = std::fs::write(path, epoch.to_string());
}

fn releases_url() -> Result<Url, String> {
    let raw = std::env::var("HYPOMNEMA_RELEASES_URL").unwrap_or_else(|_| RELEASES_URL.to_string());
    Url::parse(&raw).map_err(|error| error.to_string())
}

pub async fn check(app: &AppHandle, force: bool) -> Option<Outcome> {
    let state = app.state::<UpdateState>();
    if state
        .checking
        .compare_exchange(false, true, Ordering::SeqCst, Ordering::SeqCst)
        .is_err()
    {
        return if force { state.latest() } else { None };
    }
    let _guard = CheckingGuard(&state.checking);

    let path = last_check_path(app);
    let now = now_epoch();
    let last = path.as_deref().and_then(read_last_check);
    if !should_check(last, now, force) {
        return None;
    }

    if force {
        crate::tray::set_checking(app);
    }

    let current = app.package_info().version.to_string();
    let first_url = match releases_url() {
        Ok(url) => url,
        Err(detail) => {
            let outcome = Outcome::error(detail);
            *state.latest.lock().expect("update state") = Some(outcome.clone());
            crate::tray::refresh_update(app, &outcome);
            return Some(outcome);
        }
    };

    let client = match reqwest::Client::builder()
        .timeout(Duration::from_secs(15))
        .user_agent(format!("hypomnema-windows/{current}"))
        .build()
    {
        Ok(client) => client,
        Err(error) => {
            let outcome = Outcome::error(error.to_string());
            *state.latest.lock().expect("update state") = Some(outcome.clone());
            crate::tray::refresh_update(app, &outcome);
            return Some(outcome);
        }
    };

    let outcome = check_with(&current, first_url, MAX_PAGES, |url| {
        let client = client.clone();
        async move {
            let response = client
                .get(url)
                .header(reqwest::header::ACCEPT, "application/vnd.github+json")
                .send()
                .await
                .map_err(|error| error.to_string())?;
            let status = response.status().as_u16();
            let link = response
                .headers()
                .get(reqwest::header::LINK)
                .and_then(|value| value.to_str().ok())
                .map(str::to_string);
            let body = response
                .bytes()
                .await
                .map_err(|error| error.to_string())?
                .to_vec();
            Ok(Page { status, body, link })
        }
    })
    .await;

    if matches!(
        outcome,
        Outcome::UpToDate { .. } | Outcome::UpdateAvailable { .. }
    ) {
        if let Some(path) = path.as_deref() {
            write_last_check(path, now_epoch());
        }
    }

    *state.latest.lock().expect("update state") = Some(outcome.clone());
    crate::tray::refresh_update(app, &outcome);
    Some(outcome)
}

pub fn spawn_check(app: AppHandle, force: bool) {
    tauri::async_runtime::spawn(async move {
        let _ = check(&app, force).await;
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashMap;

    #[test]
    fn versions_compare_by_number() {
        assert!(is_version_newer("1.10.0", "1.9.0"));
        assert!(!is_version_newer("1.0", "1.0.0"));
        assert!(!is_version_newer("0.9", "1.0"));
        assert!(is_version_newer("0.2.0", "0.1.0"));
    }

    #[test]
    fn newest_stable_release_chosen_across_pages() {
        let base = "https://api.github.com/repos/kl3inIT/hypomnema/releases";
        let page1 = Url::parse(&format!("{base}?per_page=100")).unwrap();
        let page2 = Url::parse(&format!("{base}?per_page=100&page=2")).unwrap();
        let page3 = Url::parse(&format!("{base}?per_page=100&page=3")).unwrap();

        let mut pages = HashMap::new();
        pages.insert(
            page1.clone(),
            (
                200u16,
                serde_json::json!([
                    {
                        "tag_name": "v0.9.183",
                        "html_url": "https://github.com/kl3inIT/hypomnema/releases/tag/v0.9.183",
                        "draft": false,
                        "prerelease": false
                    },
                    {
                        "tag_name": "mac-v0.9.0",
                        "html_url": "https://github.com/kl3inIT/hypomnema/releases/tag/mac-v0.9.0",
                        "draft": false,
                        "prerelease": false
                    },
                    {
                        "tag_name": "windows-v0.2.0",
                        "html_url": "https://github.com/kl3inIT/hypomnema/releases/tag/windows-v0.2.0",
                        "draft": false,
                        "prerelease": false
                    }
                ])
                .to_string(),
                Some(format!("<{page2}>; rel=\"next\", <{page3}>; rel=\"last\"")),
            ),
        );
        pages.insert(
            page2.clone(),
            (
                200u16,
                serde_json::json!([
                    {
                        "tag_name": "windows-v0.10.0",
                        "html_url": "https://github.com/kl3inIT/hypomnema/releases/tag/windows-v0.10.0",
                        "draft": false,
                        "prerelease": false
                    },
                    {
                        "tag_name": "windows-v0.99.0",
                        "html_url": "https://github.com/kl3inIT/hypomnema/releases/tag/windows-v0.99.0",
                        "draft": false,
                        "prerelease": true
                    }
                ])
                .to_string(),
                Some(format!("<{page1}>; rel=\"prev\", <{page3}>; rel=\"next\"")),
            ),
        );
        pages.insert(
            page3,
            (
                200u16,
                serde_json::json!([
                    {
                        "tag_name": "windows-v0.50.0",
                        "html_url": "https://github.com/kl3inIT/hypomnema/releases/tag/windows-v0.50.0",
                        "draft": true,
                        "prerelease": false
                    },
                    {
                        "tag_name": "windows-v0.1.0",
                        "html_url": "https://github.com/kl3inIT/hypomnema/releases/tag/windows-v0.1.0",
                        "draft": false,
                        "prerelease": false
                    }
                ])
                .to_string(),
                Some(format!("<{page2}>; rel=\"prev\"")),
            ),
        );

        let fetch = |url: Url| {
            let entry = pages.get(&url).cloned();
            async move {
                match entry {
                    Some((status, body, link)) => Ok(Page {
                        status,
                        body: body.into_bytes(),
                        link,
                    }),
                    None => Ok(Page {
                        status: 404,
                        body: Vec::new(),
                        link: None,
                    }),
                }
            }
        };

        let outcome =
            tauri::async_runtime::block_on(check_with("0.1.0", page1.clone(), 20, fetch));
        assert_eq!(
            outcome,
            Outcome::update_available(
                "0.1.0",
                "0.10.0",
                "https://github.com/kl3inIT/hypomnema/releases/tag/windows-v0.10.0",
            )
        );

        let up_to_date = tauri::async_runtime::block_on(check_with("0.10.0", page1, 20, fetch));
        assert_eq!(up_to_date, Outcome::up_to_date("0.10.0"));
    }

    #[test]
    fn errors_are_reported() {
        let url = Url::parse(RELEASES_URL).unwrap();

        let http_err =
            tauri::async_runtime::block_on(check_with("0.1.0", url.clone(), 20, |_| async {
                Ok(Page {
                    status: 503,
                    body: Vec::new(),
                    link: None,
                })
            }));
        assert_eq!(http_err, Outcome::error("HTTP 503"));

        let net_err =
            tauri::async_runtime::block_on(check_with("0.1.0", url.clone(), 20, |_| async {
                Err("offline".to_string())
            }));
        assert_eq!(net_err, Outcome::error("offline"));

        let bad_json =
            tauri::async_runtime::block_on(check_with("0.1.0", url.clone(), 20, |_| async {
                Ok(Page {
                    status: 200,
                    body: b"not-json".to_vec(),
                    link: None,
                })
            }));
        assert!(matches!(bad_json, Outcome::Error { .. }));

        let base = "https://api.github.com/repos/kl3inIT/hypomnema/releases";
        let page2 = Url::parse(&format!("{base}?page=2")).unwrap();
        let page2_err =
            tauri::async_runtime::block_on(check_with("0.1.0", url.clone(), 20, |u| {
                let page2 = page2.clone();
                let first = url.clone();
                async move {
                    if u == first {
                        Ok(Page {
                            status: 200,
                            body: b"[]".to_vec(),
                            link: Some(format!("<{page2}>; rel=\"next\"")),
                        })
                    } else {
                        Ok(Page {
                            status: 500,
                            body: Vec::new(),
                            link: None,
                        })
                    }
                }
            }));
        assert_eq!(page2_err, Outcome::error("HTTP 500"));
    }

    #[test]
    fn next_page_url_keeps_same_origin_and_next_rel() {
        let base = "https://api.github.com/repos/kl3inIT/hypomnema/releases";
        let origin = Url::parse(RELEASES_URL).unwrap();
        let prev_only = format!("<{base}?page=1>; rel=\"prev\"");
        let both = format!("<{base}?page=1>; rel=\"prev\", <{base}?page=2>; rel=\"next\"");
        let expected = Url::parse(&format!("{base}?page=2")).unwrap();
        assert_eq!(next_page_url(None, &origin), None);
        assert_eq!(next_page_url(Some(&prev_only), &origin), None);
        assert_eq!(
            next_page_url(
                Some("<https://evil.example/releases?page=2>; rel=\"next\""),
                &origin,
            ),
            None
        );
        assert_eq!(next_page_url(Some(&both), &origin), Some(expected));
    }

    #[test]
    fn max_pages_caps_pagination() {
        let base = "https://api.github.com/repos/kl3inIT/hypomnema/releases";
        let page1 = Url::parse(&format!("{base}?page=1")).unwrap();
        let page2 = Url::parse(&format!("{base}?page=2")).unwrap();
        let outcome = tauri::async_runtime::block_on(check_with("0.1.0", page1, 1, |_| {
            let page2 = page2.clone();
            async move {
                Ok(Page {
                    status: 200,
                    body: b"[]".to_vec(),
                    link: Some(format!("<{page2}>; rel=\"next\"")),
                })
            }
        }));
        assert_eq!(outcome, Outcome::up_to_date("0.1.0"));
    }

    #[test]
    fn throttle_respects_12_hour_interval_and_force() {
        assert!(should_check(None, 1_000, false));
        assert!(!should_check(
            Some(1_000),
            1_000 + CHECK_INTERVAL_SECS - 1,
            false
        ));
        assert!(should_check(
            Some(1_000),
            1_000 + CHECK_INTERVAL_SECS,
            false
        ));
        assert!(should_check(Some(1_000), 1_001, true));
    }
}
