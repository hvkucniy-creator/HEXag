//! The running Antigravity sidecar bridge (`hex-bridge`), reached without
//! starting anything: its registration at `~/.local/state/antigravity-hex/service.json`
//! names a loopback URL, PID, and Bearer token, `/api/info` confirms the
//! registered process is still alive, and requests travel over loopback HTTP.

use std::fs;
use std::io::Read as _;
use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use color_eyre::eyre::{Result, eyre};
use serde::Deserialize;

const NOT_RUNNING: &str = "Antigravity bridge isn't running";
const MAX_REGISTRATION_BYTES: u64 = 64 * 1024;
const MAX_RESPONSE_BYTES: u64 = 4 * 1024 * 1024;
const INFO_DEADLINE: Duration = Duration::from_secs(2);
const CONNECT_DEADLINE: Duration = Duration::from_secs(2);

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Service {
    base_url: String,
    token: String,
}

#[derive(Debug)]
pub(crate) struct Response {
    pub(crate) status: u16,
    pub(crate) body: Vec<u8>,
}

#[derive(Deserialize)]
struct Registration {
    url: String,
    pid: u32,
    token: String,
    #[serde(default)]
    version: Option<String>,
}

/// Discovers and confirms the running local Antigravity sidecar bridge.
pub(crate) fn find(timeout: Duration) -> Result<Service> {
    let state = state_dir().ok_or_else(|| eyre!(NOT_RUNNING))?;
    let registration = read_registration(&state.join("service.json"))
        .ok_or_else(|| eyre!(NOT_RUNNING))?;
    confirm(&registration, timeout.min(INFO_DEADLINE))
}

/// Quick availability probe for diagnostics/UI.
#[allow(dead_code)]
pub(crate) fn running() -> bool {
    find(Duration::from_millis(800)).is_ok()
}

/// State directory: `$HEX_ANTIGRAVITY_STATE_DIR`, else `$XDG_STATE_HOME/antigravity-hex`,
/// else `~/.local/state/antigravity-hex`.
fn state_dir() -> Option<PathBuf> {
    if let Some(dir) = std::env::var_os("HEX_ANTIGRAVITY_STATE_DIR").filter(|v| !v.is_empty()) {
        return Some(PathBuf::from(dir));
    }
    let root = std::env::var_os("XDG_STATE_HOME")
        .filter(|value| !value.is_empty())
        .map(PathBuf::from)
        .or_else(|| crate::app_paths::home_dir().map(|home| home.join(".local").join("state")))?;
    Some(root.join("antigravity-hex"))
}

fn read_registration(path: &Path) -> Option<Registration> {
    let mut file = open_private(path)?;
    let mut bytes = Vec::new();
    file.by_ref()
        .take(MAX_REGISTRATION_BYTES + 1)
        .read_to_end(&mut bytes)
        .ok()?;
    if bytes.len() as u64 > MAX_REGISTRATION_BYTES {
        return None;
    }
    let reg: Registration = serde_json::from_slice(&bytes).ok()?;
    if reg.token.trim().is_empty() || reg.token.contains(['\r', '\n']) {
        return None;
    }
    Some(reg)
}

#[cfg(unix)]
fn open_private(path: &Path) -> Option<fs::File> {
    use std::os::unix::fs::{MetadataExt, OpenOptionsExt, PermissionsExt};
    let file = fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(path)
        .ok()?;
    let metadata = file.metadata().ok()?;
    (metadata.is_file()
        && metadata.uid() == unsafe { libc::geteuid() }
        && metadata.permissions().mode() & 0o077 == 0)
        .then_some(file)
}

#[cfg(windows)]
fn open_private(path: &Path) -> Option<fs::File> {
    let file = fs::File::open(path).ok()?;
    file.metadata().ok()?.is_file().then_some(file)
}

fn confirm(registration: &Registration, timeout: Duration) -> Result<Service> {
    let address = loopback_address(&registration.url).ok_or_else(|| eyre!(NOT_RUNNING))?;
    let service = Service {
        base_url: format!("http://{address}"),
        token: registration.token.clone(),
    };
    #[derive(Deserialize)]
    struct Info {
        pid: u32,
        #[serde(default)]
        version: Option<String>,
    }
    let response = service
        .request("GET", "/api/info", None, timeout)
        .map_err(|_| eyre!(NOT_RUNNING))?;
    if response.status != 200 {
        return Err(eyre!(NOT_RUNNING));
    }
    let info: Info = serde_json::from_slice(&response.body).map_err(|_| eyre!(NOT_RUNNING))?;
    let version_ok = match (&registration.version, &info.version) {
        (Some(expected), Some(actual)) => expected == actual,
        _ => true,
    };
    if info.pid == registration.pid && version_ok {
        Ok(service)
    } else {
        Err(eyre!(NOT_RUNNING))
    }
}

fn loopback_address(url: &str) -> Option<SocketAddr> {
    let url = url::Url::parse(url).ok()?;
    if url.scheme() != "http"
        || !url.username().is_empty()
        || url.password().is_some()
        || url.path() != "/"
        || url.query().is_some()
        || url.fragment().is_some()
    {
        return None;
    }
    let ip = match url.host()? {
        url::Host::Domain("localhost") => IpAddr::V4(Ipv4Addr::LOCALHOST),
        url::Host::Ipv4(ip) if ip.is_loopback() => IpAddr::V4(ip),
        url::Host::Ipv6(ip) if ip.is_loopback() => IpAddr::V6(ip),
        _ => return None,
    };
    let port = url.port_or_known_default().filter(|port| *port != 0)?;
    Some(SocketAddr::new(ip, port))
}

impl Service {
    pub(crate) fn request(
        &self,
        method: &str,
        path: &str,
        body: Option<&[u8]>,
        timeout: Duration,
    ) -> Result<Response> {
        let started = Instant::now();
        let remaining = timeout.saturating_sub(started.elapsed());
        if remaining.is_zero() {
            return Err(eyre!("Antigravity {path} didn't answer in time"));
        }
        let url = format!("{}{path}", self.base_url);
        let agent = crate::net::loopback_agent(|config| {
            config
                .timeout_global(Some(remaining))
                .timeout_connect(Some(remaining.min(CONNECT_DEADLINE)))
                .http_status_as_error(false)
        });
        let auth = format!("Bearer {}", self.token);
        let mut response = match method {
            "GET" => agent
                .get(&url)
                .header("Authorization", &auth)
                .header("Accept", "application/json")
                .call(),
            "POST" => {
                let req = agent
                    .post(&url)
                    .header("Authorization", &auth)
                    .header("Accept", "application/json")
                    .header("Content-Type", "application/json");
                match body {
                    Some(bytes) => req.send(bytes),
                    None => req.send(&[] as &[u8]),
                }
            }
            other => return Err(eyre!("unsupported Antigravity HTTP method: {other}")),
        }
        .map_err(|error| eyre!("could not reach Antigravity {path}: {error}"))?;

        let status = response.status().as_u16();
        let mut bytes = Vec::new();
        response
            .body_mut()
            .as_reader()
            .take(MAX_RESPONSE_BYTES + 1)
            .read_to_end(&mut bytes)?;
        if bytes.len() as u64 > MAX_RESPONSE_BYTES {
            return Err(eyre!("Antigravity {path} answered more than 4 MiB"));
        }
        Ok(Response { status, body: bytes })
    }
}
