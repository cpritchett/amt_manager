//! amt_manager Relay Server
//!
//! Bridges mobile clients to Intel AMT devices on the local network.
//! Handles:
//! - Device discovery (RMCP presence ping + SSDP via `amt_manager-core`)
//! - WSMAN proxy with Digest authentication using stored credentials
//! - KVM/SOL WebSocket relay for video and serial streams
//! - Credential storage (encrypted at rest with AES-256-GCM)

use axum::{
    extract::{
        ws::{Message, WebSocket},
        Query, State, WebSocketUpgrade,
    },
    http::{HeaderMap, Request, StatusCode},
    middleware::{self, Next},
    response::{IntoResponse, Response},
    routing::{get, post},
    Json, Router,
};
use futures_util::{SinkExt, StreamExt};
use amt_manager_core::cira::{self, Protocol, ServerMessage};
use amt_manager_core::wsman::{self, AmtWsmanClient, SoapRequest};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::pin::Pin;
use std::sync::Arc;
use std::time::Duration;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpStream;
use tokio::sync::Mutex;
use uuid::Uuid;

/// Type-erased read/write half of a redirection connection. `tokio::io`'s
/// own traits are used so the blanket `AsyncReadExt`/`AsyncWriteExt` impls
/// (and `tokio::io::split`) apply directly.
type BoxedIo = Pin<Box<dyn AsyncIo + Send>>;

/// Combined async I/O trait object helper (two non-auto traits require an
/// intermediate trait alias).
trait AsyncIo: tokio::io::AsyncRead + tokio::io::AsyncWrite {}
impl<T: tokio::io::AsyncRead + tokio::io::AsyncWrite + Unpin> AsyncIo for T {}

// ============================================================================
// Types
// ============================================================================

/// Optional scan range supplied by a discovery request.
#[derive(Debug, Default, Deserialize)]
struct DiscoveryRequest {
    range: Option<String>,
}

/// AMT device info (from discovery).
/// Field names match the Flutter client's `AmtDevice.fromJson` contract.
#[derive(Debug, Clone, Serialize, Deserialize)]
struct DeviceInfo {
    id: String,
    name: String,
    #[serde(rename = "ipAddress")]
    ip_address: String,
    #[serde(rename = "httpPort")]
    http_port: u16,
    #[serde(rename = "httpsPort")]
    https_port: u16,
    #[serde(rename = "useTls", default = "default_use_tls")]
    use_tls: bool,
    #[serde(rename = "amtVersion")]
    amt_version: String,
    manufacturer: String,
    model: String,
    #[serde(rename = "serialNumber")]
    serial_number: String,
    uuid: String,
    #[serde(rename = "isOnline")]
    is_online: bool,
    management_mode: String,
    tags: Vec<String>,
    /// Milliseconds since epoch, as expected by the client.
    #[serde(rename = "lastSeen", alias = "managementMode")]
    last_seen: i64,
    /// SHA-256 fingerprint of the device's TLS certificate (lowercase hex,
    /// no colons). Empty when unknown. Used to enforce certificate pinning
    /// on relayed connections; `default` keeps old persisted state loadable.
    #[serde(rename = "certFingerprint", default)]
    cert_fingerprint: String,
}

impl DeviceInfo {
    fn new(host: &str, http_port: u16) -> Self {
        let now_ms = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_or(0, |d| i64::try_from(d.as_millis()).unwrap_or(i64::MAX));
        Self {
            id: Uuid::new_v4().to_string(),
            name: host.to_string(),
            ip_address: host.to_string(),
            http_port,
            https_port: if http_port == 16992 {
                16993
            } else {
                http_port + 1
            },
            use_tls: http_port == 16993,
            amt_version: "Unknown".to_string(),
            manufacturer: "Intel".to_string(),
            model: "AMT Device".to_string(),
            serial_number: String::new(),
            uuid: String::new(),
            is_online: true,
            management_mode: "out-of-band".to_string(),
            tags: Vec::new(),
            last_seen: now_ms,
            cert_fingerprint: String::new(),
        }
    }

    /// Build a client-facing record from a core [`amt_manager_core::DeviceInfo`].
    fn from_core(core_device: &amt_manager_core::DeviceInfo) -> Self {
        let mut device = Self::new(&core_device.host, core_device.port);
        device.use_tls = core_device.port == 16993;
        device.id = core_device.id.clone();
        device.amt_version = core_device.version.clone();
        device.manufacturer = core_device.manufacturer.clone();
        device.model = core_device.model.clone();
        device.serial_number = core_device.serial_number.clone();
        device.uuid = if core_device.mac_address.is_empty() {
            String::new()
        } else {
            core_device.mac_address.clone()
        };
        device.management_mode = core_device.mode.to_ascii_lowercase();
        device.tags = vec![core_device.status.clone()];
        device.cert_fingerprint = core_device.cert_fingerprint.clone();
        device
    }
}

/// KVM/SOL session state.
///
/// The device-side CIRA redirection connection is opened lazily when the
/// client attaches its WebSocket (`/ws/kvm` or `/ws/serial`), because the
/// handshake must happen on the same TCP connection that carries the stream.
#[derive(Debug, Clone)]
struct KvmSessionState {
    device_host: String,
    username: String,
    password: String,
    /// Which redirection mux this session opens (`Kvm` or `Sol`).
    protocol: Protocol,
    /// Pinned leaf-certificate fingerprint (normalized lowercase hex) for the
    /// TLS redirection port 16995. When set, the bridge connects over TLS and
    /// hard-fails unless the device certificate matches.
    cert_pin: Option<String>,
}

/// Normalize a certificate fingerprint for comparison: strip colons/spaces
/// and lowercase. The core emits bare lowercase hex; UI-formatted pins may be
/// uppercase with colons.
fn normalize_fingerprint(fp: &str) -> String {
    fp.chars()
        .filter(|c| *c != ':' && !c.is_whitespace())
        .collect::<String>()
        .to_ascii_lowercase()
}

/// Build a rustls [`ClientConfig`] that accepts any chain but refuses to
/// complete the handshake unless the server's leaf certificate matches the
/// pinned SHA-256 fingerprint. AMT devices ship factory self-signed certs, so
/// chain validation is intentionally skipped — the pin carries all trust.
fn build_pinned_client_config(pin: Vec<u8>) -> Arc<rustls::ClientConfig> {
    let config = rustls::ClientConfig::builder_with_provider(Arc::new(
        rustls::crypto::aws_lc_rs::default_provider(),
    ))
    .with_safe_default_protocol_versions()
    .expect("aws-lc-rs provider supports TLS 1.2 and 1.3")
    .dangerous()
    .with_custom_certificate_verifier(Arc::new(PinVerifier { pin }))
    .with_no_client_auth();
    Arc::new(config)
}

/// Certificate verifier that skips chain validation but enforces an exact
/// SHA-256 match against the server's leaf certificate.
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
        // at least one (normally the leaf). This keeps enforcement strict
        // while tolerating odd chains some AMT firmware presents.
        use sha2::Digest;
        let matches = std::iter::once(end_entity.as_ref())
            .chain(intermediates.iter().map(|cert| cert.as_ref()))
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

/// Relay server state (shared across handlers via axum State)
#[derive(Clone)]
struct RelayState {
    devices: Arc<Mutex<Vec<DeviceInfo>>>,
    kvm_sessions: Arc<Mutex<HashMap<String, KvmSessionState>>>,
    websocket_tickets: Arc<Mutex<HashMap<String, WebSocketTicket>>>,
    credentials: Arc<Mutex<HashMap<String, CredentialEntry>>>,
    /// AES-256-GCM key for credential encryption, loaded at startup.
    crypto_key: Arc<[u8; 32]>,
    /// Shared secret required on HTTP requests via `X-Relay-Token`.
    /// WebSocket upgrades require a short-lived, one-use ticket issued by the
    /// corresponding start endpoint. `None` fails closed.
    auth_token: Option<Arc<str>>,
    /// SHA-256 fingerprint of the TLS certificate, exposed via `/health` so
    /// clients can verify trust-on-first-use pins out-of-band.
    tls_fingerprint: Arc<str>,
    /// Directory used to persist devices and encrypted credentials across
    /// restarts. `None` keeps everything in memory only.
    data_dir: Option<std::path::PathBuf>,
}

