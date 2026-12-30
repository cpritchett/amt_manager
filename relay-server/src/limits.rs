//! Fixed-size budgets shared by the relay's clients. Independent lanes keep
//! a busy scan or WS-MAN client from preventing a console stop request.
use super::*;
use axum::body::{to_bytes, Body};
use std::sync::Mutex as SyncMutex;
use tokio::{sync::Semaphore, time::Instant};

pub const CONNECTIONS: usize = 128;
pub const SESSIONS: usize = 16;
pub const FRAME: usize = 1024 * 1024;
const WINDOW: Duration = Duration::from_secs(60);
const SMALL: usize = 16 * 1024;

struct Budget {
    slots: Semaphore,
    window: SyncMutex<(Instant, u32)>,
    requests: u32,
    bytes: usize,
}

impl Budget {
    fn new(concurrent: usize, requests: u32, bytes: usize) -> Self {
        Self {
            slots: Semaphore::new(concurrent),
            window: SyncMutex::new((Instant::now(), 0)),
            requests,
            bytes,
        }
    }

    fn admit(&self, now: Instant) -> Result<tokio::sync::SemaphorePermit<'_>, StatusCode> {
        let permit = self
            .slots
            .try_acquire()
            .map_err(|_| StatusCode::SERVICE_UNAVAILABLE)?;
        let mut window = self.window.lock().unwrap();
        if now.duration_since(window.0) >= WINDOW {
            *window = (now, 0);
        }
        if window.1 >= self.requests {
            return Err(StatusCode::TOO_MANY_REQUESTS);
        }
        window.1 += 1;
        Ok(permit)
    }
}

pub struct Limits {
    public: Budget,
    rejected: Budget,
    upgrades: Budget,
    discovery: Budget,
    control: Budget,
    proxy: Budget,
    power: Budget,
    stop: Budget,
}

impl Default for Limits {
    fn default() -> Self {
        Self {
            public: Budget::new(8, 120, 0),
            rejected: Budget::new(16, 60, 0),
            upgrades: Budget::new(8, 60, 0),
            discovery: Budget::new(1, 6, SMALL),
            control: Budget::new(16, 240, SMALL),
            proxy: Budget::new(12, 1200, 512 * 1024),
            power: Budget::new(4, 60, SMALL),
            stop: Budget::new(8, 120, SMALL),
        }
    }
}

impl Limits {
    pub fn denied(&self) -> StatusCode {
        match self.rejected.admit(Instant::now()) {
            Ok(_) => StatusCode::UNAUTHORIZED,
            Err(status) => status,
        }
    }

    pub fn admit_upgrade(&self) -> Result<tokio::sync::SemaphorePermit<'_>, StatusCode> {
        self.upgrades.admit(Instant::now())
    }
}

/// Reject body-carrying headers on methods that must not include a request body
/// (e.g. GET upgrade requests), without waiting on `to_bytes`.
pub fn has_disallowed_body_headers(headers: &HeaderMap) -> bool {
    if headers.contains_key(axum::http::header::TRANSFER_ENCODING) {
        return true;
    }
    headers
        .get_all(axum::http::header::CONTENT_LENGTH)
        .iter()
        .any(|value| {
            value
                .to_str()
                .ok()
                .and_then(|s| s.trim().parse::<u64>().ok())
                != Some(0)
        })
}

pub async fn enforce(
    State(limits): State<Arc<Limits>>,
    request: Request<Body>,
    next: Next,
) -> Response {
    let budget = match request.uri().path() {
        "/health" => &limits.public,
        "/api/discover" => &limits.discovery,
        "/api/wsman/proxy" => &limits.proxy,
        "/api/power" => &limits.power,
        "/api/kvm/stop" | "/api/serial/stop" | "/api/ider/stop" => &limits.stop,
        _ => &limits.control,
    };
    let _permit = match budget.admit(Instant::now()) {
        Ok(permit) => permit,
        Err(status) => return status.into_response(),
    };
    let (parts, body) = request.into_parts();
    let max = if parts.method == axum::http::Method::POST {
        budget.bytes
    } else {
        0
    };
    if max == 0 && has_disallowed_body_headers(&parts.headers) {
        return StatusCode::PAYLOAD_TOO_LARGE.into_response();
    }
    // Enforce on actual bytes, including chunked requests and optional JSON.
    let bytes = match tokio::time::timeout(Duration::from_secs(10), to_bytes(body, max)).await {
        Ok(Ok(bytes)) => bytes,
        Ok(Err(_)) => return StatusCode::PAYLOAD_TOO_LARGE.into_response(),
        Err(_) => return StatusCode::REQUEST_TIMEOUT.into_response(),
    };
    next.run(Request::from_parts(parts, Body::from(bytes)))
        .await
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn overload_releases_slots_and_rate_recovers_after_one_window() {
        let budget = Budget::new(1, 2, SMALL);
        let now = Instant::now();
        let permit = budget.admit(now).unwrap();
        assert_eq!(
            budget.admit(now).unwrap_err(),
            StatusCode::SERVICE_UNAVAILABLE
        );
        drop(permit);
        drop(budget.admit(now).unwrap());
        assert_eq!(
            budget.admit(now).unwrap_err(),
            StatusCode::TOO_MANY_REQUESTS
        );
        drop(budget.admit(now + WINDOW).unwrap());
    }
}
