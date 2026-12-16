//! Antigravity's local sidecar bridge (`~/.local/state/antigravity-hex/service.json`),
//! as the router uses it. Sessions carry the `ag:<conversation_id>` prefix inside Hex's
//! router so they never collide with OpenCode's `ses_…` IDs; `ag:new` creates a fresh
//! conversation on send.

use std::fmt;
use std::path::Path;
use std::time::Duration;

use anyhow::{Context, Result, anyhow, bail, ensure};
use serde::Deserialize;

use crate::bundle::load_bundle;
use crate::opencode::Posted;
use crate::routing::smart::Candidate;

/// Prefix distinguishing Antigravity conversations from OpenCode's `ses_…` IDs.
pub const PREFIX: &str = "ag:";
/// Virtual destination ID that creates a brand-new Antigravity conversation on send.
pub const NEW_CHAT_ID: &str = "ag:new";
/// User-visible label for [`NEW_CHAT_ID`].
pub const NEW_CHAT_TITLE: &str = "New Antigravity chat";

const LIST_LIMIT: usize = 50;
const SEND_TIMEOUT: Duration = Duration::from_secs(30);

/// HTTP error returned by the Antigravity sidecar bridge, carrying status for retry logic.
#[derive(Debug)]
pub struct HttpError {
    pub status: u16,
    pub path: String,
    pub message: String,
}

impl fmt::Display for HttpError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        if self.message.is_empty() {
            write!(f, "Antigravity {} returned HTTP {}", self.path, self.status)
        } else {
            write!(
                f,
                "Antigravity {} returned HTTP {}: {}",
                self.path, self.status, self.message
            )
        }
    }
}

impl std::error::Error for HttpError {}

/// Extracts an HTTP status from an Antigravity error chain, if any.
pub fn http_status(err: &anyhow::Error) -> Option<u16> {
    err.chain()
        .find_map(|cause| cause.downcast_ref::<HttpError>().map(|e| e.status))
}

/// Whether `id` names an Antigravity destination (`ag:<uuid>` or `ag:new`).
pub fn is_session_id(id: &str) -> bool {
    let id = id.trim();
    id.starts_with(PREFIX) && !id.contains('/') && id.len() > PREFIX.len()
}

/// Whether `id` is the virtual "create new Antigravity chat" target.
pub fn is_new_chat(id: &str) -> bool {
    id.trim() == NEW_CHAT_ID
}

/// Formats a raw Antigravity conversation UUID as a router session ID.
pub fn session_id(conversation_id: &str) -> String {
    format!("{PREFIX}{conversation_id}")
}

/// Extracts and validates the raw Antigravity conversation ID from `ag:<id>`.
pub fn conversation_id(session: &str) -> Option<&str> {
    let raw = session.trim().strip_prefix(PREFIX)?;
    if raw.is_empty() || raw == "new" {
        return None;
    }
    raw.bytes()
        .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
        .then_some(raw)
}

#[derive(Clone, Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct WireConversation {
    id: String,
    #[serde(default)]
    title: String,
    #[serde(default)]
    summary: String,
    #[serde(default)]
    updated_ms: u64,
}

impl WireConversation {
    fn into_candidate(self) -> Option<Candidate> {
        let id = self.id.trim();
        if id.is_empty() {
            return None;
        }
        let title = if !self.title.trim().is_empty() {
            self.title.trim().to_owned()
        } else {
            let first = self
                .summary
                .lines()
                .map(str::trim)
                .find(|line| !line.is_empty())
                .unwrap_or("Untitled Antigravity chat");
            if first.chars().count() > 80 {
                format!("{}…", first.chars().take(79).collect::<String>().trim_end())
            } else {
                first.to_owned()
            }
        };
        Some(Candidate {
            id: session_id(id),
            title,
            directory: None,
            repo: None,
            updated_ms: self.updated_ms,
            viewed_ms: None,
        })
    }
}

#[derive(Deserialize)]
struct ListResponse {
    #[serde(default)]
    conversations: Vec<WireConversation>,
}