impl RelayState {
    fn is_authenticated(&self, headers: &HeaderMap, query: &HashMap<String, String>) -> bool {
        match &self.auth_token {
            None => false,
            Some(token) => {
                let ticket_ok = headers
                    .get("x-relay-ticket-validated")
                    .and_then(|v| v.to_str().ok())
                    .is_some_and(|v| v == "1");
                let header_ok = headers
                    .get("x-relay-token")
                    .and_then(|v| v.to_str().ok())
                    .is_some_and(|v| v == &**token);
                let _ = query;
                ticket_ok || header_ok
            }
        }
    }

    async fn issue_websocket_ticket(&self, session_id: &str) -> String {
        let ticket = Uuid::new_v4().to_string();
        let mut tickets = self.websocket_tickets.lock().await;
        let now = std::time::Instant::now();
        tickets.retain(|_, entry| entry.expires_at > now);
        tickets.insert(
            ticket.clone(),
            WebSocketTicket {
                session_id: session_id.to_string(),
                expires_at: now + Duration::from_secs(60),
            },
        );
        ticket
    }

    async fn consume_websocket_ticket(&self, ticket: &str, session_id: &str) -> bool {
        if ticket.is_empty() || session_id.is_empty() {
            return false;
        }
        let mut tickets = self.websocket_tickets.lock().await;
        let Some(entry) = tickets.remove(ticket) else {
            return false;
        };
        entry.expires_at > std::time::Instant::now() && entry.session_id == session_id
    }
}

#[derive(Debug, Clone)]
struct WebSocketTicket {
    session_id: String,
    expires_at: std::time::Instant,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
struct CredentialEntry {
    device_id: String,
    username: String,
    /// AES-256-GCM sealed password: base64(nonce || ciphertext || tag).
    password_encrypted: String,
}

/// Request types for API endpoints
#[derive(Deserialize)]
struct AddDeviceRequest {
    host: String,
    port: u16,
    username: String,
    password: String,
    #[serde(default)]
    use_tls: Option<bool>,
}

fn default_use_tls() -> bool {
    true
}

/// KVM start request from the Flutter client (`deviceId` only)
#[derive(Deserialize)]
struct KvmStartRequest {
    #[serde(rename = "deviceId")]
    device_id: String,
}

/// KVM stop request from the Flutter client
#[derive(Deserialize)]
struct KvmStopRequest {
    #[serde(rename = "sessionId")]
    session_id: String,
}

/// IDER start request from the Flutter client
#[derive(Deserialize)]
struct IderStartRequest {
    #[serde(rename = "deviceId")]
    device_id: String,
    #[serde(rename = "isoPath")]
    iso_path: String,
}

/// IDER stop request from the Flutter client
#[derive(Deserialize)]
struct IderStopRequest {
    #[serde(rename = "sessionId")]
    session_id: String,
}

/// WSMAN proxy request from the Flutter client
#[derive(Deserialize)]
struct WsmanProxyRequest {
    #[serde(rename = "deviceId")]
    device_id: String,
    action: String,
    body: String,
}

// ============================================================================
// Credential Encryption (AES-256-GCM)
// ============================================================================

mod crypto {
    use aes_gcm::{
        aead::{Aead, KeyInit},
        Aes256Gcm, Nonce,
    };
    use base64::Engine as _;

    /// Seal `plaintext` with a 32-byte key. Output: base64(nonce || ct || tag).
    pub fn encrypt(key: &[u8; 32], plaintext: &str) -> anyhow::Result<String> {
        let cipher = Aes256Gcm::new_from_slice(key)?;
        let mut nonce_bytes = [0u8; 12];
        getrandom_bytes(&mut nonce_bytes)?;
        let nonce = Nonce::from_slice(&nonce_bytes);
        let ciphertext = cipher
            .encrypt(nonce, plaintext.as_bytes())
            .map_err(|_| anyhow::anyhow!("encryption failed"))?;

        let mut out = Vec::with_capacity(12 + ciphertext.len());
        out.extend_from_slice(&nonce_bytes);
        out.extend_from_slice(&ciphertext);
        Ok(base64::engine::general_purpose::STANDARD.encode(out))
    }

    /// Open a value produced by [`encrypt`].
    pub fn decrypt(key: &[u8; 32], sealed: &str) -> anyhow::Result<String> {
        let raw = base64::engine::general_purpose::STANDARD.decode(sealed)?;
        if raw.len() <= 12 {
            anyhow::bail!("sealed blob too short");
        }
        let (nonce_bytes, ciphertext) = raw.split_at(12);
        let cipher = Aes256Gcm::new_from_slice(key)?;
        let plaintext = cipher
            .decrypt(Nonce::from_slice(nonce_bytes), ciphertext)
            .map_err(|_| anyhow::anyhow!("decryption failed — wrong key or corrupted data"))?;
        String::from_utf8(plaintext).map_err(Into::into)
    }

