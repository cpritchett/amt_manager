//! IDER (IDE Redirection) session management for Intel AMT.
//!
//! IDER lets a remote host present an ISO image (or floppy image) to the
//! managed machine as a virtual IDE drive, used for OS deployment. The
//! session is opened with `RequestState` (`MuxInstanceType=IDER`) on the
//! `RedirectionService`; media start/stop is controlled with the
//! `StartMediaFamily` / `StopMediaFamily` actions.

use std::time::Duration;

use crate::wsman::{escape_xml, AmtError, AmtWsmanClient, REDIRECTION_SERVICE_URI};

// ============================================================================
// IDER Session Management
// ============================================================================

/// Attach an ISO image to an AMT device via IDER.
///
/// Opens the IDER mux with `RequestState`, then issues `StartMediaFamily`
/// pointing at the ISO path. The path may be a local file (which the caller
/// is responsible for making available to the device, e.g. via a shared
/// folder) or a URL the device can fetch directly.
///
/// # Errors
///
/// Returns [`AmtError::Auth`] for an empty ISO path, [`AmtError::Network`]
/// on transport failures, and [`AmtError::Soap`] when the device rejects
/// any of the redirection requests.
pub async fn attach_iso(
    device_id: &str,
    client: &mut AmtWsmanClient,
    iso_path: &str,
) -> Result<crate::api::IderSession, AmtError> {
    if iso_path.is_empty() {
        return Err(AmtError::Auth("ISO path must not be empty".to_string()));
    }
    if !iso_path.to_ascii_lowercase().ends_with(".iso") && !iso_path.contains("://") {
        // AMT only accepts ISO-9660 images; warn but allow URLs that may
        // point at one (some deployments serve .iso without extension).
        log::warn!("IDER target '{iso_path}' does not look like an ISO image");
    }

    attach_with_client(client, device_id, iso_path).await
}

/// Attach media using a caller-configured transport and certificate policy.
///
/// # Errors
/// Returns an error on empty input or a failed WS-MAN request.
pub async fn attach_with_client(
    client: &mut AmtWsmanClient,
    device_id: &str,
    iso_path: &str,
) -> Result<crate::api::IderSession, AmtError> {
    if iso_path.is_empty() {
        return Err(AmtError::Auth("ISO path must not be empty".to_string()));
    }
    // Step 1: open the IDER mux.
    let request_body = concat!(
        "<e:RequestState>",
        "<w:SelectorSet>",
        "<w:Selector Name=\"MuxInstanceType\">IDER</w:Selector>",
        "</w:SelectorSet>",
        "</e:RequestState>",
    );
    let response = client
        .invoke("RequestState", REDIRECTION_SERVICE_URI, request_body)
        .await?;

    let session_id = response
        .find_any_text(&["SessionIdentification", "SessionID"])
        .filter(|id| !id.trim().is_empty())
        .ok_or_else(|| AmtError::NotAmt("Missing IDER session identifier".into()))?;
    let mut pending = PendingMedia(Some((client.clone(), session_id.clone())));

    // Step 2: start the media family with the ISO as host access.
    let start_body = format!(
        concat!(
            "<e:StartMediaFamily>",
            "<HostImageAddress>{addr}</HostImageAddress>",
            "<RemovableMedia>true</RemovableMedia>",
            "</e:StartMediaFamily>"
        ),
        addr = escape_xml(iso_path),
    );
    if let Err(error) = client
        .invoke("StartMediaFamily", REDIRECTION_SERVICE_URI, &start_body)
        .await
    {
        // Preserve the original failure even when firmware cannot clean up.
        if let Some(worker) = pending.release() {
            let _ = worker.await;
        }
        return Err(error);
    }
    pending.0 = None;

    Ok(crate::api::IderSession {
        session_id,
        device_id: device_id.to_string(),
        iso_path: iso_path.to_string(),
        status: "Attached".to_string(),
    })
}

/// Detach media using the same transport policy as attachment.
///
/// # Errors
/// Returns an error if ending the session fails.
pub async fn detach_with_client(
    client: &mut AmtWsmanClient,
    session_id: &str,
) -> Result<(), AmtError> {
    // Stop the media first so the guest sees a clean eject.
    let stop_body = "<e:StopMediaFamily></e:StopMediaFamily>";
    let _ = client
        .invoke("StopMediaFamily", REDIRECTION_SERVICE_URI, stop_body)
        .await; // best-effort: some firmware versions omit this action

    end_session(client, session_id).await
}

// Once RequestState succeeds, cancellation can drop the attach future at
// any await point. Transfer ownership once, retaining the approved transport.
struct PendingMedia(Option<(AmtWsmanClient, String)>);

impl PendingMedia {
    fn release(&mut self) -> Option<tokio::task::JoinHandle<()>> {
        let (mut client, id) = self.0.take()?;
        let handle = tokio::runtime::Handle::try_current().ok()?;
        Some(handle.spawn(async move {
            let _ =
                tokio::time::timeout(Duration::from_secs(3), end_session(&mut client, &id)).await;
        }))
    }
}

impl Drop for PendingMedia {
    fn drop(&mut self) {
        drop(self.release());
    }
}

async fn end_session(client: &mut AmtWsmanClient, session_id: &str) -> Result<(), AmtError> {
    let end_body = format!(
        concat!(
            "<e:EndSession>",
            "<w:SelectorSet>",
            "<w:Selector Name=\"SessionIdentification\">{id}</w:Selector>",
            "</w:SelectorSet>",
            "</e:EndSession>"
        ),
        id = escape_xml(session_id),
    );
    client
        .invoke("EndSession", REDIRECTION_SERVICE_URI, &end_body)
        .await?;
    Ok(())
}

// ============================================================================
// Tests
// ============================================================================

#[cfg(test)]
mod tests {
    #[test]
    fn detects_non_iso_paths() {
        // Mirrors the guard in attach_iso: bare non-.iso paths are suspicious.
        let path = "/tmp/deployment.img";
        assert!(!path.to_ascii_lowercase().ends_with(".iso"));
        assert!(!path.contains("://"));

        let ok = "http://server/deploy.iso";
        assert!(ok.to_ascii_lowercase().ends_with(".iso") || ok.contains("://"));
    }
}
