//! The web session: signing in through the Client API, and keeping the session in the Windows credential store.
//!
//! The session is the control plane's own HttpOnly cookie (`internal/controlplane/clientapi/session.go`), taken
//! from `POST /api/v1/session` (`api/openapi.yaml`, CreateSession) and kept with the system's credential store, as
//! OpenClaw keeps its saved Gateways' credentials (`apps/linux/src-tauri/src/gateway_profiles.rs`, keyring).

use serde::{Deserialize, Serialize};
use std::time::Duration;
use url::Url;

const KEYRING_SERVICE: &str = "dev.hypomnema.windows";
const KEYRING_ACCOUNT: &str = "session";
const COOKIE_NAMES: [&str; 2] = ["__Host-hypomnema_session", "hypomnema_session"];

/// A signed-in session, as kept in the credential store.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Session {
    /// The server's origin; the cookie is set for its host alone.
    pub origin: String,
    pub cookie_name: String,
    pub cookie_value: String,
    /// When the cookie ends, in seconds since the Unix epoch.
    pub expires: Option<i64>,
}

impl Session {
    pub fn origin_url(&self) -> Result<Url, String> {
        Url::parse(&self.origin).map_err(|error| error.to_string())
    }

    pub fn cookie_header(&self) -> String {
        format!("{}={}", self.cookie_name, self.cookie_value)
    }
}

/// What a saved session turned out to be on start.
pub enum Check {
    Valid,
    /// The server no longer knows it (signed out, expired).
    Ended,
    Unreachable(String),
}

fn client() -> Result<reqwest::Client, String> {
    reqwest::Client::builder()
        .timeout(Duration::from_secs(20))
        .redirect(reqwest::redirect::Policy::none())
        .build()
        .map_err(|error| error.to_string())
}

pub async fn sign_in(server: &Url, username: &str, password: &str) -> Result<Session, String> {
    let endpoint = server
        .join("api/v1/session")
        .map_err(|error| error.to_string())?;
    let response = client()?
        .post(endpoint)
        .json(&serde_json::json!({ "username": username, "password": password }))
        .send()
        .await
        .map_err(|error| unreachable_message(server, &error))?;
    let status = response.status();
    if status == reqwest::StatusCode::NO_CONTENT {
        let cookies: Vec<String> = response
            .headers()
            .get_all(reqwest::header::SET_COOKIE)
            .iter()
            .filter_map(|value| value.to_str().ok().map(str::to_string))
            .collect();
        return session_from_cookies(server, &cookies)
            .ok_or_else(|| "The server signed you in but sent no Hypomnema session.".to_string());
    }
    let retry = response
        .headers()
        .get(reqwest::header::RETRY_AFTER)
        .and_then(|value| value.to_str().ok())
        .map(str::to_string);
    let message = response
        .json::<serde_json::Value>()
        .await
        .ok()
        .and_then(|body| {
            body.get("message")
                .and_then(|m| m.as_str())
                .map(str::to_string)
        });
    Err(match status.as_u16() {
        401 => "Wrong name or password.".to_string(),
        429 => match retry {
            Some(seconds) => format!("Too many wrong tries. Try again in {seconds} seconds."),
            None => "Too many wrong tries. Try again later.".to_string(),
        },
        code => match message {
            Some(message) => format!("The server refused the sign-in ({code}): {message}"),
            None => format!("The server refused the sign-in ({code}). Is this a Hypomnema server?"),
        },
    })
}

pub async fn check(session: &Session) -> Check {
    let Ok(origin) = session.origin_url() else {
        return Check::Ended;
    };
    let Ok(endpoint) = origin.join("api/v1/me") else {
        return Check::Ended;
    };
    let client = match client() {
        Ok(client) => client,
        Err(error) => return Check::Unreachable(error),
    };
    match client
        .get(endpoint)
        .header(reqwest::header::COOKIE, session.cookie_header())
        .send()
        .await
    {
        Ok(response) if response.status().is_success() => Check::Valid,
        Ok(response) if response.status() == reqwest::StatusCode::UNAUTHORIZED => Check::Ended,
        Ok(response) => Check::Unreachable(format!("{origin} answered {}.", response.status())),
        Err(error) => Check::Unreachable(unreachable_message(&origin, &error)),
    }
}