    fn getrandom_bytes(buf: &mut [u8]) -> anyhow::Result<()> {
        use rand::RngCore;
        rand::rng().fill_bytes(buf);
        Ok(())
    }
}

/// Load or create the relay's credential-encryption key.
///
/// Priority:
/// 1. `RELAY_CRYPTO_KEY` (64 hex chars).
/// 2. A key file inside the data directory (`relay.key`, mode 0600), created
///    on first run so credentials survive restarts.
/// 3. An ephemeral random key (credentials do not survive restarts).
fn load_crypto_key(data_dir: Option<&std::path::Path>) -> [u8; 32] {
    if let Ok(hex_key) = std::env::var("RELAY_CRYPTO_KEY") {
        if let Ok(bytes) = hex::decode(hex_key.trim()) {
            if bytes.len() == 32 {
                let mut key = [0u8; 32];
                key.copy_from_slice(&bytes);
                return key;
            }
        }
        tracing::warn!("RELAY_CRYPTO_KEY set but not 32 bytes of hex; ignoring");
    }

    if let Some(dir) = data_dir {
        let key_path = dir.join("relay.key");
        if key_path.exists() {
            if let Ok(hex_key) = std::fs::read_to_string(&key_path) {
                if let Ok(bytes) = hex::decode(hex_key.trim()) {
                    if bytes.len() == 32 {
                        let mut key = [0u8; 32];
                        key.copy_from_slice(&bytes);
                        tracing::info!("Loaded credential key from {}", key_path.display());
                        return key;
                    }
                }
            }
            tracing::warn!(
                "Key file {} is corrupt; generating a new key",
                key_path.display()
            );
        } else {
            use rand::RngCore;
            let mut key = [0u8; 32];
            rand::rng().fill_bytes(&mut key);
            let hex_key = hex::encode(key);
            if std::fs::create_dir_all(dir).is_ok() {
                #[cfg(unix)]
                {
                    use std::os::unix::fs::PermissionsExt;
                    if std::fs::write(&key_path, &hex_key).is_ok() {
                        let _ = std::fs::set_permissions(
                            &key_path,
                            std::fs::Permissions::from_mode(0o600),
                        );
                        tracing::info!("Created credential key at {}", key_path.display());
                        return key;
                    }
                }
                #[cfg(not(unix))]
                if std::fs::write(&key_path, &hex_key).is_ok() {
                    tracing::info!("Created credential key at {}", key_path.display());
                    return key;
                }
            }
            tracing::warn!(
                "Cannot write key file {}; using ephemeral key",
                key_path.display()
            );
        }
    }

    use rand::RngCore;
    let mut key = [0u8; 32];
    rand::rng().fill_bytes(&mut key);
    tracing::warn!("Using ephemeral credential key — set RELAY_CRYPTO_KEY for persistence");
    key
}

/// Resolve the data directory used for persistence.
/// Override with `RELAY_DATA_DIR`; defaults to the platform app-data dir.
fn resolve_data_dir() -> Option<std::path::PathBuf> {
    if let Ok(dir) = std::env::var("RELAY_DATA_DIR") {
        if !dir.is_empty() {
            return Some(std::path::PathBuf::from(dir));
        }
    }
    #[cfg(target_os = "macos")]
    {
        std::env::var("HOME").ok().map(|home| {
            std::path::PathBuf::from(home).join("Library/Application Support/amt_manager-relay")
        })
    }
    #[cfg(target_os = "windows")]
    {
        return std::env::var("APPDATA")
            .ok()
            .map(|appdata| std::path::PathBuf::from(appdata).join("amt_manager-relay"));
    }
    #[cfg(all(unix, not(target_os = "macos")))]
    {
        std::env::var("HOME")
            .ok()
            .map(|home| std::path::PathBuf::from(home).join(".local/share/amt_manager-relay"))
    }
    #[cfg(not(any(target_os = "macos", target_os = "windows", unix)))]
    {
        None
    }
}

/// TLS identity for the relay listener.
struct TlsIdentity {
    /// PEM-encoded certificate chain (leaf first).
    cert_pem: String,
    /// PEM-encoded private key matching `cert_pem`.
    key_pem: String,
    /// SHA-256 fingerprint of the leaf certificate, hex with colons
    /// (e.g. `9E:3A:...`). Shown to clients during trust-on-first-use.
    fingerprint: String,
}

/// Load or create the relay's TLS certificate. The relay always serves HTTPS/WSS.
///
/// Priority:
/// 1. `RELAY_TLS_CERT` + `RELAY_TLS_KEY` — paths to a PEM certificate and key
///    (the supported production path; use a CA-issued cert here).
/// 2. A persistent self-signed certificate in the data directory
///    (`relay-cert.pem` / `relay-key.pem`, key mode 0600), generated on first
///    run so the fingerprint stays stable across restarts. Clients pin it via
///    trust-on-first-use.
fn load_tls_identity(data_dir: Option<&std::path::Path>) -> anyhow::Result<TlsIdentity> {
    // 1. Operator-provided certificate.
    let cert_env = std::env::var("RELAY_TLS_CERT")
        .ok()
        .filter(|s| !s.trim().is_empty());
    let key_env = std::env::var("RELAY_TLS_KEY")
        .ok()
        .filter(|s| !s.trim().is_empty());
    if cert_env.is_some() || key_env.is_some() {
        let cert_path = cert_env.ok_or_else(|| {
            anyhow::anyhow!("RELAY_TLS_CERT is set but RELAY_TLS_KEY is not (or vice versa)")
        })?;
        let key_path = key_env.ok_or_else(|| {
            anyhow::anyhow!("RELAY_TLS_KEY is set but RELAY_TLS_CERT is not (or vice versa)")
        })?;
        let cert_pem = std::fs::read_to_string(&cert_path)
            .map_err(|e| anyhow::anyhow!("cannot read RELAY_TLS_CERT {cert_path}: {e}"))?;
        let key_pem = std::fs::read_to_string(&key_path)
            .map_err(|e| anyhow::anyhow!("cannot read RELAY_TLS_KEY {key_path}: {e}"))?;
        let fingerprint = pem_fingerprint(&cert_pem)?;
        tracing::info!(
            "Using operator-provided TLS certificate from {} (SHA-256 {fingerprint})",
            cert_path
        );
        return Ok(TlsIdentity {
            cert_pem,
            key_pem,
            fingerprint,
        });
    }

    // 2. Persistent self-signed certificate in the data directory.
    if let Some(dir) = data_dir {
        let cert_path = dir.join("relay-cert.pem");
        let key_path = dir.join("relay-key.pem");
        if cert_path.exists() && key_path.exists() {
            let cert_pem = std::fs::read_to_string(&cert_path)?;
            let key_pem = std::fs::read_to_string(&key_path)?;
            let fingerprint = pem_fingerprint(&cert_pem)?;
            tracing::info!(
                "Loaded self-signed TLS certificate from {} (SHA-256 {fingerprint})",
                cert_path.display()
            );
            return Ok(TlsIdentity {
                cert_pem,
                key_pem,
                fingerprint,
            });
        }
        std::fs::create_dir_all(dir)?;
        let cert = rcgen::generate_simple_self_signed(vec![
            "localhost".to_string(),
            "relay.local".to_string(),
        ])?;
        let cert_pem = cert.cert.pem();
        let key_pem = cert.key_pair.serialize_pem();
        std::fs::write(&cert_path, &cert_pem)?;
        std::fs::write(&key_path, &key_pem)?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&key_path, std::fs::Permissions::from_mode(0o600))?;
        }
        let fingerprint = pem_fingerprint(&cert_pem)?;
        tracing::info!(
            "Generated self-signed TLS certificate at {} (SHA-256 {fingerprint})",
            cert_path.display()
        );
        return Ok(TlsIdentity {
            cert_pem,
            key_pem,
            fingerprint,
        });
    }

    // 3. No data directory: generate an ephemeral certificate.
    let cert = rcgen::generate_simple_self_signed(vec!["localhost".to_string()])?;
    let cert_pem = cert.cert.pem();
    let key_pem = cert.key_pair.serialize_pem();
    let fingerprint = pem_fingerprint(&cert_pem)?;
    tracing::warn!(
        "No data directory available; using EPHEMERAL self-signed TLS certificate \
         (SHA-256 {fingerprint}) — clients must re-pin after every restart"
    );
    Ok(TlsIdentity {
        cert_pem,
        key_pem,
        fingerprint,
    })
}

/// SHA-256 fingerprint of the first PEM certificate, formatted as colon-separated
/// uppercase hex pairs (matches what most TLS inspection tools display).
fn pem_fingerprint(cert_pem: &str) -> anyhow::Result<String> {
    let mut reader = std::io::BufReader::new(cert_pem.as_bytes());
    let cert = rustls_pemfile::certs(&mut reader)
        .next()
        .ok_or_else(|| anyhow::anyhow!("no PEM certificate found"))??;
    use sha2::Digest;
    let digest = sha2::Sha256::digest(&cert);
    let parts: Vec<String> = digest.iter().map(|b| format!("{b:02X}")).collect();
    Ok(parts.join(":"))
}

// ============================================================================
// Persistence
// ============================================================================

/// Persisted snapshot of devices and encrypted credentials.
#[derive(Serialize, Deserialize, Default)]
struct PersistedState {
    devices: Vec<DeviceInfo>,
    credentials: HashMap<String, CredentialEntry>,
}

fn state_file_path(data_dir: &std::path::Path) -> std::path::PathBuf {
    data_dir.join("relay-state.json")
}

/// Load persisted devices/credentials into shared state at startup.
async fn load_persisted_state(state: &RelayState) {
    let Some(dir) = &state.data_dir else { return };
    let path = state_file_path(dir);
    if !path.exists() {
        return;
    }
    match std::fs::read_to_string(&path) {
        Ok(contents) => match serde_json::from_str::<PersistedState>(&contents) {
            Ok(persisted) => {
                let mut devices = state.devices.lock().await;
                let mut credentials = state.credentials.lock().await;
                for device in persisted.devices {
                    match devices.iter_mut().find(|d| d.id == device.id) {
                        Some(existing) => *existing = device,
                        None => devices.push(device),
                    }
                }
                for (key, entry) in persisted.credentials {
                    credentials.insert(key, entry);
                }
                tracing::info!(
                    "Restored {} device(s) and {} credential(s) from {}",
                    devices.len(),
                    credentials.len(),
                    path.display()
                );
            }
            Err(err) => tracing::warn!("Persisted state at {} is corrupt: {err}", path.display()),
        },
        Err(err) => tracing::warn!("Cannot read {}: {err}", path.display()),
    }
}

