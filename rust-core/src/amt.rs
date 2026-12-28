//! Intel AMT device connection and Serial-over-LAN entry points.
//!
//! The protocol mechanics live in [`crate::wsman`]; this module exposes the
//! higher-level operations the FFI layer calls.

pub use crate::wsman::AmtError;

use crate::api::DeviceInfo;
use uuid::Uuid;

// ============================================================================
// Device Connection Testing
// ============================================================================

/// Probe an AMT device over WS-MAN and return its identity and state.
///
/// See [`crate::wsman::test_device_connection`] for the probe sequence.
pub async fn test_device_connection(
    host: &str,
    port: u16,
    username: &str,
    password: &str,
    use_tls: bool,
    skip_cert_check: bool,
) -> Result<DeviceInfo, AmtError> {
    crate::wsman::test_device_connection(host, port, username, password, use_tls, skip_cert_check)
        .await
}

// ============================================================================
// Serial-over-LAN Session
// ============================================================================

/// Start a Serial-over-LAN session on COM2.
pub async fn start_serial(
    device_id: &str,
    host: &str,
    port: u16,
    username: &str,
    password: &str,
    baud_rate: u32,
) -> Result<crate::api::SerialSession, AmtError> {
    crate::wsman::start_serial(device_id, host, port, username, password, baud_rate).await
}

/// End a Serial-over-LAN session by id.
#[allow(dead_code)] // Exposed for the relay server's SOL teardown path.
pub async fn end_serial(
    host: &str,
    port: u16,
    username: &str,
    password: &str,
    session_id: &str,
) -> Result<(), AmtError> {
    crate::wsman::end_serial(host, port, username, password, session_id).await
}

/// Build a fresh session identifier for callers that need one before the
/// device assigns its own.
#[must_use]
#[allow(dead_code)] // Convenience helper for callers that pre-allocate ids.
pub fn new_session_id() -> String {
    Uuid::new_v4().to_string()
}
