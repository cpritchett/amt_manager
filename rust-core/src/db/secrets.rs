//! Encrypted credential storage.
//!
//! Stores device credentials encrypted at rest with:
//! - AES-256-GCM encryption of sensitive fields (password, certificate PEM)
//! - Master key stored in the OS keychain (Keychain / DPAPI / libsecret)
//! - A plain `SQLite` database file for structured storage
//!
//! Note: the database file itself is *not* encrypted by `SQLite` — only the
//! sensitive columns are encrypted with the master key before they reach the
//! file. The file location can be overridden with `AMT_MANAGER_DB_PATH`.

use aes_gcm::aead::{Aead, KeyInit};
use aes_gcm::{Aes256Gcm, Nonce};
use keyring::Entry;
use rand::random;
use rusqlite::{params, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use std::path::PathBuf;
use uuid::Uuid;

// ============================================================================
// Database Schema
// ============================================================================

const SCHEMA: &str = r"
CREATE TABLE IF NOT EXISTS credentials (
    id TEXT PRIMARY KEY,
    device_id TEXT NOT NULL UNIQUE,
    username TEXT NOT NULL,
    password_encrypted BLOB NOT NULL,
    cert_pem BLOB,
    created_at INTEGER DEFAULT (strftime('%s', 'now')),
    updated_at INTEGER DEFAULT (strftime('%s', 'now'))
);

CREATE TABLE IF NOT EXISTS devices (
    id TEXT PRIMARY KEY,
    host TEXT NOT NULL,
    port INTEGER NOT NULL,
    version TEXT,
    mode TEXT,
    status TEXT,
    mac_address TEXT,
    serial_number TEXT,
    manufacturer TEXT,
    model TEXT,
    firmware_version TEXT,
    cert_fingerprint TEXT,
    last_discovered INTEGER,
    created_at INTEGER DEFAULT (strftime('%s', 'now'))
);

CREATE INDEX IF NOT EXISTS idx_credentials_device ON credentials(device_id);
CREATE INDEX IF NOT EXISTS idx_devices_host ON devices(host);
";

/// Resolve the default database path.
///
/// Priority:
/// 1. `AMT_MANAGER_DB_PATH` environment variable (full file path).
/// 2. Platform application-data directory (`amt_secrets.db` inside it):
///    - macOS: `~/Library/Application Support/amt_manager/`
///    - Windows: `%APPDATA%\amt_manager\`
///    - Linux: `$XDG_DATA_HOME/amt_manager/` or `~/.local/share/amt_manager/`
/// 3. Current working directory as a last-resort fallback.
pub(crate) fn default_db_path() -> PathBuf {
    if let Ok(path) = std::env::var("AMT_MANAGER_DB_PATH") {
        if !path.is_empty() {
            return PathBuf::from(path);
        }
    }

    if let Some(dir) = app_data_dir() {
        return dir.join("amt_secrets.db");
    }

    PathBuf::from("amt_secrets.db")
}

fn app_data_dir() -> Option<PathBuf> {
    #[cfg(target_os = "macos")]
    {
        std::env::var("HOME")
            .ok()
            .map(|home| PathBuf::from(home).join("Library/Application Support/amt_manager"))
    }

    #[cfg(target_os = "windows")]
    {
        return std::env::var("APPDATA")
            .ok()
            .map(|appdata| PathBuf::from(appdata).join("amt_manager"));
    }

    #[cfg(all(unix, not(target_os = "macos")))]
    {
        if let Ok(data_home) = std::env::var("XDG_DATA_HOME") {
            if !data_home.is_empty() {
                return Some(PathBuf::from(data_home).join("amt_manager"));
            }
        }
        std::env::var("HOME")
            .ok()
            .map(|home| PathBuf::from(home).join(".local/share/amt_manager"))
    }

    #[cfg(not(any(target_os = "macos", target_os = "windows", unix)))]
    {
        None
    }
}

// ============================================================================
// Database Handle
// ============================================================================

pub struct SecretStore {
    db: Connection,
    master_key: Vec<u8>,
}

impl SecretStore {
    /// Open or create the encrypted credential store at the default path.
    pub async fn open_default() -> Result<Self, StoreError> {
        Self::open(&default_db_path().to_string_lossy()).await
    }

    /// Open or create the encrypted credential store at an explicit path.
    // Kept `async` so callers do not need to change if real async I/O is added.
    // Newer Clippy versions split this diagnostic into two lints.
    #[allow(unknown_lints)]
    #[allow(clippy::unused_async, clippy::unused_async_trait_impl)]
    pub async fn open(db_path: &str) -> Result<Self, StoreError> {
        let master_key = Self::get_or_create_master_key()?;

        if let Some(parent) = PathBuf::from(db_path).parent() {
            if !parent.as_os_str().is_empty() && !parent.exists() {
                std::fs::create_dir_all(parent).map_err(|e| {
                    StoreError::Database(rusqlite::Error::SqliteFailure(
                        rusqlite::ffi::Error::new(rusqlite::ffi::SQLITE_CANTOPEN),
                        Some(format!("cannot create {}: {e}", parent.display())),
                    ))
                })?;
            }
        }

        let db = Connection::open(db_path)?;
        db.execute_batch(SCHEMA)?;

        Ok(Self { db, master_key })
    }

    /// Build a store from an explicit master key (used by tests and callers
    /// that manage their own key material).
    #[cfg(test)]
    pub fn with_master_key(db: Connection, master_key: Vec<u8>) -> Result<Self, StoreError> {
        if master_key.len() != 32 {
            return Err(StoreError::Decryption(
                "master key must be 32 bytes".to_string(),
            ));
        }
        db.execute_batch(SCHEMA)?;
        Ok(Self { db, master_key })
    }

    /// Get or create a master key from the OS keychain
    fn get_or_create_master_key() -> Result<Vec<u8>, StoreError> {
        if let Some(key) = Self::load_from_keychain() {
            return Ok(key);
        }

        let mut key = [0u8; 32];
        for byte in &mut key {
            *byte = random();
        }

        Self::store_in_keychain(&key)?;

        Ok(key.to_vec())
    }

    fn load_from_keychain() -> Option<Vec<u8>> {
        let entry = Entry::new("amt_manager", "master-key");
        let password = entry.get_password().ok()?;
        hex::decode(password).ok()
    }

    fn store_in_keychain(key: &[u8]) -> Result<(), StoreError> {
        let entry = Entry::new("amt_manager", "master-key");
        entry.set_password(&hex::encode(key))?;
        Ok(())
    }

    /// Encrypt a value with AES-256-GCM using the master key.
    /// Output layout: nonce (12 bytes) || ciphertext.
    fn encrypt_value(&self, plaintext: &str) -> Result<Vec<u8>, StoreError> {
        let cipher = Aes256Gcm::new_from_slice(&self.master_key)
            .map_err(|_| StoreError::Decryption("master key must be 32 bytes".to_string()))?;
        let mut nonce_bytes = [0u8; 12];
        for byte in &mut nonce_bytes {
            *byte = random();
        }
        let nonce = Nonce::from_slice(&nonce_bytes);

        let ciphertext = cipher.encrypt(nonce, plaintext.as_bytes())?;

        let mut result = nonce_bytes.to_vec();
        result.extend(ciphertext);
        Ok(result)
    }

    /// Decrypt a value produced by [`SecretStore::encrypt_value`].
    fn decrypt_value(&self, encrypted: &[u8]) -> Result<String, StoreError> {
        if encrypted.len() < 12 {
            return Err(StoreError::Decryption("Data too short".to_string()));
        }

        let (nonce, ciphertext) = encrypted.split_at(12);
        let cipher = Aes256Gcm::new_from_slice(&self.master_key)
            .map_err(|_| StoreError::Decryption("master key must be 32 bytes".to_string()))?;
        let nonce = Nonce::from_slice(nonce);

        let plaintext = cipher.decrypt(nonce, ciphertext)?;
        String::from_utf8(plaintext).map_err(|e| StoreError::Decryption(e.to_string()))
    }

    /// Decrypt a certificate blob, falling back to plaintext for legacy rows.
    ///
    /// New writes are AES-GCM encrypted. Rows written before this fix stored
    /// the PEM in plaintext; those are passed through unchanged so old entries
    /// keep working until they are re-saved.
    fn decrypt_cert(&self, blob: &[u8]) -> Option<String> {
        match self.decrypt_value(blob) {
            Ok(text) => Some(text),
            Err(_) => String::from_utf8(blob.to_vec()).ok(),
        }
    }
}

// ============================================================================
// Credential Operations
// ============================================================================

type CredentialRow = (String, String, String, Vec<u8>, Option<Vec<u8>>, i64);

pub async fn save_credential(
    device_id: &str,
    username: &str,
    password: &str,
    cert_pem: Option<&str>,
) -> Result<String, StoreError> {
    let store = SecretStore::open_default().await?;

    let id = Uuid::new_v4().to_string();
    let encrypted_password = store.encrypt_value(password)?;
    let encrypted_cert = match cert_pem {
        Some(pem) => Some(store.encrypt_value(pem)?),
        None => None,
    };

    store.db.execute(
        "INSERT OR REPLACE INTO credentials (id, device_id, username, password_encrypted, cert_pem, updated_at)
         VALUES (?1, ?2, ?3, ?4, ?5, strftime('%s', 'now'))",
        params![id, device_id, username, encrypted_password, encrypted_cert],
    )?;

    Ok(id)
}

pub async fn get_credential(device_id: &str) -> Result<Option<CredentialEntry>, StoreError> {
    let store = SecretStore::open_default().await?;

    let row: Option<CredentialRow> = store
        .db
        .query_row(
            "SELECT id, device_id, username, password_encrypted, cert_pem, created_at
             FROM credentials WHERE device_id = ?1",
            params![device_id],
            |row| {
                Ok((
                    row.get(0)?,
                    row.get(1)?,
                    row.get(2)?,
                    row.get(3)?,
                    row.get(4)?,
                    row.get(5)?,
                ))
            },
        )
        .optional()?;

    let Some((id, device_id, username, password_encrypted, cert_pem, created_at)) = row else {
        return Ok(None);
    };

    let decrypted_password = store.decrypt_value(&password_encrypted)?;
    let decrypted_cert = cert_pem
        .as_deref()
        .and_then(|blob| store.decrypt_cert(blob));

    Ok(Some(CredentialEntry {
        id,
        device_id,
        username,
        password: Some(decrypted_password),
        cert_pem: decrypted_cert,
        created_at,
    }))
}

pub async fn delete_credential(device_id: &str) -> Result<(), StoreError> {
    let store = SecretStore::open_default().await?;

    store.db.execute(
        "DELETE FROM credentials WHERE device_id = ?1",
        params![device_id],
    )?;

    Ok(())
}

pub async fn list_credentials() -> Result<Vec<CredentialEntry>, StoreError> {
    let store = SecretStore::open_default().await?;

    let mut stmt = store.db.prepare(
        "SELECT id, device_id, username, password_encrypted, cert_pem, created_at
         FROM credentials ORDER BY created_at DESC",
    )?;

    let rows = stmt.query_map(params![], |row| {
        Ok((
            row.get::<_, String>(0)?,
            row.get::<_, String>(1)?,
            row.get::<_, String>(2)?,
            row.get::<_, Vec<u8>>(3)?,
            row.get::<_, Option<Vec<u8>>>(4)?,
            row.get::<_, i64>(5)?,
        ))
    })?;

    let mut entries = Vec::new();
    for row in rows {
        let (id, device_id, username, password_encrypted, cert_pem, created_at) = row?;
        let Ok(password) = store.decrypt_value(&password_encrypted) else {
            continue;
        };
        let cert = cert_pem
            .as_deref()
            .and_then(|blob| store.decrypt_cert(blob));
        entries.push(CredentialEntry {
            id,
            device_id,
            username,
            password: Some(password),
            cert_pem: cert,
            created_at,
        });
    }

    Ok(entries)
}

// ============================================================================
// Data Types
// ============================================================================

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CredentialEntry {
    pub id: String,
    pub device_id: String,
    pub username: String,
    pub password: Option<String>, // Decrypted (in memory only)
    pub cert_pem: Option<String>,
    pub created_at: i64,
}

// ============================================================================
// Error Types
// ============================================================================

#[derive(Debug, thiserror::Error)]
pub enum StoreError {
    #[error("Database error: {0}")]
    Database(#[from] rusqlite::Error),

    #[error("Encryption error: {0}")]
    Encryption(#[from] aes_gcm::Error),

    #[error("Decryption failed: {0}")]
    Decryption(String),

    #[error("Keychain error: {0}")]
    Keychain(#[from] keyring::Error),

    #[error("UTF-8 error: {0}")]
    Utf8(#[from] std::string::FromUtf8Error),
}

#[cfg(test)]
mod tests {
    use super::*;

    fn test_store() -> SecretStore {
        let conn = Connection::open_in_memory().unwrap();
        SecretStore::with_master_key(conn, vec![7u8; 32]).unwrap()
    }

    #[test]
    fn encrypt_decrypt_round_trip() {
        let store = test_store();
        let secret = "p@ssw0rd! 🔐";
        let encrypted = store.encrypt_value(secret).unwrap();
        assert_ne!(encrypted, secret.as_bytes());
        assert_eq!(store.decrypt_value(&encrypted).unwrap(), secret);
    }

    #[test]
    fn decrypt_with_wrong_key_fails() {
        let store_a = test_store();
        let encrypted = store_a.encrypt_value("secret").unwrap();

        let conn = Connection::open_in_memory().unwrap();
        let store_b = SecretStore::with_master_key(conn, vec![9u8; 32]).unwrap();
        assert!(store_b.decrypt_value(&encrypted).is_err());
    }

    #[test]
    fn decrypt_rejects_short_input() {
        let store = test_store();
        assert!(store.decrypt_value(&[0u8; 11]).is_err());
    }

    #[test]
    fn with_master_key_rejects_bad_length() {
        let conn = Connection::open_in_memory().unwrap();
        assert!(SecretStore::with_master_key(conn, vec![1u8; 16]).is_err());
    }

    #[test]
    fn schema_creates_expected_tables() {
        let store = test_store();
        let count: i64 = store
            .db
            .query_row(
                "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name IN ('credentials', 'devices')",
                [],
                |row| row.get(0),
            )
            .unwrap();
        assert_eq!(count, 2);
    }

    #[test]
    fn default_db_path_respects_env_override() {
        // Only meaningful when the env var is unset elsewhere; set and read back.
        std::env::set_var("AMT_MANAGER_DB_PATH", "/tmp/custom_amt.db");
        assert_eq!(default_db_path(), PathBuf::from("/tmp/custom_amt.db"));
        std::env::remove_var("AMT_MANAGER_DB_PATH");
    }
}