/// Write the current devices/credentials snapshot to disk (best effort).
async fn save_persisted_state(state: &RelayState) {
    let Some(dir) = &state.data_dir else { return };
    if let Err(err) = std::fs::create_dir_all(dir) {
        tracing::warn!("Cannot create data dir {}: {err}", dir.display());
        return;
    }
    let snapshot = PersistedState {
        devices: state.devices.lock().await.clone(),
        credentials: state.credentials.lock().await.clone(),
    };
    let path = state_file_path(dir);
    match serde_json::to_string_pretty(&snapshot) {
        Ok(json) => {
            if let Err(err) = std::fs::write(&path, json) {
                tracing::warn!("Cannot write {}: {err}", path.display());
            }
        }
        Err(err) => tracing::warn!("Cannot serialize state: {err}"),
    }
}

// ============================================================================
// Main Entry Point
// ============================================================================

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    // Initialize logging
    tracing_subscriber::fmt().with_target(false).init();

    let data_dir = resolve_data_dir();
    let tls = load_tls_identity(data_dir.as_deref())?;
    let auth_token = std::env::var("RELAY_AUTH_TOKEN")
        .ok()
        .map(|t| t.trim().to_string())
        .filter(|t| !t.is_empty())
        .map(Arc::from);

    let auth_token = auth_token.ok_or_else(|| {
        anyhow::anyhow!("RELAY_AUTH_TOKEN is required; refusing to start an unauthenticated relay")
    })?;
    tracing::info!("Relay authentication enabled (X-Relay-Token required)");

    let state = RelayState {
        devices: Arc::new(Mutex::new(Vec::new())),
        kvm_sessions: Arc::new(Mutex::new(HashMap::new())),
        websocket_tickets: Arc::new(Mutex::new(HashMap::new())),
        credentials: Arc::new(Mutex::new(HashMap::new())),
        crypto_key: Arc::new(load_crypto_key(data_dir.as_deref())),
        auth_token: Some(auth_token),
        data_dir,
        tls_fingerprint: Arc::from(tls.fingerprint.as_str()),
    };

    // Restore devices/credentials from a previous run, if any.
    load_persisted_state(&state).await;

    // Background discovery: scan the local subnet periodically so the device
    // list stays fresh without the client having to trigger it.
    let bg_state = state.clone();
    tokio::spawn(async move {
        loop {
            run_discovery_scan(&bg_state, None).await;
            save_persisted_state(&bg_state).await;
            tokio::time::sleep(std::time::Duration::from_secs(120)).await;
        }
    });

    // Build router
    let app = Router::new()
        // API endpoints (paths and methods match the Flutter client services)
        .route("/api/discover", post(handler_discover))
        .route("/api/devices", get(handler_list_devices))
        .route("/api/devices", post(handler_add_device))
        .route("/api/devices", axum::routing::delete(handler_delete_device))
        .route("/api/credentials", post(handler_save_credentials))
        .route(
            "/api/credentials/validate",
            post(handler_validate_credentials),
        )
        .route("/api/wsman/proxy", post(handler_wsman_proxy))
        .route("/api/kvm/start", post(handler_start_kvm))
        .route("/api/kvm/stop", post(handler_stop_kvm))
        .route("/api/ider/start", post(handler_start_ider))
        .route("/api/ider/stop", post(handler_stop_ider))
        .route("/api/serial/start", post(handler_start_serial))
        // WebSocket endpoints
        .route("/ws/kvm", get(handler_ws_kvm))
        .route("/ws/serial", get(handler_ws_serial))
        // Health check
        .route("/health", get(handler_health))
        // State
        .with_state(state.clone())
        .layer(middleware::from_fn_with_state(state, relay_auth_middleware));

    // Port defaults to 3001 to match the Flutter client's default relay URL;
    // override with the RELAY_PORT environment variable.
    let port = std::env::var("RELAY_PORT").unwrap_or_else(|_| "3001".to_string());
    let addr = format!("0.0.0.0:{port}");

    // TLS is always on. Build a rustls server config from the loaded identity.
    let mut reader = std::io::BufReader::new(tls.cert_pem.as_bytes());
    let mut cert_chain: Vec<_> =
        rustls_pemfile::certs(&mut reader).collect::<Result<Vec<_>, _>>()?;
    let server_cert = cert_chain.remove(0);
    let private_key =
        rustls_pemfile::private_key(&mut std::io::BufReader::new(tls.key_pem.as_bytes()))?
            .ok_or_else(|| anyhow::anyhow!("no PEM private key in TLS identity"))?;
    let tls_config = rustls::ServerConfig::builder_with_provider(Arc::new(
        rustls::crypto::aws_lc_rs::default_provider(),
    ))
    .with_safe_default_protocol_versions()
    .expect("ring provider supports TLS 1.2 and 1.3")
    .with_no_client_auth()
    .with_single_cert(vec![server_cert], private_key)?;
    let acceptor = tokio_rustls::TlsAcceptor::from(Arc::new(tls_config));

    tracing::info!("AMT Manager Relay Server starting on https://{addr} (TLS)");
    let listener = tokio::net::TcpListener::bind(&addr).await?;

    loop {
        let (stream, peer) = match listener.accept().await {
            Ok(pair) => pair,
            Err(e) => {
                tracing::error!("accept failed: {e}");
                continue;
            }
        };
        let acceptor = acceptor.clone();
        let app = app.clone();
        tokio::spawn(async move {
            let stream = match acceptor.accept(stream).await {
                Ok(s) => s,
                Err(e) => {
                    tracing::debug!("TLS handshake failed from {peer}: {e}");
                    return;
                }
            };
            let builder =
                hyper_util::server::conn::auto::Builder::new(hyper_util::rt::TokioExecutor::new());
            let conn = builder.serve_connection_with_upgrades(
                hyper_util::rt::TokioIo::new(stream),
                hyper_util::service::TowerToHyperService::new(app),
            );
            if let Err(e) = conn.await {
                tracing::debug!("connection error from {peer}: {e}");
            }
        });
    }
}

// ============================================================================
// Discovery
// ============================================================================

/// Run one RMCP+SSDP discovery sweep and merge results into shared state.
async fn run_discovery_scan(state: &RelayState, range: Option<&str>) {
    tracing::info!(range = ?range, "Discovery scan starting");
    match amt_manager_core::discover::discover_amd_devices(5, range).await {
        Ok(found) => {
            let mut devices = state.devices.lock().await;
            for core_device in &found {
                let record = DeviceInfo::from_core(core_device);
                match devices
                    .iter_mut()
                    .find(|d| d.ip_address == record.ip_address)
                {
                    Some(existing) => *existing = record,
                    None => devices.push(record),
                }
            }
            tracing::info!("Discovery found {} device(s)", found.len());
        }
        Err(err) => tracing::warn!("Discovery scan failed: {err}"),
    }
}

// ============================================================================
// API Handlers
// ============================================================================

/// Reject unauthenticated requests with 401 unless a token is configured.
fn ensure_authenticated(
    state: &RelayState,
    headers: &HeaderMap,
    query: &HashMap<String, String>,
) -> Result<(), StatusCode> {
    if state.is_authenticated(headers, query) {
        Ok(())
    } else {
        Err(StatusCode::UNAUTHORIZED)
    }
}

async fn relay_auth_middleware(
    State(state): State<RelayState>,
    mut request: Request<axum::body::Body>,
    next: Next,
) -> Response {
    if request.uri().path() == "/health" {
        return next.run(request).await;
    }

    let mut query = HashMap::new();
    if let Some(raw_query) = request.uri().query() {
        for pair in raw_query.split('&') {
            if let Some((key, value)) = pair.split_once('=') {
                let key = key.replace('+', " ");
                let value = value.replace('+', " ");
                query.insert(key, value);
            }
        }
    }

    if let (Some(ticket), Some(session)) = (query.get("ticket"), query.get("session")) {
        if state.consume_websocket_ticket(ticket, session).await {
            request.headers_mut().insert(
                "x-relay-ticket-validated",
                "1".parse().expect("valid header"),
            );
        }
    }

    match ensure_authenticated(&state, request.headers(), &query) {
        Ok(()) => next.run(request).await,
        Err(status) => status.into_response(),
    }
}

