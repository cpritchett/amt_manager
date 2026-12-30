use super::*;
use std::{cell::Cell, io};

fn interrupted(_: &Path) -> io::Result<()> {
    Err(io::Error::other("synthetic directory sync failure"))
}

#[test]
fn credential_key_is_reused_after_directory_sync_failure() {
    let root = tempfile::tempdir().unwrap();
    let dir = root.path().join("new").join("state");
    assert!(credential_key(&dir, &interrupted).is_err());
    let original = fs::read_to_string(dir.join("relay.key")).unwrap();
    assert!(credential_key(&dir, &interrupted).is_err());
    let restored = credential_key(&dir, &sync_directory).unwrap();
    assert!(hex::encode(restored) == original);
    assert!(publish(&dir, "relay.key", b"replacement", &sync_directory).is_err());
    assert!(fs::read_to_string(dir.join("relay.key")).unwrap() == original);
}

#[test]
fn interrupted_tls_publication_recovers_at_each_directory_boundary() {
    for fail_on in 1..=5 {
        let temp = tempfile::tempdir().unwrap();
        let dir = temp.path();
        let count = Cell::new(0);
        let fail_once = |path: &Path| {
            assert_eq!(path, dir);
            count.set(count.get() + 1);
            if count.get() == fail_on {
                interrupted(path)
            } else {
                sync_directory(path)
            }
        };
        assert!(local_tls(dir, &fail_once).is_err());
        assert_eq!(count.get(), fail_on);
        let key = fs::read_to_string(dir.join(if fail_on == 5 { KEY } else { PENDING })).unwrap();
        let original = fs::read_to_string(dir.join(CERT)).ok();
        assert_eq!(original.is_some(), fail_on >= 2);
        let recovered = local_tls(dir, &sync_directory).unwrap();
        assert!(key == recovered.key_pem);
        assert!(!dir.join(PENDING).exists());
        if let Some(cert) = original {
            assert_eq!(recovered.cert_pem, cert);
        }
        server_config(&recovered).unwrap();
        let second = local_tls(dir, &sync_directory).unwrap();
        assert_eq!(second.fingerprint, recovered.fingerprint);
        assert!(second.key_pem == key);
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            for name in [KEY, CERT] {
                assert_eq!(
                    fs::metadata(dir.join(name)).unwrap().permissions().mode() & 0o077,
                    0
                );
            }
        }
    }
}

#[test]
fn unrelated_pending_key_cannot_repair_or_change_an_existing_identity() {
    let temp = tempfile::tempdir().unwrap();
    let dir = temp.path();
    let original = local_tls(dir, &sync_directory).unwrap();
    let other = rcgen::KeyPair::generate().unwrap().serialize_pem();
    publish(dir, PENDING, other.as_bytes(), &sync_directory).unwrap();
    assert!(local_tls(dir, &sync_directory).is_err());
    assert!(fs::read_to_string(dir.join(KEY)).unwrap() == original.key_pem);
    fs::remove_file(dir.join(KEY)).unwrap();
    assert!(local_tls(dir, &sync_directory).is_err());
    assert!(!dir.join(KEY).exists());
    assert!(fs::read_to_string(dir.join(PENDING)).unwrap() == other);
    assert_eq!(
        fs::read_to_string(dir.join(CERT)).unwrap(),
        original.cert_pem
    );
}
