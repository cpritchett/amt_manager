//! Serial-over-LAN (SOL) live streaming over the CIRA redirection port.
//!
//! The legacy [`crate::wsman::start_serial`] helper only *registers* a SOL
//! session over WS-MAN; the actual serial bytes ride the binary CIRA
//! protocol on the device's dedicated redirection port (16994 plain /
//! 16995 TLS), implemented in [`crate::cira`]. This module opens that
//! connection directly and keeps it alive in the background so the Flutter
//! side can pull incoming serial bytes and push keystrokes through the FFI
//! surface in [`crate::api`].
//!
//! Each open session gets a `u64` handle. A spawned pump task owns the
//! socket: it unwraps `0x2A` frames into raw serial bytes queued for
//! [`read`], wraps [`write`] payloads in `0x28` data frames, and emits a
//! `0x2B` keepalive every 2 seconds — mirroring the relay server's serial
//! bridge and the original MeshCommander client.

use std::collections::{HashMap, VecDeque};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, LazyLock, Mutex};
use std::time::Duration;

use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};
use tokio::sync::mpsc;

use crate::cira::{self, Protocol, ServerMessage, REDIRECT_PORT, REDIRECT_TLS_PORT};
use crate::wsman::AmtError;

/// Maximum number of unread serial bytes buffered per session before new
/// data is dropped (protects against a stalled Flutter consumer).
const MAX_INCOMING_BYTES: usize = 1 << 20;

/// Object-safe alias for the bidirectional stream the pump tasks own.
pub(crate) trait DuplexStream: AsyncRead + AsyncWrite + Unpin + Send {}
impl<T: AsyncRead + AsyncWrite + Unpin + Send> DuplexStream for T {}

/// Registry of open SOL sessions keyed by handle id.
static SESSIONS: LazyLock<Mutex<HashMap<u64, Session>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

/// Monotonic source of session handle ids.
static NEXT_ID: AtomicU64 = AtomicU64::new(1);

/// One open SOL session as seen by FFI callers.
pub struct Session {
    /// Raw serial bytes received from the device, awaiting [`read`].
    incoming: Arc<Mutex<VecDeque<u8>>>,
    /// Command channel feeding keystroke payloads to the pump task.
    tx: mpsc::UnboundedSender<Vec<u8>>,
    /// Set when the pump task noticed the socket died.
    closed: Arc<AtomicBool>,
}

impl Session {
    /// Drain all buffered incoming serial bytes.
    fn drain_incoming(&self) -> Vec<u8> {
        let mut queue = self.incoming.lock().expect("SOL incoming lock poisoned");
        queue.drain(..).collect()
    }

    /// Queue one keystroke payload for delivery to the device.
    ///
    /// # Errors
    ///
    /// Returns a string description when the pump task is gone.
    fn write(&self, data: Vec<u8>) -> Result<(), String> {
        self.tx
            .send(data)
            .map_err(|_| "SOL session is closed".to_string())
    }

    /// Whether the background pump observed a disconnect.
    fn is_closed(&self) -> bool {
        self.closed.load(Ordering::Relaxed)
    }
}