async fn handler_health(State(state): State<RelayState>) -> impl IntoResponse {
    Json(serde_json::json!({
        "status": "ok",
        "version": "0.1.0",
        "tls": true,
        "certFingerprint": &*state.tls_fingerprint,
    }))
}

/// Trigger an immediate discovery scan (POST /api/discover).
async fn handler_discover(
    state: axum::extract::State<RelayState>,
    headers: HeaderMap,
    body: Option<Json<DiscoveryRequest>>,
) -> axum::response::Response {
    let query = HashMap::new();
    if let Err(status) = ensure_authenticated(&state, &headers, &query) {
        return status.into_response();
    }
    let range = body
        .and_then(|Json(request)| request.range)
        .map(|value| value.trim().to_string())
        .filter(|value| !value.is_empty());
    if let Some(range_value) = range.as_deref() {
        match amt_manager_core::discover::parse_ipv4_range(range_value) {
            Some(parsed) if parsed.len() <= 65_536 => {}
            _ => {
                return (
                    StatusCode::BAD_REQUEST,
                    Json(serde_json::json!({
                        "status": "error",
                        "error": "Invalid scan range. Use an IPv4 address, CIDR subnet /16-/32, or inclusive IP range.",
                    })),
                )
                    .into_response();
            }
        }
    }
    tracing::info!(range = ?range, "Discovery requested by client");
    run_discovery_scan(&state, range.as_deref()).await;
    save_persisted_state(&state).await;
    let devices = state.devices.lock().await;
    Json(serde_json::json!({
        "status": "ok",
        "count": devices.len(),
    }))
    .into_response()
}

/// List discovered devices (GET /api/devices) — response shape matches
/// what the Flutter DiscoveryService expects: `{"devices": [...]}`.
async fn handler_list_devices(
    state: axum::extract::State<RelayState>,
    headers: HeaderMap,
    Query(query): Query<HashMap<String, String>>,
) -> axum::response::Response {
    if let Err(status) = ensure_authenticated(&state, &headers, &query) {
        return status.into_response();
    }
    let devices = state.devices.lock().await;
    Json(serde_json::json!({
        "devices": devices.clone(),
    }))
    .into_response()
}

/// Register a device manually and store its credentials (POST /api/devices).
async fn handler_add_device(
    state: axum::extract::State<RelayState>,
    headers: HeaderMap,
    Query(query): Query<HashMap<String, String>>,
    Json(req): Json<AddDeviceRequest>,
) -> axum::response::Response {
    if let Err(status) = ensure_authenticated(&state, &headers, &query) {
        return status.into_response();
    }
    tracing::info!("Adding device: {}:{}", req.host, req.port);

    // Verify the device actually speaks AMT WS-MAN before listing it.
    // AMT devices ship factory self-signed certificates, so chain validation
    // is skipped here; the probe captures the leaf fingerprint and stores it
    // on the device record, which later enforces pinning (trust on first use).
    let use_tls = req.use_tls.unwrap_or(req.port == 16993);
    let probe = amt_manager_core::wsman::test_device_connection(
        &req.host,
        req.port,
        &req.username,
        &req.password,
        use_tls,
        true,
    )
    .await;

    let mut device = DeviceInfo::new(&req.host, req.port);
    device.use_tls = use_tls;
    match probe {
        Ok(core_device) => {
            device = DeviceInfo::from_core(&core_device);
            device.id = Uuid::new_v4().to_string(); // stable per-registration id
        }
        Err(err) => {
            tracing::warn!("Device probe failed for {}: {err}", req.host);
        }
    }

    // Store encrypted credentials keyed by the device record id.
    let cred_key = device.id.clone();
    match crypto::encrypt(&state.crypto_key, &req.password) {
        Ok(sealed) => {
            let mut credentials = state.credentials.lock().await;
            credentials.insert(
                cred_key.clone(),
                CredentialEntry {
                    device_id: cred_key.clone(),
                    username: req.username.clone(),
                    password_encrypted: sealed,
                },
            );
        }
        Err(err) => tracing::error!("Failed to encrypt credentials: {err}"),
    }

    let mut devices = state.devices.lock().await;
    devices.push(device.clone());
    drop(devices);
    save_persisted_state(&state).await;

    Json(serde_json::json!({
        "status": "ok",
        "device": device,
    }))
    .into_response()
}

/// Remove a device and its stored credentials (DELETE /api/devices?deviceId=...).
async fn handler_delete_device(
    state: axum::extract::State<RelayState>,
    headers: HeaderMap,
    Query(query): Query<HashMap<String, String>>,
) -> axum::response::Response {
    if let Err(status) = ensure_authenticated(&state, &headers, &query) {
        return status.into_response();
    }
    let Some(device_id) = query.get("deviceId").cloned() else {
        return (
            StatusCode::BAD_REQUEST,
            Json(serde_json::json!({"status": "error", "message": "deviceId required"})),
        )
            .into_response();
    };

    let before = state.devices.lock().await.len();
    state.devices.lock().await.retain(|d| d.id != device_id);
    let removed = state.devices.lock().await.len() < before;

    state.credentials.lock().await.remove(&device_id);
    save_persisted_state(&state).await;

    if removed {
        Json(serde_json::json!({"status": "ok"})).into_response()
    } else {
        (
            StatusCode::NOT_FOUND,
            Json(serde_json::json!({"status": "error", "message": "Unknown device"})),
        )
            .into_response()
    }
}

/// Test credentials against an AMT device without storing a device or credentials.
async fn handler_validate_credentials(
    state: axum::extract::State<RelayState>,
    headers: HeaderMap,
    Query(query): Query<HashMap<String, String>>,
    Json(req): Json<AddDeviceRequest>,
) -> axum::response::Response {
    if let Err(status) = ensure_authenticated(&state, &headers, &query) {
        return status.into_response();
    }

    let use_tls = req.use_tls.unwrap_or(req.port == 16993);
    // AMT devices ship factory self-signed certificates; skip chain validation
    // here (the add-device flow captures and pins the fingerprint instead).
    match amt_manager_core::wsman::test_device_connection(
        &req.host,
        req.port,
        &req.username,
        &req.password,
        use_tls,
        true,
    )
    .await
    {
        Ok(_) => Json(serde_json::json!({
            "status": "ok",
        }))
        .into_response(),
        Err(err) => (
            StatusCode::UNAUTHORIZED,
            Json(serde_json::json!({
                "status": "error",
                "message": err.to_string(),
            })),
        )
            .into_response(),
    }
}

/// Save (or replace) credentials for an existing device (POST /api/credentials).
async fn handler_save_credentials(
    state: axum::extract::State<RelayState>,
    headers: HeaderMap,
    Query(query): Query<HashMap<String, String>>,
    Json(req): Json<AddDeviceRequest>,
) -> axum::response::Response {
    if let Err(status) = ensure_authenticated(&state, &headers, &query) {
        return status.into_response();
    }
    // Key credentials by host:port so they survive device re-registration.
    let cred_key = format!("{}:{}", req.host, req.port);

    match crypto::encrypt(&state.crypto_key, &req.password) {
        Ok(sealed) => {
            let mut credentials = state.credentials.lock().await;
            credentials.insert(
                cred_key.clone(),
                CredentialEntry {
                    device_id: cred_key,
                    username: req.username.clone(),
                    password_encrypted: sealed,
                },
            );
            drop(credentials);
            save_persisted_state(&state).await;
            Json(serde_json::json!({"status": "ok"})).into_response()
        }
        Err(err) => {
            Json(serde_json::json!({"status": "error", "message": err.to_string()})).into_response()
        }
    }
}