fn unreachable_message(server: &Url, error: &reqwest::Error) -> String {
    let origin = server.origin().ascii_serialization();
    if error.is_timeout() {
        format!("{origin} did not answer in time.")
    } else if error.is_connect() {
        format!("Could not reach {origin}. Check the address and your network.")
    } else {
        format!("Could not reach {origin}: {error}")
    }
}

/// The session among a sign-in's Set-Cookie headers.
pub fn session_from_cookies(server: &Url, headers: &[String]) -> Option<Session> {
    headers.iter().find_map(|header| {
        let cookie = cookie::Cookie::parse(header.as_str()).ok()?;
        if !COOKIE_NAMES.contains(&cookie.name()) || cookie.value().is_empty() {
            return None;
        }
        Some(Session {
            origin: server.origin().ascii_serialization(),
            cookie_name: cookie.name().to_string(),
            cookie_value: cookie.value().to_string(),
            expires: cookie.expires_datetime().map(|at| at.unix_timestamp()),
        })
    })
}

fn entry() -> Result<keyring::Entry, String> {
    keyring::Entry::new(KEYRING_SERVICE, KEYRING_ACCOUNT).map_err(credential_error)
}

pub fn load() -> Result<Option<Session>, String> {
    match entry()?.get_password() {
        Ok(saved) => Ok(serde_json::from_str(&saved).ok()),
        Err(keyring::Error::NoEntry) => Ok(None),
        Err(error) => Err(credential_error(error)),
    }
}

pub fn save(session: &Session) -> Result<(), String> {
    let saved = serde_json::to_string(session).map_err(|error| error.to_string())?;
    entry()?.set_password(&saved).map_err(credential_error)
}

pub fn forget() -> Result<(), String> {
    match entry()?.delete_credential() {
        Ok(()) | Err(keyring::Error::NoEntry) => Ok(()),
        Err(error) => Err(credential_error(error)),
    }
}

// A store's error can carry the secret's bytes; say only what kind of failure it was, as OpenClaw does
// (`gateway_profiles.rs`, credential_error).
fn credential_error(error: keyring::Error) -> String {
    match error {
        keyring::Error::NoStorageAccess(_) | keyring::Error::NoDefaultStore => {
            "The Windows credential store is unavailable.".to_string()
        }
        _ => "Could not use the Windows credential store.".to_string(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn takes_the_secure_session_cookie_for_the_servers_origin() {
        let server = Url::parse("https://zm.example.com/").unwrap();
        let session = session_from_cookies(
            &server,
            &[
                "other=1; Path=/".to_string(),
                "__Host-hypomnema_session=s3cr3t; Path=/; Expires=Wed, 06 Jan 2027 10:00:00 GMT; HttpOnly; Secure; SameSite=Lax"
                    .to_string(),
            ],
        )
        .unwrap();
        assert_eq!(session.origin, "https://zm.example.com");
        assert_eq!(session.cookie_name, "__Host-hypomnema_session");
        assert_eq!(session.cookie_value, "s3cr3t");
        assert_eq!(session.expires, Some(1_799_229_600));
        assert_eq!(session.cookie_header(), "__Host-hypomnema_session=s3cr3t");
    }

    #[test]
    fn takes_the_plain_cookie_of_a_loopback_server() {
        let server = Url::parse("http://127.0.0.1:8080/").unwrap();
        let session = session_from_cookies(
            &server,
            &["hypomnema_session=abc; Path=/; HttpOnly".to_string()],
        )
        .unwrap();
        assert_eq!(session.origin, "http://127.0.0.1:8080");
        assert_eq!(session.expires, None);
    }

    #[test]
    fn ignores_other_and_cleared_cookies() {
        let server = Url::parse("https://zm.example.com/").unwrap();
        assert!(session_from_cookies(&server, &["session=abc".to_string()]).is_none());
        assert!(
            session_from_cookies(&server, &["hypomnema_session=; Max-Age=0".to_string()]).is_none()
        );
    }

    #[test]
    fn a_saved_session_round_trips() {
        let session = Session {
            origin: "https://zm.example.com".to_string(),
            cookie_name: "__Host-hypomnema_session".to_string(),
            cookie_value: "v".to_string(),
            expires: Some(1),
        };
        let saved = serde_json::to_string(&session).unwrap();
        assert_eq!(serde_json::from_str::<Session>(&saved).unwrap(), session);
    }
}