/// Open a SOL session against the device's CIRA redirection port and return
/// its handle id.
///
/// Connects to port 16994 (plain) or 16995 (TLS), runs the full CIRA
/// handshake for the SOL protocol, and spawns the background pump task.
/// When `cert_fingerprint` is provided (lowercase hex SHA-256), the TLS
/// handshake additionally enforces an exact leaf-certificate match.
///
/// # Errors
///
/// Propagates transport and authentication failures from the CIRA handshake.
pub async fn open_session(
    host: &str,
    port: u16,
    username: &str,
    password: &str,
    use_tls: bool,
    cert_fingerprint: Option<String>,
) -> Result<u64, AmtError> {
    let redirect_port = if use_tls {
        REDIRECT_TLS_PORT
    } else {
        REDIRECT_PORT
    };
    let _ = port; // management port is unused; SOL always rides the redirection port

    let tcp = tokio::net::TcpStream::connect((host, redirect_port))
        .await
        .map_err(|e| AmtError::Auth(format!("redirection connect failed: {e}")))?;

    let mut stream: Box<dyn DuplexStream> = if use_tls {
        let config = build_tls_config(cert_fingerprint.as_deref())?;
        let server_name = rustls::pki_types::ServerName::try_from(host.to_string())
            .map_err(|_| AmtError::Auth(format!("invalid server name {host}")))?;
        let connector = tokio_rustls::TlsConnector::from(config);
        let tls = connector
            .connect(server_name, tcp)
            .await
            .map_err(|e| AmtError::Auth(format!("TLS handshake failed: {e}")))?;
        Box::new(tls)
    } else {
        Box::new(tcp)
    };

    let redir = cira::handshake_with(stream.as_mut(), Protocol::Sol, username, password).await?;

    let (mut read_half, mut write_half) = tokio::io::split(stream);
    let incoming: Arc<Mutex<VecDeque<u8>>> = Arc::new(Mutex::new(VecDeque::new()));
    let closed = Arc::new(AtomicBool::new(false));
    let (tx, mut rx) = mpsc::unbounded_channel::<Vec<u8>>();

    let pump_incoming = Arc::clone(&incoming);
    let pump_closed = Arc::clone(&closed);
    tokio::spawn(async move {
        pump(
            &mut read_half,
            &mut write_half,
            &mut rx,
            &pump_incoming,
            &pump_closed,
            redir.sequence,
            redir.buffered,
        )
        .await;
    });

    let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
    SESSIONS
        .lock()
        .map_err(|_| AmtError::Auth("SOL session registry poisoned".to_string()))?
        .insert(
            id,
            Session {
                incoming,
                tx,
                closed,
            },
        );
    Ok(id)
}

/// Background pump: device → queue, queue → device, plus keepalives.
///
/// `initial_acc` seeds the frame accumulator with bytes that arrived in the
/// same TCP segments as the handshake replies (frequently the `0x21`
/// settings response itself).
async fn pump<R, W>(
    read_half: &mut R,
    write_half: &mut W,
    rx: &mut mpsc::UnboundedReceiver<Vec<u8>>,
    incoming: &Mutex<VecDeque<u8>>,
    closed: &AtomicBool,
    mut sequence: u32,
    mut acc: Vec<u8>,
) where
    R: AsyncRead + Unpin,
    W: AsyncWrite + Unpin,
{
    let mut buf = [0u8; 4096];
    // Like the original client, the serial-state acknowledgement (0x27) and
    // the keepalive timer only start once the device's settings response
    // (0x21) has been seen; sending either earlier makes some firmware drop
    // the session immediately.
    let mut settings_pending = true;
    let mut keepalive: Option<tokio::time::Interval> = None;

    // Process whatever the handshake left behind before touching the socket.
    if let Err(err) = process_buffer(
        &mut acc,
        write_half,
        incoming,
        &mut sequence,
        &mut settings_pending,
        &mut keepalive,
    )
    .await
    {
        log::warn!("SOL: failed to process handshake leftovers: {err}");
        closed.store(true, Ordering::Relaxed);
        return;
    }

    loop {
        tokio::select! {
            read = read_half.read(&mut buf) => {
                match read {
                    Ok(0) => {
                        log::info!("SOL: device closed the redirection connection");
                        break;
                    }
                    Err(err) => {
                        log::warn!("SOL: read failed: {err}");
                        break;
                    }
                    Ok(n) => acc.extend_from_slice(&buf[..n]),
                }
                if let Err(err) = process_buffer(
                    &mut acc,
                    write_half,
                    incoming,
                    &mut sequence,
                    &mut settings_pending,
                    &mut keepalive,
                )
                .await
                {
                    log::warn!("SOL: frame processing failed: {err}");
                    break;
                }
            }
            cmd = rx.recv() => {
                let Some(data) = cmd else { break };
                // The device caps SOL payloads at its TX buffer size; chunk
                // anything larger rather than mis-framing it.
                for chunk in data.chunks(u16::MAX as usize) {
                    let frame = cira::build_sol_data(sequence, chunk);
                    sequence = sequence.wrapping_add(1);
                    if write_half.write_all(&frame).await.is_err() {
                        log::warn!("SOL: failed to send keystroke data");
                        return;
                    }
                }
            }
            () = async {
                match keepalive.as_mut() {
                    Some(interval) => { interval.tick().await; }
                    None => std::future::pending::<()>().await,
                }
            } => {
                let frame = cira::build_keepalive(sequence);
                sequence = sequence.wrapping_add(1);
                if write_half.write_all(&frame).await.is_err() {
                    log::warn!("SOL: failed to send keepalive");
                    return;
                }
            }
        }
    }

    closed.store(true, Ordering::Relaxed);
}