/// Look up decrypted credentials for a device id, falling back to host:port.
///
/// Credentials may be keyed either by the device record id (written by
/// `POST /api/devices`) or by `host:port` (written by `POST /api/credentials`).
/// The fallback lets sessions start for devices whose credentials were saved
/// against their address instead of their record id.
async fn lookup_credentials(state: &RelayState, device: &DeviceInfo) -> Option<(String, String)> {
    // Both ports are tried because clients save credentials against
    // whichever port they dialed (HTTP 16992 or HTTPS 16993).
    let host_port_key = format!("{}:{}", device.ip_address, device.http_port);
    let https_port_key = format!("{}:{}", device.ip_address, device.https_port);

    let credentials = state.credentials.lock().await;
    let key = credentials
        .get(&device.id)
        .or_else(|| credentials.get(&host_port_key))
        .or_else(|| credentials.get(&https_port_key))?;
    match crypto::decrypt(&state.crypto_key, &key.password_encrypted) {
        Ok(password) => Some((key.username.clone(), password)),
        Err(err) => {
            tracing::error!("Credential decryption failed for {}: {err}", device.id);
            None
        }
    }
}

/// Start a KVM session (POST /api/kvm/start).
///
/// Registers the session; the CIRA redirection handshake on port 16994 runs
/// when the client attaches to `/ws/kvm`. Returns a session id plus the
/// WebSocket URL the client connects to for the video stream.
async fn handler_start_kvm(
    state: axum::extract::State<RelayState>,
    headers: HeaderMap,
    Query(query): Query<HashMap<String, String>>,
    Json(req): Json<KvmStartRequest>,
) -> axum::response::Response {
    if let Err(status) = ensure_authenticated(&state, &headers, &query) {
        return status.into_response();
    }
    // Resolve the target device and its credentials.
    let (host, username, password, cert_pin) = {
        let devices = state.devices.lock().await;
        match devices.iter().find(|d| d.id == req.device_id) {
            Some(device) => {
                let creds = match lookup_credentials(&state, device).await {
                    Some(c) => c,
                    None => {
                        return Json(serde_json::json!({
                            "status": "error",
                            "message": "No credentials stored for device",
                        }))
                        .into_response();
                    }
                };
                let pin = normalize_fingerprint(&device.cert_fingerprint);
                (
                    device.ip_address.clone(),
                    creds.0,
                    creds.1,
                    if pin.is_empty() { None } else { Some(pin) },
                )
            }
            None => {
                return Json(serde_json::json!({
                    "status": "error",
                    "message": format!("Unknown device {}", req.device_id),
                }))
                .into_response();
            }
        }
    };

    let session_id = Uuid::new_v4().to_string();
    state.kvm_sessions.lock().await.insert(
        session_id.clone(),
        KvmSessionState {
            device_host: host,
            username,
            password,
            protocol: Protocol::Kvm,
            cert_pin,
        },
    );
    let ticket = state.issue_websocket_ticket(&session_id).await;

    // Response shape matches what the Flutter KvmService expects.
    Json(serde_json::json!({
        "sessionId": session_id,
        "wsUrl": format!("/ws/kvm?session={session_id}&ticket={ticket}"),
    }))
    .into_response()
}

/// Stop a KVM session (POST /api/kvm/stop).
///
/// Dropping the registry entry is sufficient: the WebSocket bridge owns the
/// device connection and tears it down when the client disconnects or the
/// session is removed.
async fn handler_stop_kvm(
    state: axum::extract::State<RelayState>,
    headers: HeaderMap,
    Query(query): Query<HashMap<String, String>>,
    Json(req): Json<KvmStopRequest>,
) -> axum::response::Response {
    if let Err(status) = ensure_authenticated(&state, &headers, &query) {
        return status.into_response();
    }
    state.kvm_sessions.lock().await.remove(&req.session_id);
    Json(serde_json::json!({"status": "ok"})).into_response()
}

/// Start an IDER session (POST /api/ider/start).
///
/// Attaches an ISO image to the device via the shared rust-core IDER logic,
/// so mobile clients get IDER without needing the native FFI library.
async fn handler_start_ider(
    state: axum::extract::State<RelayState>,
    headers: HeaderMap,
    Query(query): Query<HashMap<String, String>>,
    Json(req): Json<IderStartRequest>,
) -> axum::response::Response {
    if let Err(status) = ensure_authenticated(&state, &headers, &query) {
        return status.into_response();
    }
    // Resolve the target device and its credentials.
    let (host, port, username, password) = {
        let devices = state.devices.lock().await;
        match devices.iter().find(|d| d.id == req.device_id) {
            Some(device) => {
                let creds = match lookup_credentials(&state, device).await {
                    Some(c) => c,
                    None => {
                        return Json(serde_json::json!({
                            "status": "error",
                            "message": "No credentials stored for device",
                        }))
                        .into_response();
                    }
                };
                (
                    device.ip_address.clone(),
                    device.https_port,
                    creds.0,
                    creds.1,
                )
            }
            None => {
                return Json(serde_json::json!({
                    "status": "error",
                    "message": format!("Unknown device {}", req.device_id),
                }))
                .into_response();
            }
        }
    };

    match amt_manager_core::attach_iso(
        &req.device_id,
        &host,
        port,
        &username,
        &password,
        &req.iso_path,
    )
    .await
    {
        Ok(session) => Json(serde_json::json!({
            "sessionId": session.session_id,
            "deviceId": session.device_id,
            "isoPath": session.iso_path,
            "status": session.status,
        }))
        .into_response(),
        Err(err) => {
            tracing::error!("IDER attach failed for {host}: {err}");
            Json(serde_json::json!({
                "status": "error",
                "message": format!("Failed to attach ISO: {err}"),
            }))
            .into_response()
        }
    }
}

/// Stop an IDER session (POST /api/ider/stop).
///
/// Detaches the media using the device address remembered when the session
/// was started; falls back to a device-id lookup if the client only knows
/// the AMT-side session id.
async fn handler_stop_ider(
    state: axum::extract::State<RelayState>,
    headers: HeaderMap,
    Query(query): Query<HashMap<String, String>>,
    Json(req): Json<IderStopRequest>,
) -> axum::response::Response {
    if let Err(status) = ensure_authenticated(&state, &headers, &query) {
        return status.into_response();
    }

    // Find which device this session belongs to by scanning known devices'
    // sessions is not needed — IDER sessions are stateless on the relay, so
    // resolve via the request's optional deviceId hint or reject.
    let device_id = query.get("deviceId").cloned();
    let Some(device_id) = device_id else {
        return Json(serde_json::json!({
            "status": "error",
            "message": "deviceId query parameter is required to stop an IDER session",
        }))
        .into_response();
    };

    let (host, port, username, password) = {
        let devices = state.devices.lock().await;
        match devices.iter().find(|d| d.id == device_id) {
            Some(device) => {
                let creds = match lookup_credentials(&state, device).await {
                    Some(c) => c,
                    None => {
                        return Json(serde_json::json!({
                            "status": "error",
                            "message": "No credentials stored for device",
                        }))
                        .into_response();
                    }
                };
                (
                    device.ip_address.clone(),
                    device.https_port,
                    creds.0,
                    creds.1,
                )
            }
            None => {
                return Json(serde_json::json!({
                    "status": "error",
                    "message": format!("Unknown device {device_id}"),
                }))
                .into_response();
            }
        }
    };

    match amt_manager_core::detach_iso(&host, port, &username, &password, &req.session_id).await {
        Ok(()) => Json(serde_json::json!({"status": "ok"})).into_response(),
        Err(err) => {
            tracing::warn!("IDER detach failed for {host}: {err}");
            Json(serde_json::json!({
                "status": "error",
                "message": format!("Failed to detach ISO: {err}"),
            }))
            .into_response()
        }
    }
}