fn request(method: &str, path: &str, body: Option<&[u8]>, timeout: Duration) -> Result<Vec<u8>> {
    let Some(client) = crate::env::get().antigravity.clone() else {
        bail!("Antigravity bridge isn't configured");
    };
    let Some(result) = client.request(method, path, body, timeout) else {
        bail!("Antigravity isn't running");
    };
    let reply = result?;
    if (200..300).contains(&reply.status) {
        return Ok(reply.body);
    }
    let message = serde_json::from_slice::<serde_json::Value>(&reply.body)
        .ok()
        .and_then(|v| v.get("error").and_then(|e| e.as_str()).map(str::to_owned))
        .unwrap_or_else(|| String::from_utf8_lossy(&reply.body).trim().to_owned());
    Err(anyhow!(HttpError {
        status: reply.status,
        path: path.to_owned(),
        message,
    }))
}

/// Lists non-archived Antigravity conversations from the local sidecar bridge.
pub fn list_candidates(timeout: Duration) -> Result<Vec<Candidate>> {
    let path = format!("/api/conversations?limit={LIST_LIMIT}");
    let body = request("GET", &path, None, timeout)?;
    let parsed: ListResponse =
        serde_json::from_slice(&body).context("invalid Antigravity conversations response")?;
    Ok(parsed
        .conversations
        .into_iter()
        .filter_map(WireConversation::into_candidate)
        .collect())
}

/// Looks up one Antigravity conversation by its `ag:<uuid>` router ID.
pub fn get_candidate(session: &str, timeout: Duration) -> Result<Candidate> {
    let id = conversation_id(session).ok_or_else(|| anyhow!("Invalid Antigravity session ID"))?;
    let path = format!("/api/conversations/{id}");
    let body = request("GET", &path, None, timeout)?;
    let wire: WireConversation =
        serde_json::from_slice(&body).context("invalid Antigravity conversation response")?;
    wire.into_candidate()
        .ok_or_else(|| anyhow!("Antigravity conversation response missing ID"))
}

/// Fetches a human-readable title for an `ag:*` session ID.
pub fn get_title(session: &str, timeout: Duration) -> Option<String> {
    if is_new_chat(session) {
        return Some(NEW_CHAT_TITLE.to_owned());
    }
    get_candidate(session, timeout).ok().map(|c| c.title)
}

/// Sends a `.hexannotation` bundle into an existing Antigravity chat (`ag:<uuid>`)
/// or creates a new Antigravity conversation (`ag:new`).
pub fn send_bundle(bundle_dir: &Path, session: &str) -> Result<Posted> {
    let (directory, bundle) = load_bundle(bundle_dir)?;
    let summary = crate::opencode::summary_of(&bundle, &directory);
    let text = format_bundle_prompt(&summary, &directory, &bundle);
    post_text(session, &text)
}

/// Formats the prompt text sent to Antigravity for a `.hexannotation` bundle.
/// Because `agentapi send-message --as-user` accepts text prompts, we include exact
/// paths to `contact-sheet.png` and `frames/` so Antigravity inspects them via `read_file`.
fn format_bundle_prompt(
    summary: &str,
    directory: &Path,
    bundle: &crate::model::ScrawlBundle,
) -> String {
    let folder = directory.display();
    let visual = if bundle.keyframes.is_empty() {
        "No screen keyframes were recorded.".to_owned()
    } else {
        let sheet = directory.join(&bundle.contact_sheet);
        format!(
            "Inspect the annotated keyframes with `read_file` before answering:\n- Contact sheet: {}\n- Individual keyframes: {}",
            sheet.display(),
            directory.join("frames").display(),
        )
    };
    format!(
        "{}\n\n{visual}\nRecorded at {folder}.\nThis capture is {} ms long.",
        summary.trim_end(),
        bundle.duration_ms,
    )
}

/// Sends plain text into an Antigravity chat (`ag:<uuid>` or `ag:new`).
pub fn send_text_to_session(session: &str, text: &str) -> Result<Posted> {
    post_text(session, text)
}

/// Sends text with a local screenshot path into an Antigravity chat.
pub fn send_image_to_session(session: &str, text: &str, png: &Path) -> Result<Posted> {
    let combined = format!(
        "{}\n\nScreenshot file (open with `read_file`): {}",
        text.trim_end(),
        png.display()
    );
    post_text(session, &combined)
}

