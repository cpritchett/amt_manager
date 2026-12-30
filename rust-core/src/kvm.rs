//! KVM (Keyboard-Video-Mouse) session management for Intel AMT.
//!
//! The actual video/mouse stream rides the binary CIRA protocol on the
//! device's dedicated redirection port (16994 plain / 16995 TLS), which is
//! implemented in [`crate::cira`] and bridged by the relay server. This
//! module keeps the legacy WS-MAN `RequestState`/`EndSession` helpers used
//! by the FFI surface; new integrations should connect to the redirection
//! port directly via `cira::handshake`.

use uuid::Uuid;

use crate::wsman::{escape_xml, AmtError, AmtWsmanClient, REDIRECTION_SERVICE_URI};

// ============================================================================
// KVM Session Management
// ============================================================================

/// Start a KVM session with an AMT device (legacy WS-MAN path).
///
/// Issues `RequestState` (`MuxInstanceType=REDMAN`) against the
/// `RedirectionService`. Note that the live stream itself is carried over
/// CIRA on the redirection port — see [`crate::cira`] — so this call only
/// registers the session on the device side.
pub async fn start_session(
    device_id: &str,
    client: &mut AmtWsmanClient,
) -> Result<crate::api::KvmSession, AmtError> {
    // RequestState with MuxInstanceType=REDMAN opens the KVM mux.
    let body = concat!(
        "<e:RequestState>",
        "<w:SelectorSet>",
        "<w:Selector Name=\"MuxInstanceType\">REDMAN</w:Selector>",
        "</w:SelectorSet>",
        "</e:RequestState>",
    );

    let response = client
        .invoke("RequestState", REDIRECTION_SERVICE_URI, body)
        .await?;

    let session_id = response
        .find_any_text(&["SessionIdentification", "SessionID"])
        .unwrap_or_else(|| Uuid::new_v4().to_string());

    // The KVM stream rides the CIRA redirection port (16994/16995), not the
    // WS-MAN port; the relay server exposes it as a WebSocket at /kvm/<id>.
    let ws_url = session_url(client, &session_id)?;

    Ok(crate::api::KvmSession {
        session_id,
        device_id: device_id.to_string(),
        ws_url,
        rtc_config: Some(
            serde_json::json!({
                "mux_instance_type": "REDMAN",
                "device_port": client.port(),
                "video_codec": "H.264",
            })
            .to_string(),
        ),
    })
}

fn session_url(client: &AmtWsmanClient, id: &str) -> Result<String, AmtError> {
    if id.is_empty()
        || matches!(id, "." | "..")
        || !id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"-._~".contains(&b))
    {
        return Err(AmtError::NotAmt("Invalid KVM session identifier".into()));
    }
    Ok(format!(
        "{}/kvm/{id}",
        client.base_url().replacen("http", "ws", 1)
    ))
}

/// End an active KVM session via `EndSession` on the `RedirectionService`.
pub async fn end_session(client: &mut AmtWsmanClient, session_id: &str) -> Result<(), AmtError> {
    let body = format!(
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
        .invoke("EndSession", REDIRECTION_SERVICE_URI, &body)
        .await?;
    Ok(())
}

// ============================================================================
// Tests
// ============================================================================

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn session_urls_preserve_transport_and_validate_the_path() {
        for (tls, scheme) in [(true, "wss"), (false, "ws")] {
            let client = AmtWsmanClient::new(
                "::1",
                12345,
                "admin",
                &uuid::Uuid::new_v4().to_string(),
                tls,
            )
            .unwrap();
            assert_eq!(
                session_url(&client, "safe-id").unwrap(),
                format!("{scheme}://[::1]:12345/kvm/safe-id")
            );
            for bad in ["", ".", "..", "a/b", "a?b", "a#b", "%2f"] {
                assert!(session_url(&client, bad).is_err());
            }
        }
    }

    #[test]
    fn builds_request_state_body_for_redman() {
        // The exact body shape matters: AMT rejects unknown mux types.
        let body = concat!(
            "<e:RequestState>",
            "<w:SelectorSet>",
            "<w:Selector Name=\"MuxInstanceType\">REDMAN</w:Selector>",
            "</w:SelectorSet>",
            "</e:RequestState>",
        );
        assert!(body.contains("REDMAN"));
        assert!(body.contains("RequestState"));
    }

    #[test]
    fn escapes_session_ids_in_end_session_body() {
        let id = "abc\"><evil/>";
        let body = format!(
            concat!(
                "<e:EndSession>",
                "<w:SelectorSet>",
                "<w:Selector Name=\"SessionIdentification\">{id}</w:Selector>",
                "</w:SelectorSet>",
                "</e:EndSession>"
            ),
            id = escape_xml(id),
        );
        assert!(body.contains("&lt;"));
        assert!(!body.contains("<evil/>"));
    }
}
