//! Intel AMT device connection and Serial-over-LAN entry points.
//!
//! The protocol mechanics live in [`crate::wsman`]; this module exposes the
//! higher-level operations the FFI layer calls.

pub use crate::wsman::{end_serial, start_serial, test_device_connection};
use uuid::Uuid;

/// Build a fresh session identifier for callers that need one before the
/// device assigns its own.
#[must_use]
#[allow(dead_code)] // Convenience helper for callers that pre-allocate ids.
pub fn new_session_id() -> String {
    Uuid::new_v4().to_string()
}
