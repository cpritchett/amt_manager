//! First-run relay identity. File contents and published names have separate
//! durability boundaries. Never replace a key, including on recovery.
use super::{parse_snapshot, pem_fingerprint, server_config, state_file_path, TlsIdentity};
use anyhow::{ensure, Context, Result};
use std::{fs, io::Write, path::Path};

type SyncDirectory<'a> = &'a dyn Fn(&Path) -> std::io::Result<()>;

#[cfg(unix)]
pub(super) fn sync_directory(dir: &Path) -> std::io::Result<()> {
    fs::File::open(dir)?.sync_all()
}

#[cfg(not(unix))]
pub(super) fn sync_directory(_: &Path) -> std::io::Result<()> {
    // std has no portable directory flush. Each new file still calls sync_all.
    Ok(())
}

fn prepare(dir: &Path) -> Result<()> {
    if dir.is_dir() {
        return Ok(());
    }
    let parent = dir
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    prepare(parent)?;
    let mut builder = fs::DirBuilder::new();
    #[cfg(unix)]
    {
        use std::os::unix::fs::DirBuilderExt;
        builder.mode(0o700);
    }
    match builder.create(dir) {
        Ok(()) => (),
        Err(_) if dir.is_dir() => (),
        Err(error) => return Err(error.into()),
    }
    sync_directory(parent).context("Cannot persist the relay data directory")
}

fn publish(dir: &Path, name: &str, bytes: &[u8], sync: SyncDirectory<'_>) -> Result<()> {
    let mut tmp = tempfile::NamedTempFile::new_in(dir)?;
    tmp.write_all(bytes)?;
    tmp.as_file().sync_all()?;
    tmp.persist_noclobber(dir.join(name))
        .with_context(|| format!("Cannot create {name} without overwriting an existing file"))?;
    sync(dir).with_context(|| format!("Cannot persist the directory entry for {name}"))
}

pub(super) fn decode_key(input: &str) -> Result<[u8; 32]> {
    hex::decode(input.trim())
        .ok()
        .and_then(|bytes| bytes.try_into().ok())
        .context("Invalid credential key. Restore the original 32-byte hex key.")
}

pub(super) fn credential_key(dir: &Path, sync: SyncDirectory<'_>) -> Result<[u8; 32]> {
    prepare(dir)?;
    match fs::read_to_string(dir.join("relay.key")) {
        Ok(key) => {
            // Retry the directory flush if a previous startup failed after publication.
            let key = decode_key(&key)?;
            sync(dir).context("Cannot confirm the relay.key directory entry")?;
            return Ok(key);
        }
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
        Err(e) => return Err(e.into()),
    }
    if state_file_path(dir).try_exists()? {
        let stored = parse_snapshot(&fs::read(state_file_path(dir))?)?;
        ensure!(
            stored.credentials.is_empty(),
            "Restore the original relay.key before starting"
        );
    }
    let key: [u8; 32] = rand::random();
    publish(dir, "relay.key", hex::encode(key).as_bytes(), sync)?;
    Ok(key)
}

const KEY: &str = "relay-key.pem";
const CERT: &str = "relay-cert.pem";
const PENDING: &str = ".relay-tls.pending";

fn pair(cert_pem: String, key_pem: String) -> Result<TlsIdentity> {
    let fingerprint = pem_fingerprint(&cert_pem)?;
    Ok(TlsIdentity {
        cert_pem,
        key_pem,
        fingerprint,
    })
}

pub(super) fn local_tls(dir: &Path, sync: SyncDirectory<'_>) -> Result<TlsIdentity> {
    prepare(dir)?;
    let pending = dir.join(PENDING);
    let key_path = dir.join(KEY);
    let cert_path = dir.join(CERT);
    // The pending file contains *only* the original private key. The public
    // certificate is published first. Once it exists it is always reused.
    let key_pem = if pending.try_exists()? {
        fs::read_to_string(&pending)?
    } else if key_path.try_exists()? || cert_path.try_exists()? {
        ensure!(
            key_path.try_exists()? && cert_path.try_exists()?,
            "Incomplete relay TLS identity. Restore both relay-cert.pem and relay-key.pem."
        );
        let tls = pair(
            fs::read_to_string(cert_path)?,
            fs::read_to_string(key_path)?,
        )?;
        sync(dir).context("Cannot confirm the relay TLS directory entries")?;
        return Ok(tls);
    } else {
        let key = rcgen::KeyPair::generate()?.serialize_pem();
        publish(dir, PENDING, key.as_bytes(), sync)?;
        key
    };
    // If a previous process published a key it must match the pending one.
    if key_path.try_exists()? {
        ensure!(
            fs::read_to_string(&key_path)? == key_pem && cert_path.try_exists()?,
            "Conflicting relay TLS files. Restore the matching identity."
        );
    }
    let cert_pem = if cert_path.try_exists()? {
        fs::read_to_string(&cert_path)?
    } else {
        let key = rcgen::KeyPair::from_pem(&key_pem)?;
        let params = rcgen::CertificateParams::new(vec![
            "localhost".to_string(),
            "relay.local".to_string(),
            "127.0.0.1".to_string(),
        ])?;
        let certificate = params.self_signed(&key)?.pem();
        publish(dir, CERT, certificate.as_bytes(), sync)?;
        certificate
    };
    let tls = pair(cert_pem, key_pem)?;
    // Never install a pending key beside an unrelated certificate.
    server_config(&tls)?;
    if !key_path.try_exists()? {
        publish(dir, KEY, tls.key_pem.as_bytes(), sync)?;
    } else {
        ensure!(
            fs::read_to_string(&key_path)? == tls.key_pem,
            "Relay key changed during setup. Restore the matching identity."
        );
    }
    sync(dir).context("Cannot confirm the complete relay TLS identity")?;
    fs::remove_file(pending)?;
    sync(dir).context("Cannot persist relay TLS setup completion")?;
    Ok(tls)
}

#[cfg(test)]
mod tests;