/// WSMAN proxy (POST /api/wsman/proxy) — forwards SOAP actions to the
/// target AMT device using stored credentials with Digest authentication.
async fn handler_wsman_proxy(
    state: axum::extract::State<RelayState>,
    headers: HeaderMap,
    Query(query): Query<HashMap<String, String>>,
    Json(req): Json<WsmanProxyRequest>,
) -> axum::response::Response {
    if let Err(status) = ensure_authenticated(&state, &headers, &query) {
        return status.into_response();
    }
    tracing::info!("WSMAN {} for device {}", req.action, req.device_id);

    // Resolve device address, credentials, and certificate pin.
    let (host, port, use_tls, username, password, cert_policy) = {
        let devices = state.devices.lock().await;
        match devices.iter().find(|d| d.id == req.device_id) {
            Some(device) => {
                let creds = match lookup_credentials(&state, device).await {
                    Some(c) => c,
                    None => {
                        return Json(serde_json::json!({
                            "status": "error",
                            "message": "No credentials stored for device",
                        }))
                        .into_response()
                    }
                };
                let policy = if device.use_tls {
                    let pin = normalize_fingerprint(&device.cert_fingerprint);
                    if pin.is_empty() {
                        // No fingerprint captured yet (e.g. the device was
                        // added before probing stored one). Accept any chain
                        // for this request; the add-device probe pins it on
                        // the next registration.
                        wsman::CertPolicy::AcceptInvalid
                    } else {
                        wsman::CertPolicy::PinOnly(pin)
                    }
                } else {
                    wsman::CertPolicy::AcceptInvalid
                };
                (
                    device.ip_address.clone(),
                    if device.use_tls {
                        device.https_port
                    } else {
                        device.http_port
                    },
                    device.use_tls,
                    creds.0,
                    creds.1,
                    policy,
                )
            }
            None => {
                return Json(serde_json::json!({
                    "status": "error",
                    "message": format!("Unknown device {}", req.device_id),
                }))
                .into_response()
            }
        }
    };

    let mut client =
        AmtWsmanClient::with_cert_policy(&host, port, &username, &password, use_tls, cert_policy);

    // The client sends the action name and a raw XML body; wrap it in a
    // SOAP envelope targeting the RedirectionService by default. Clients may
    // embed a full resource URI in the action field as "Action@ResourceUri".
    let (action, resource_uri) = match req.action.split_once('@') {
        Some((action, uri)) => (action.to_string(), uri.to_string()),
        None => (
            req.action.clone(),
            wsman::REDIRECTION_SERVICE_URI.to_string(),
        ),
    };

    let soap = SoapRequest::new(action, resource_uri)
        .with_body(req.body.clone())
        .with_timeout(30);

    match client.request(&soap).await {
        Ok(response) => {
            if let Some(fault) = &response.fault {
                Json(serde_json::json!({
                    "status": "fault",
                    "action": req.action,
                    "fault": fault,
                }))
                .into_response()
            } else {
                Json(serde_json::json!({
                    "status": "ok",
                    "action": req.action,
                    "body": response.xml,
                }))
                .into_response()
            }
        }
        Err(err) => {
            tracing::warn!("WSMAN proxy error for {host}: {err}");
            Json(serde_json::json!({
                "status": "error",
                "message": err.to_string(),
            }))
            .into_response()
        }
    }
}

/// Start a serial (SOL) session (POST /api/serial/start).
///
/// Registers the session; the CIRA redirection handshake on port 16994 runs
/// when the client attaches to `/ws/serial`. Returns the WebSocket URL the
/// client connects to for the serial-over-LAN stream.
async fn handler_start_serial(
    state: axum::extract::State<RelayState>,
    headers: HeaderMap,
    Query(query): Query<HashMap<String, String>>,
    Json(req): Json<KvmStartRequest>,
) -> axum::response::Response {
    if let Err(status) = ensure_authenticated(&state, &headers, &query) {
        return status.into_response();
    }

    let (host, username, password, cert_pin) = {
        let devices = state.devices.lock().await;
        match devices.iter().find(|d| d.id == req.device_id) {
            Some(device) => {
                let creds = match lookup_credentials(&state, device).await {
                    Some(c) => c,
                    None => {
                        return Json(serde_json::json!({
                            "status": "error",
                            "message": "No credentials stored for device",
                        }))
                        .into_response();
                    }
                };
                let pin = normalize_fingerprint(&device.cert_fingerprint);
                (
                    device.ip_address.clone(),
                    creds.0,
                    creds.1,
                    if pin.is_empty() { None } else { Some(pin) },
                )
            }
            None => {
                return Json(serde_json::json!({
                    "status": "error",
                    "message": format!("Unknown device {}", req.device_id),
                }))
                .into_response();
            }
        }
    };

    let session_id = Uuid::new_v4().to_string();
    state.kvm_sessions.lock().await.insert(
        session_id.clone(),
        KvmSessionState {
            device_host: host,
            username,
            password,
            protocol: Protocol::Sol,
            cert_pin,
        },
    );
    let ticket = state.issue_websocket_ticket(&session_id).await;

    Json(serde_json::json!({
        "sessionId": session_id,
        "wsUrl": format!("/ws/serial?session={session_id}&ticket={ticket}"),
    }))
    .into_response()
}

// ============================================================================
// CIRA Redirection Connection (plaintext or pinned TLS)
// ============================================================================

/// A redirection transport plus its post-handshake state. The stream is
/// type-erased so the bridge code works identically for plaintext TCP and
/// pinned-TLS connections.
struct RedirectionConn {
    stream: BoxedIo,
    /// Sequence state and any bytes the device sent alongside the handshake.
    session: cira::RedirectionSession,
}

/// Connect to the device's CIRA redirection port and run the handshake.
///
/// When the session carries a certificate pin, connects over TLS on port
/// 16995 and refuses the handshake unless the presented certificate matches
/// the pin. Unpinned sessions are rejected.
async fn open_redirection(
    session: &KvmSessionState,
    label: &str,
    session_id: &str,
) -> anyhow::Result<RedirectionConn> {
    match &session.cert_pin {
        Some(pin) => {
            let addr = format!("{}:{}", session.device_host, cira::REDIRECT_TLS_PORT);
            let tcp = TcpStream::connect(&addr).await?;
            let server_name = rustls::pki_types::ServerName::try_from(session.device_host.clone())
                .map_err(|_| anyhow::anyhow!("invalid server name {}", session.device_host))?;
            let config = build_pinned_client_config(hex::decode(pin)?);
            let connector = tokio_rustls::TlsConnector::from(config);
            let mut tls = connector.connect(server_name, tcp).await.map_err(|err| {
                anyhow::anyhow!("TLS handshake failed (certificate pin mismatch?): {err}")
            })?;
            let redir = cira::handshake_with(
                &mut tls,
                session.protocol,
                &session.username,
                &session.password,
            )
            .await?;
            tracing::info!("{label} session {session_id} connected via pinned TLS");
            Ok(RedirectionConn {
                stream: Box::pin(tls),
                session: redir,
            })
        }
        None => Err(anyhow::anyhow!(
            "Device certificate is not pinned; plaintext CIRA is disabled"
        )),
    }
}

// ============================================================================
// WebSocket Handlers
// ============================================================================

async fn handler_ws_kvm(
    ws: WebSocketUpgrade,
    Query(params): Query<HashMap<String, String>>,
    state: axum::extract::State<RelayState>,
) -> axum::response::Response {
    if !state.is_authenticated(&HeaderMap::new(), &params) {
        return StatusCode::UNAUTHORIZED.into_response();
    }
    ws.on_upgrade(move |socket| handle_kvm_ws(socket, state, params))
        .into_response()
}