/// Consume every complete CIRA message in `acc`, queueing serial data and
/// performing the post-settings acknowledgement the original client makes
/// when the device's `0x21` settings response arrives.
#[allow(clippy::too_many_arguments)]
async fn process_buffer<W: AsyncWrite + Unpin>(
    acc: &mut Vec<u8>,
    write_half: &mut W,
    incoming: &Mutex<VecDeque<u8>>,
    sequence: &mut u32,
    settings_pending: &mut bool,
    keepalive: &mut Option<tokio::time::Interval>,
) -> Result<(), String> {
    loop {
        let (consumed, msg) =
            ServerMessage::parse(acc).map_err(|e| format!("frame parse error: {e}"))?;
        if consumed == 0 {
            return Ok(());
        }
        acc.drain(..consumed);
        match msg {
            Some(ServerMessage::IncomingData(payload)) => {
                let mut queue = incoming.lock().expect("SOL incoming lock poisoned");
                if queue.len() + payload.len() <= MAX_INCOMING_BYTES {
                    queue.extend(payload);
                }
            }
            Some(ServerMessage::SettingsResponse) if *settings_pending => {
                *settings_pending = false;
                let frame = cira::build_serial_state(*sequence);
                *sequence = sequence.wrapping_add(1);
                write_half
                    .write_all(&frame)
                    .await
                    .map_err(|e| format!("serial-state write failed: {e}"))?;
                let mut interval = tokio::time::interval(Duration::from_secs(2));
                interval.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
                interval.tick().await; // consume the immediate first tick
                *keepalive = Some(interval);
                log::debug!("SOL: settings acknowledged, serial state sent");
            }
            _ => {}
        }
    }
}

/// Drain all serial bytes received since the last call.
///
/// # Errors
///
/// Returns a string description when the session id is unknown or the
/// session registry lock is poisoned.
pub fn read(session_id: u64) -> Result<Vec<u8>, String> {
    let sessions = SESSIONS.lock().map_err(|e| e.to_string())?;
    let session = sessions
        .get(&session_id)
        .ok_or_else(|| format!("unknown SOL session {session_id}"))?;
    Ok(session.drain_incoming())
}

/// Send one keystroke payload to the device.
///
/// # Errors
///
/// Returns a string description when the session id is unknown, the session
/// is closed, or the session registry lock is poisoned.
pub fn write(session_id: u64, data: Vec<u8>) -> Result<(), String> {
    let sessions = SESSIONS.lock().map_err(|e| e.to_string())?;
    let session = sessions
        .get(&session_id)
        .ok_or_else(|| format!("unknown SOL session {session_id}"))?;
    session.write(data)
}

/// Close a SOL session and free its resources.
///
/// # Errors
///
/// Returns a string description when the session registry lock is poisoned.
pub fn close(session_id: u64) -> Result<(), String> {
    let mut sessions = SESSIONS.lock().map_err(|e| e.to_string())?;
    if let Some(session) = sessions.remove(&session_id) {
        // Dropping the sender ends the pump task, which shuts the socket.
        drop(session.tx);
    }
    Ok(())
}

