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
#[cfg(not(target_os = "android"))]
use keyring::Entry;
use rand::random;
use rusqlite::{params, Connection, OptionalExtension};
use serde::{Deserialize, Serialize};
use std::path::PathBuf;
use uuid::Uuid;

// ============================================================================
// Database Schema
// ============================================================================

#[cfg(any(test, not(target_os = "android")))]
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

#[cfg(not(target_os = "android"))]
static FIRST_OPEN: std::sync::Mutex<()> = std::sync::Mutex::new(());

impl SecretStore {
    /// Open or create the encrypted credential store at the default path.
    pub async fn open_default() -> Result<Self, StoreError> {
        Self::open(&default_db_path().to_string_lossy()).await
    }

    #[cfg(not(target_os = "android"))]
    /// Open or create the encrypted credential store at an explicit path.
    // Kept `async` so callers do not need to change if real async I/O is added.
    // Newer Clippy versions split this diagnostic into two lints.
    #[allow(unknown_lints)]
    #[allow(clippy::unused_async, clippy::unused_async_trait_impl)]
    pub async fn open(db_path: &str) -> Result<Self, StoreError> {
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

        // Concurrent first opens in this process must agree on the same key.
        let _guard = FIRST_OPEN
            .lock()
            .map_err(|_| StoreError::Decryption("Retry after restarting the app".into()))?;
        let populated = db.query_row("SELECT EXISTS(SELECT 1 FROM credentials)", [], |row| {
            row.get(0)
        })?;
        let entry = Entry::new("amt_manager", "master-key");
        let master_key = Self::resolve_key(
            populated,
            || entry.get_password(),
            |key| entry.set_password(key),
        )?;
        Ok(Self { db, master_key })
    }

