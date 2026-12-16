//! Host-side Antigravity sidecar bridge transport for Annotate's router.

use std::time::{Duration, Instant};

use scrawl_capture::env::{Antigravity, Reply};

use crate::desktop::antigravity_service;

/// Local Antigravity transport backed by [`crate::desktop::antigravity_service`].
pub(super) struct Local;

impl Antigravity for Local {
    fn request(
        &self,
        method: &str,
        path: &str,
        body: Option<&[u8]>,
        timeout: Duration,
    ) -> Option<anyhow::Result<Reply>> {
        let started = Instant::now();
        let service = match antigravity_service::find(timeout) {
            Ok(service) => service,
            Err(error) => return Some(Err(anyhow::anyhow!("{error:#}"))),
        };
        let remaining = timeout.saturating_sub(started.elapsed());
        if remaining.is_zero() {
            return Some(Err(anyhow::anyhow!("Antigravity didn't answer in time")));
        }
        Some(
            service
                .request(method, path, body, remaining)
                .map(|response| Reply {
                    status: response.status,
                    body: response.body,
                })
                .map_err(|error| anyhow::anyhow!("{error:#}")),
        )
    }
}