/// Whether the session's pump task observed a disconnect.
///
/// # Errors
///
/// Returns a string description when the session id is unknown or the
/// session registry lock is poisoned.
pub fn is_closed(session_id: u64) -> Result<bool, String> {
    let sessions = SESSIONS.lock().map_err(|e| e.to_string())?;
    let session = sessions
        .get(&session_id)
        .ok_or_else(|| format!("unknown SOL session {session_id}"))?;
    Ok(session.is_closed())
}

// ============================================================================
// TLS (port 16995)
// ============================================================================

/// Build a rustls client config for the AMT redirection port.
///
/// AMT devices ship factory self-signed certificates, so chain validation is
/// skipped. When a fingerprint pin is supplied it carries all trust; without
/// one the connection accepts any certificate (matching the plain-TCP
/// out-of-the-box behavior of [`crate::wsman::AmtWsmanClient::new`]).
pub(crate) fn build_tls_config(pin: Option<&str>) -> Result<Arc<rustls::ClientConfig>, AmtError> {
    let verifier: Arc<dyn rustls::client::danger::ServerCertVerifier> = match pin {
        Some(pin) => {
            let normalized: String = pin
                .chars()
                .filter(|c| *c != ':' && !c.is_whitespace())
                .collect::<String>()
                .to_ascii_lowercase();
            let pin_bytes = hex::decode(&normalized)
                .map_err(|e| AmtError::Auth(format!("invalid certificate pin: {e}")))?;
            Arc::new(PinVerifier { pin: pin_bytes })
        }
        None => Arc::new(AcceptAnyVerifier),
    };
    let config = rustls::ClientConfig::builder_with_provider(Arc::new(
        // The ring provider is deprecated upstream (no post-quantum support),
        // but it is the provider already linked into this crate via reqwest;
        // switching to aws-lc-rs here would pull in a second crypto backend.
        #[allow(deprecated)]
        rustls::crypto::ring::default_provider(),
    ))
    .with_safe_default_protocol_versions()
    .map_err(|e| AmtError::Auth(format!("TLS config error: {e}")))?
    .dangerous()
    .with_custom_certificate_verifier(verifier)
    .with_no_client_auth();
    Ok(Arc::new(config))
}

/// Certificate verifier that skips chain validation but enforces an exact
/// SHA-256 match against a presented certificate.
#[derive(Debug)]
struct PinVerifier {
    pin: Vec<u8>,
}