fn post_text(session: &str, text: &str) -> Result<Posted> {
    let text = text.trim();
    ensure!(!text.is_empty(), "Cannot send an empty prompt to Antigravity");
    let body = serde_json::to_vec(&serde_json::json!({ "text": text }))?;
    if is_new_chat(session) {
        let _ = request("POST", "/api/conversations", Some(&body), SEND_TIMEOUT)?;
    } else {
        let id =
            conversation_id(session).ok_or_else(|| anyhow!("Invalid Antigravity session ID"))?;
        let path = format!("/api/conversations/{id}/prompt");
        let _ = request("POST", &path, Some(&body), SEND_TIMEOUT)?;
    }
    Ok(Posted {
        message_id: None,
        delivery: "antigravity".to_owned(),
        was_idle: None,
    })
}

#[cfg(test)]
mod tests {
    use std::sync::{Arc, Mutex};

    use super::*;
    use crate::env::{Antigravity, Env, Reply};

    struct FakeAntigravity {
        calls: Mutex<Vec<(String, String, Option<String>)>>,
        reply: Mutex<Box<dyn Fn(&str, &str) -> Result<Reply> + Send>>,
    }

    impl FakeAntigravity {
        fn new(f: impl Fn(&str, &str) -> Result<Reply> + Send + 'static) -> Arc<Self> {
            Arc::new(Self {
                calls: Mutex::new(Vec::new()),
                reply: Mutex::new(Box::new(f)),
            })
        }
    }

    impl Antigravity for FakeAntigravity {
        fn request(
            &self,
            method: &str,
            path: &str,
            body: Option<&[u8]>,
            _timeout: Duration,
        ) -> Option<Result<Reply>> {
            self.calls.lock().unwrap().push((
                method.to_owned(),
                path.to_owned(),
                body.map(|b| String::from_utf8_lossy(b).into_owned()),
            ));
            Some((self.reply.lock().unwrap())(method, path))
        }
    }

    #[test]
    fn session_id_parsing_handles_existing_and_new_targets() {
        assert!(is_session_id("ag:367db4d4-4882-453b-a0cd-c3f4ad81da2a"));
        assert!(is_session_id("ag:new"));
        assert!(is_new_chat("ag:new"));
        assert!(!is_new_chat("ag:367db4d4-4882-453b-a0cd-c3f4ad81da2a"));
        assert!(!is_session_id("ses_abc"));
        assert!(!is_session_id("ag:"));
        assert!(!is_session_id("ag:a/b"));
        assert_eq!(
            conversation_id("ag:367db4d4-4882-453b-a0cd-c3f4ad81da2a"),
            Some("367db4d4-4882-453b-a0cd-c3f4ad81da2a")
        );
        assert_eq!(conversation_id("ag:new"), None);
    }

    #[test]
    fn list_and_send_use_expected_bridge_endpoints() {
        let fake = FakeAntigravity::new(|method, path| {
            if method == "GET" && path.starts_with("/api/conversations") {
                Ok(Reply {
                    status: 200,
                    body: serde_json::to_vec(&serde_json::json!({
                        "conversations": [
                            {
                                "id": "367db4d4-4882-453b-a0cd-c3f4ad81da2a",
                                "title": "Hex Integration",
                                "updatedMs": 1_700_000_000_000u64
                            }
                        ]
                    }))
                    .unwrap(),
                })
            } else {
                Ok(Reply {
                    status: 200,
                    body: br#"{"ok":true}"#.to_vec(),
                })
            }
        });
        let env = Env {
            antigravity: Some(fake.clone()),
            ..Env::default()
        };
        let _guard = crate::env::enter(Arc::new(env));

        let candidates = list_candidates(Duration::from_secs(2)).unwrap();
        assert_eq!(candidates.len(), 1);
        assert_eq!(candidates[0].id, "ag:367db4d4-4882-453b-a0cd-c3f4ad81da2a");
        assert_eq!(candidates[0].title, "Hex Integration");

        send_text_to_session("ag:367db4d4-4882-453b-a0cd-c3f4ad81da2a", "hello").unwrap();
        send_text_to_session("ag:new", "fresh chat").unwrap();

        let calls = fake.calls.lock().unwrap();
        assert_eq!(
            calls[1].1,
            "/api/conversations/367db4d4-4882-453b-a0cd-c3f4ad81da2a/prompt"
        );
        assert_eq!(calls[2].1, "/api/conversations");
    }
}