    // keyring 1.x has no Android backend. Never substitute a file-backed
    // key or create a new native database on this platform.
    #[cfg(target_os = "android")]
    #[allow(clippy::unused_async)]
    pub async fn open(_db_path: &str) -> Result<Self, StoreError> {
        Err(StoreError::UnsupportedKeyring)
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

    #[cfg(not(target_os = "android"))]
    fn resolve_key(
        populated: bool,
        read: impl Fn() -> Result<String, keyring::Error>,
        write: impl FnOnce(&str) -> Result<(), keyring::Error>,
    ) -> Result<Vec<u8>, StoreError> {
        let invalid = || StoreError::Decryption("Restore the matching credential key".into());
        match read() {
            Ok(value) => hex::decode(value)
                .ok()
                .filter(|k| k.len() == 32)
                .ok_or_else(invalid),
            Err(keyring::Error::NoEntry) if !populated => {
                let key: [u8; 32] = random();
                let encoded = hex::encode(key);
                write(&encoded)?;
                if read()? != encoded {
                    return Err(invalid());
                }
                Ok(key.to_vec())
            }
            Err(keyring::Error::NoEntry) => Err(invalid()),
            Err(err) => Err(err.into()),
        }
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

    /// Migrate only a single parseable legacy certificate. Arbitrary UTF-8
    /// or a damaged encrypted value must never become a trust decision.
    fn read_certificate(&self, id: &str, blob: &[u8]) -> Result<String, StoreError> {
        use rustls::pki_types::{pem::PemObject, CertificateDer};
        if let Ok(clear) = self.decrypt_value(blob) {
            return Ok(clear);
        }
        let invalid = || StoreError::Decryption("Unreadable certificate".into());
        let clear = std::str::from_utf8(blob).map_err(|_| invalid())?;
        let pem = clear.trim();
        if !pem.starts_with("-----BEGIN CERTIFICATE-----")
            || !pem.ends_with("-----END CERTIFICATE-----")
            || pem.matches("-----BEGIN").count() != 1
            || pem.matches("-----END").count() != 1
        {
            return Err(invalid());
        }
        let cert = CertificateDer::from_pem_slice(pem.as_bytes()).map_err(|_| invalid())?;
        rustls::RootCertStore::empty()
            .add(cert)
            .map_err(|_| invalid())?;
        self.db.execute(
            "UPDATE credentials SET cert_pem=?1 WHERE id=?2 AND CAST(cert_pem AS BLOB)=?3",
            params![self.encrypt_value(clear)?, id, blob],
        )?;
        Ok(clear.into())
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
            "SELECT id, device_id, username, password_encrypted, CAST(cert_pem AS BLOB), created_at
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
        .map(|blob| store.read_certificate(&id, blob))
        .transpose()?;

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
        "SELECT id, device_id, username, password_encrypted, CAST(cert_pem AS BLOB), created_at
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

    let rows = rows.collect::<Result<Vec<_>, _>>()?;
    let mut entries = Vec::new();
    for (id, device_id, username, password_encrypted, cert_pem, created_at) in rows {
        let password = store.decrypt_value(&password_encrypted)?;
        let cert = cert_pem
            .as_deref()
            .map(|blob| store.read_certificate(&id, blob))
            .transpose()?;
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
    #[cfg(target_os = "android")]
    #[error("Native keyring unavailable on Android. Use Flutter secure storage.")]
    UnsupportedKeyring,

    #[error("Database error: {0}")]
    Database(#[from] rusqlite::Error),

    #[error("Encryption error: {0}")]
    Encryption(#[from] aes_gcm::Error),

    #[error("Decryption failed: {0}")]
    Decryption(String),

    #[cfg(not(target_os = "android"))]
    #[error("Cannot access the credential key. Unlock the keychain and retry.")]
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

    #[cfg(not(target_os = "android"))]
    #[test]
    fn only_an_empty_store_and_absent_key_allow_verified_creation() {
        use keyring::Error::{NoEntry, WrongCredentialPlatform};
        let never = |_: &str| panic!("unexpected replacement");
        assert!(SecretStore::resolve_key(true, || Err(NoEntry), never).is_err());
        assert!(SecretStore::resolve_key(false, || Err(WrongCredentialPlatform), never).is_err());
        assert!(SecretStore::resolve_key(false, || Ok("ff".into()), never).is_err());
        assert!(SecretStore::resolve_key(false, || Err(NoEntry), |_| Ok(())).is_err());
        let value = std::cell::RefCell::new(None);
        let read = || value.borrow().clone().ok_or(NoEntry);
        let key = SecretStore::resolve_key(false, read, |v| {
            value.replace(Some(v.to_owned()));
            Ok(())
        })
        .unwrap();
        assert!(SecretStore::resolve_key(true, read, never).unwrap() == key);
    }

    #[test]
    fn mixed_certificates_migrate_once_and_survive_interruption() {
        let store = test_store();
        let pem = include_str!("../../../test/fixtures/legacy-cert.pem");
        let encrypted = store.encrypt_value(pem).unwrap();
        store
            .db
            .execute(
                "INSERT INTO credentials(id,device_id,username,password_encrypted,cert_pem)
            VALUES ('a','a','test',?1,?2),('b','b','test',?1,?3)",
                params![store.encrypt_value("fixture").unwrap(), pem, encrypted],
            )
            .unwrap();
        let read = |id: &str| {
            store
                .db
                .query_row(
                    "SELECT CAST(cert_pem AS BLOB) FROM credentials WHERE id=?1",
                    [id],
                    |r| r.get::<_, Vec<u8>>(0),
                )
                .unwrap()
        };
        store.db.execute_batch("CREATE TRIGGER interrupt BEFORE UPDATE ON credentials BEGIN SELECT RAISE(ABORT,'interrupted'); END").unwrap();
        assert!(store.read_certificate("a", &read("a")).is_err());
        assert_eq!(read("a"), pem.as_bytes());
        store.db.execute_batch("DROP TRIGGER interrupt").unwrap();
        assert_eq!(store.read_certificate("a", &read("a")).unwrap(), pem);
        let migrated = read("a");
        assert_ne!(migrated, pem.as_bytes());
        for id in ["a", "b"] {
            assert_eq!(store.read_certificate(id, &read(id)).unwrap(), pem);
        }
        for invalid in [
            "broken",
            "-----BEGIN CERTIFICATE-----\nAQID\n-----END CERTIFICATE-----",
            &pem.repeat(2),
        ] {
            assert!(store.read_certificate("a", invalid.as_bytes()).is_err());
        }
        assert_eq!(read("a"), migrated);
        assert_eq!(read("b"), encrypted);
    }

    #[test]
    fn offline_rotation_checks_new_and_rollback_copies_after_reopen() {
        let dir = std::env::temp_dir().join(Uuid::new_v4().to_string());
        std::fs::create_dir(&dir).unwrap();
        let original = dir.join("original.db");
        let staged = dir.join("staged.db");
        let open = |path: &std::path::Path, byte| {
            SecretStore::with_master_key(Connection::open(path).unwrap(), vec![byte; 32]).unwrap()
        };
        let read = |store: &SecretStore| {
            store
                .db
                .query_row(
                    "SELECT password_encrypted, cert_pem FROM credentials",
                    [],
                    |r| Ok((r.get::<_, Vec<u8>>(0)?, r.get::<_, Vec<u8>>(1)?)),
                )
                .unwrap()
        };
        let pem = include_str!("../../../test/fixtures/legacy-cert.pem");
        let old = open(&original, 7);
        old.db
            .execute(
                "INSERT INTO credentials(id,device_id,username,password_encrypted,cert_pem)
            VALUES ('a','a','test',?1,?2)",
                params![
                    old.encrypt_value("synthetic").unwrap(),
                    old.encrypt_value(pem).unwrap()
                ],
            )
            .unwrap();
        drop(old);
        std::fs::copy(&original, &staged).unwrap();
        let old = open(&original, 7);
        let next = open(&staged, 9);
        let (password, cert) = read(&old);
        for commit in [false, true] {
            let tx = next.db.unchecked_transaction().unwrap();
            tx.execute(
                "UPDATE credentials SET password_encrypted=?1, cert_pem=?2",
                params![
                    next.encrypt_value(&old.decrypt_value(&password).unwrap())
                        .unwrap(),
                    next.encrypt_value(&old.decrypt_value(&cert).unwrap())
                        .unwrap()
                ],
            )
            .unwrap();
            if commit {
                tx.commit().unwrap();
            } else {
                drop(tx);
                assert_eq!(read(&next).0, password);
            }
        }
        drop(old);
        drop(next);
        for (file, key) in [(&original, 7), (&staged, 9)] {
            let store = open(file, key);
            let (password, cert) = read(&store);
            assert_eq!(store.decrypt_value(&password).unwrap(), "synthetic");
            assert_eq!(store.decrypt_value(&cert).unwrap(), pem);
            assert!(open(file, 16 - key).decrypt_value(&password).is_err());
        }
        std::fs::remove_dir_all(dir).unwrap();
    }
}