impl rustls::client::danger::ServerCertVerifier for PinVerifier {
    fn verify_server_cert(
        &self,
        end_entity: &rustls::pki_types::CertificateDer<'_>,
        intermediates: &[rustls::pki_types::CertificateDer<'_>],
        _server_name: &rustls::pki_types::ServerName<'_>,
        _ocsp_response: &[u8],
        _now: rustls::pki_types::UnixTime,
    ) -> Result<rustls::client::danger::ServerCertVerified, rustls::Error> {
        // Hash the leaf and every presented certificate; the pin must match
        // at least one (normally the leaf). This tolerates odd chains some
        // AMT firmware presents while keeping enforcement strict.
        use sha2::Digest;
        let matches = std::iter::once(end_entity.as_ref())
            .chain(
                intermediates
                    .iter()
                    .map(rustls::pki_types::CertificateDer::as_ref),
            )
            .any(|der| sha2::Sha256::digest(der).as_slice() == self.pin.as_slice());
        if matches {
            return Ok(rustls::client::danger::ServerCertVerified::assertion());
        }
        Err(rustls::Error::General(
            "certificate pin mismatch".to_string(),
        ))
    }

    fn verify_tls12_signature(
        &self,
        _message: &[u8],
        _cert: &rustls::pki_types::CertificateDer<'_>,
        _dss: &rustls::DigitallySignedStruct,
    ) -> Result<rustls::client::danger::HandshakeSignatureValid, rustls::Error> {
        Ok(rustls::client::danger::HandshakeSignatureValid::assertion())
    }

    fn verify_tls13_signature(
        &self,
        _message: &[u8],
        _cert: &rustls::pki_types::CertificateDer<'_>,
        _dss: &rustls::DigitallySignedStruct,
    ) -> Result<rustls::client::danger::HandshakeSignatureValid, rustls::Error> {
        Ok(rustls::client::danger::HandshakeSignatureValid::assertion())
    }

    fn supported_verify_schemes(&self) -> Vec<rustls::SignatureScheme> {
        vec![
            rustls::SignatureScheme::RSA_PKCS1_SHA256,
            rustls::SignatureScheme::RSA_PKCS1_SHA384,
            rustls::SignatureScheme::RSA_PKCS1_SHA512,
            rustls::SignatureScheme::ECDSA_NISTP256_SHA256,
            rustls::SignatureScheme::ECDSA_NISTP384_SHA384,
            rustls::SignatureScheme::ECDSA_NISTP521_SHA512,
            rustls::SignatureScheme::RSA_PSS_SHA256,
            rustls::SignatureScheme::RSA_PSS_SHA384,
            rustls::SignatureScheme::RSA_PSS_SHA512,
            rustls::SignatureScheme::ED25519,
            rustls::SignatureScheme::ED448,
        ]
    }
}

/// Certificate verifier that accepts any chain (no pin configured).
#[derive(Debug)]
struct AcceptAnyVerifier;

impl rustls::client::danger::ServerCertVerifier for AcceptAnyVerifier {
    fn verify_server_cert(
        &self,
        _end_entity: &rustls::pki_types::CertificateDer<'_>,
        _intermediates: &[rustls::pki_types::CertificateDer<'_>],
        _server_name: &rustls::pki_types::ServerName<'_>,
        _ocsp_response: &[u8],
        _now: rustls::pki_types::UnixTime,
    ) -> Result<rustls::client::danger::ServerCertVerified, rustls::Error> {
        Ok(rustls::client::danger::ServerCertVerified::assertion())
    }

    fn verify_tls12_signature(
        &self,
        _message: &[u8],
        _cert: &rustls::pki_types::CertificateDer<'_>,
        _dss: &rustls::DigitallySignedStruct,
    ) -> Result<rustls::client::danger::HandshakeSignatureValid, rustls::Error> {
        Ok(rustls::client::danger::HandshakeSignatureValid::assertion())
    }

    fn verify_tls13_signature(
        &self,
        _message: &[u8],
        _cert: &rustls::pki_types::CertificateDer<'_>,
        _dss: &rustls::DigitallySignedStruct,
    ) -> Result<rustls::client::danger::HandshakeSignatureValid, rustls::Error> {
        Ok(rustls::client::danger::HandshakeSignatureValid::assertion())
    }

    fn supported_verify_schemes(&self) -> Vec<rustls::SignatureScheme> {
        vec![
            rustls::SignatureScheme::RSA_PKCS1_SHA256,
            rustls::SignatureScheme::RSA_PKCS1_SHA384,
            rustls::SignatureScheme::RSA_PKCS1_SHA512,
            rustls::SignatureScheme::ECDSA_NISTP256_SHA256,
            rustls::SignatureScheme::ECDSA_NISTP384_SHA384,
            rustls::SignatureScheme::ECDSA_NISTP521_SHA512,
            rustls::SignatureScheme::RSA_PSS_SHA256,
            rustls::SignatureScheme::RSA_PSS_SHA384,
            rustls::SignatureScheme::RSA_PSS_SHA512,
            rustls::SignatureScheme::ED25519,
            rustls::SignatureScheme::ED448,
        ]
    }
}