async fn handle_kvm_ws(
    socket: WebSocket,
    state: axum::extract::State<RelayState>,
    params: HashMap<String, String>,
) {
    let session_id = params.get("session").cloned().unwrap_or_default();
    tracing::info!("KVM WebSocket connected for session: {session_id}");

    let session = state.kvm_sessions.lock().await.get(&session_id).cloned();
    let Some(session) = session else {
        tracing::warn!("KVM WebSocket for unknown session {session_id}");
        return;
    };

    // Open the CIRA redirection connection and run the handshake. After the
    // 0x41 data-transfer-start reply, KVM traffic is raw in both directions.
    // Pinned devices use TLS on port 16995 with strict fingerprint
    // enforcement; unpinned devices are rejected.
    let conn = match open_redirection(&session, "KVM", &session_id).await {
        Ok(c) => c,
        Err(err) => {
            tracing::error!("Redirection connect failed for KVM session {session_id}: {err}");
            return;
        }
    };
    let mut redir = conn.session;

    let (mut device_read, mut device_write) = tokio::io::split(conn.stream);
    let (mut client_ws, mut client_rx) = socket.split();

    // Device → client: forward everything after the 0x41 opener as-is. The
    // Dart client parses AMT RUD framing itself, so chunk boundaries do not
    // matter.
    let downlink = async {
        // Bytes that arrived alongside the handshake replies.
        if !redir.buffered.is_empty() {
            let tail = std::mem::take(&mut redir.buffered);
            if client_ws.send(Message::Binary(tail)).await.is_err() {
                return;
            }
        }
        let mut buf = [0u8; 4096];
        loop {
            match device_read.read(&mut buf).await {
                Ok(0) | Err(_) => break,
                Ok(n) => {
                    if client_ws
                        .send(Message::Binary(buf[..n].to_vec()))
                        .await
                        .is_err()
                    {
                        break;
                    }
                }
            }
        }
    };

    // Client → device: KVM input events are forwarded raw (matching the
    // original client, which only frames SOL traffic with 0x28).
    let uplink = async {
        while let Some(Ok(msg)) = client_rx.next().await {
            match msg {
                Message::Binary(data) => {
                    if device_write.write_all(&data).await.is_err() {
                        break;
                    }
                }
                Message::Close(_) => break,
                _ => {}
            }
        }
    };

    tokio::select! {
        _ = downlink => {},
        _ = uplink => {},
    }

    tracing::info!("KVM WebSocket disconnected for session {session_id}");
}

async fn handler_ws_serial(
    ws: WebSocketUpgrade,
    Query(params): Query<HashMap<String, String>>,
    state: axum::extract::State<RelayState>,
) -> axum::response::Response {
    if !state.is_authenticated(&HeaderMap::new(), &params) {
        return StatusCode::UNAUTHORIZED.into_response();
    }
    ws.on_upgrade(move |socket| handle_serial_ws(socket, state, params))
        .into_response()
}

async fn handle_serial_ws(
    socket: WebSocket,
    state: axum::extract::State<RelayState>,
    params: HashMap<String, String>,
) {
    let session_id = params.get("session").cloned().unwrap_or_default();
    tracing::info!("Serial WebSocket connected for session: {session_id}");

    // SOL rides the CIRA redirection port; reuse the session registry.
    let session = state.kvm_sessions.lock().await.get(&session_id).cloned();
    let Some(session) = session else {
        tracing::warn!("Serial WebSocket for unknown session {session_id}");
        return;
    };

    // Pinned devices use TLS on port 16995 with strict fingerprint
    // enforcement; unpinned devices are rejected.
    let conn = match open_redirection(&session, "SOL", &session_id).await {
        Ok(c) => c,
        Err(err) => {
            tracing::error!("Redirection connect failed for SOL session {session_id}: {err}");
            return;
        }
    };
    let mut redir = conn.session;

    let (mut device_read, mut device_write) = tokio::io::split(conn.stream);
    let (mut client_ws, mut client_rx) = socket.split();

    // The original client sends a 0x27 serial-state frame right after the
    // settings response before any data flows.
    if device_write
        .write_all(&cira::build_serial_state(redir.sequence))
        .await
        .is_err()
    {
        tracing::warn!("Failed to send serial-state frame for SOL session {session_id}");
    }

    // Device → client: unwrap 0x2A frames into raw serial bytes; drop
    // keepalives and settings chatter. Mirrors the original client's parser.
    let downlink = async {
        let mut acc = std::mem::take(&mut redir.buffered);
        let mut buf = [0u8; 4096];
        loop {
            // Drain complete messages from the accumulator first.
            loop {
                match ServerMessage::parse(&acc) {
                    Ok((0, _)) => break,
                    Ok((consumed, msg)) => {
                        acc.drain(..consumed);
                        if let Some(payload) = sol_payload(msg) {
                            if client_ws.send(Message::Binary(payload)).await.is_err() {
                                return;
                            }
                        }
                    }
                    Err(err) => {
                        tracing::warn!("SOL parse error for {session_id}: {err}");
                        return;
                    }
                }
            }
            match device_read.read(&mut buf).await {
                Ok(0) | Err(_) => break,
                Ok(n) => acc.extend_from_slice(&buf[..n]),
            }
        }
    };

    // Client → device: wrap keystrokes in 0x28 data frames and send a 0x2B
    // keepalive every 2 seconds, like the original client.
    let uplink = async {
        let mut sequence = redir.sequence;
        let mut keepalive = tokio::time::interval(Duration::from_secs(2));
        keepalive.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
        keepalive.tick().await; // consume the immediate first tick
        loop {
            tokio::select! {
                msg = client_rx.next() => {
                    let Some(Ok(msg)) = msg else { break };
                    let data = match msg {
                        Message::Binary(data) => data,
                        Message::Text(text) => text.into_bytes(),
                        Message::Close(_) => break,
                        _ => continue,
                    };
                    // The device caps SOL payloads at its TX buffer size;
                    // chunk anything larger rather than mis-framing it.
                    for chunk in data.chunks(u16::MAX as usize) {
                        let frame = cira::build_sol_data(sequence, chunk);
                        sequence = sequence.wrapping_add(1);
                        if device_write.write_all(&frame).await.is_err() {
                            return;
                        }
                    }
                }
                _ = keepalive.tick() => {
                    let frame = cira::build_keepalive(sequence);
                    sequence = sequence.wrapping_add(1);
                    if device_write.write_all(&frame).await.is_err() {
                        return;
                    }
                }
            }
        }
    };

    tokio::select! {
        _ = downlink => {},
        _ = uplink => {},
    }

    tracing::info!("Serial WebSocket disconnected for session {session_id}");
}

/// Extract the serial payload from a parsed server message, if any.
fn sol_payload(msg: Option<ServerMessage>) -> Option<Vec<u8>> {
    match msg {
        Some(ServerMessage::IncomingData(payload)) => Some(payload),
        // Settings response, serial settings, keepalives, recording notices
        // and unknown opcodes carry no serial data for the terminal.
        _ => None,
    }
}

#[cfg(test)]
mod relay_auth_tests {
    use super::*;

    fn relay_state(auth_token: Option<Arc<str>>) -> RelayState {
        RelayState {
            devices: Arc::new(Mutex::new(Vec::new())),
            kvm_sessions: Arc::new(Mutex::new(HashMap::new())),
            websocket_tickets: Arc::new(Mutex::new(HashMap::new())),
            credentials: Arc::new(Mutex::new(HashMap::new())),
            crypto_key: Arc::new([7u8; 32]),
            auth_token,
            tls_fingerprint: Arc::from("test-fingerprint"),
            data_dir: None,
        }
    }

    #[test]
    fn relay_without_configured_token_rejects_requests() {
        let state = relay_state(None);
        assert!(!state.is_authenticated(&HeaderMap::new(), &HashMap::new()));
    }

    #[test]
    fn relay_accepts_matching_header_token() {
        let state = relay_state(Some(Arc::from("secret")));
        let mut headers = HeaderMap::new();
        headers.insert("x-relay-token", "secret".parse().unwrap());
        assert!(state.is_authenticated(&headers, &HashMap::new()));
    }

    #[tokio::test]
    async fn websocket_ticket_is_bound_and_single_use() {
        let state = relay_state(Some(Arc::from("secret")));
        let ticket = state.issue_websocket_ticket("session-1").await;
        assert!(state.consume_websocket_ticket(&ticket, "session-1").await);
        assert!(!state.consume_websocket_ticket(&ticket, "session-1").await);
        assert!(!state.consume_websocket_ticket(&ticket, "session-2").await);
    }

    #[test]
    fn relay_rejects_wrong_header_token() {
        let state = relay_state(Some(Arc::from("secret")));
        let mut headers = HeaderMap::new();
        headers.insert("x-relay-token", "wrong".parse().unwrap());
        assert!(!state.is_authenticated(&headers, &HashMap::new()));
    }
}
