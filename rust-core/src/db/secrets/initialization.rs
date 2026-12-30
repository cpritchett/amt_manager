//! Exercise native persistence with disposable keys. No OS keyring calls.
use super::*;
use std::{fs, path::Path, process::Command, time::Duration};

/// Build a fresh non-secret-looking value from CSPRNG output so tests never
/// contain hard-coded credential material.
fn random_secret(tag: &str) -> String {
    let value: u128 = rand::random();
    format!("{tag}-{value:x}")
}

fn fixture(dir: &Path) -> Result<SecretStore, StoreError> {
    let key = dir.join("fake-key");
    SecretStore::initialize(&dir.join("test.db"), |populated| {
        SecretStore::resolve_key(
            populated,
            || fs::read_to_string(&key).map_err(|_| keyring::Error::NoEntry),
            |encoded| {
                // Make overlap likely and fail if a second writer got through.
                std::thread::sleep(Duration::from_millis(75));
                fs::File::create_new(&key).unwrap();
                fs::write(&key, encoded).unwrap();
                Ok(())
            },
        )
    })
}

#[test]
fn simultaneous_processes_share_one_verified_key() {
    const CHILD: &str = "AMT_STORE_TEST_CHILD";
    const PASSWORD_ENV: &str = "AMT_STORE_TEST_PASSWORD";
    const CERT_ENV: &str = "AMT_STORE_TEST_CERT";
    if let Ok(id) = std::env::var(CHILD) {
        let dir = std::env::current_dir().unwrap();
        let store = fixture(&dir).unwrap();
        save(
            &store,
            &id,
            "fixture",
            &std::env::var(PASSWORD_ENV).unwrap(),
            Some(&std::env::var(CERT_ENV).unwrap()),
        )
        .unwrap();
        return;
    }
    // Generate the credential material here and hand it to the child processes
    // so each one encrypts the same values without either side hard-coding them.
    let password = random_secret("pw");
    let cert = random_secret("cert");
    let dir = std::env::temp_dir().join(Uuid::new_v4().to_string());
    fs::create_dir(&dir).unwrap();
    let workers = ["a", "b"].map(|id| {
        Command::new(std::env::current_exe().unwrap())
            .current_dir(&dir)
            .arg("--exact")
            .arg("db::secrets::initialization::simultaneous_processes_share_one_verified_key")
            .env(CHILD, id)
            .env(PASSWORD_ENV, &password)
            .env(CERT_ENV, &cert)
            .spawn()
            .unwrap()
    });
    for mut worker in workers {
        assert!(worker.wait().unwrap().success());
    }
    let store = fixture(&dir).unwrap();
    for id in ["a", "b"] {
        let row = get(&store, id).unwrap().unwrap();
        assert_eq!(row.password.as_deref(), Some(password.as_str()));
        assert_eq!(row.cert_pem.as_deref(), Some(cert.as_str()));
        let debug = format!("{row:?}");
        assert!(!debug.contains(&password));
        assert!(!debug.contains(&cert));
    }
    drop(store);
    fs::remove_dir_all(dir).unwrap();
}

#[tokio::test(flavor = "current_thread")]
async fn busy_store_yields_and_can_be_reopened() {
    let dir = std::env::temp_dir().join(Uuid::new_v4().to_string());
    let store = fixture(&dir).unwrap();
    store.db.execute_batch("BEGIN IMMEDIATE").unwrap();
    let path = dir.clone();
    let mut pending = tokio::spawn(blocking(move || fixture(&path)));
    tokio::select! {
        biased;
        _ = &mut pending => panic!("worker returned before the timer"),
        () = tokio::time::sleep(Duration::from_millis(30)) => {}
    }
    let result = tokio::time::timeout(Duration::from_secs(4), pending)
        .await
        .unwrap()
        .unwrap();
    assert!(matches!(result, Err(StoreError::Busy)));
    store.db.execute_batch("ROLLBACK").unwrap();
    drop(store);
    let reopened = fixture(&dir).unwrap();
    save(
        &reopened,
        "recovered",
        "operator",
        &random_secret("pw"),
        None,
    )
    .unwrap();
    drop(reopened);
    fs::remove_dir_all(dir).unwrap();
}

#[cfg(unix)]
#[test]
fn private_creation_and_upgrade_cover_journals_and_shared_memory() {
    use std::os::unix::fs::{symlink, PermissionsExt};
    let dir = std::env::temp_dir().join(Uuid::new_v4().to_string());
    let path = dir.join("test.db");
    let private = |path: &Path| {
        assert_eq!(
            fs::metadata(path).unwrap().permissions().mode() & 0o777,
            0o600
        );
    };
    let db = open_database(&path).unwrap();
    private(&path);
    db.execute_batch("BEGIN IMMEDIATE; CREATE TABLE fixture(value);")
        .unwrap();
    private(&dir.join("test.db-journal"));
    db.execute_batch("COMMIT; PRAGMA journal_mode=WAL; INSERT INTO fixture VALUES (1)")
        .unwrap();
    private(&dir.join("test.db-wal"));
    private(&dir.join("test.db-shm"));
    drop(db);
    for suffix in ["", "-journal", "-wal", "-shm"] {
        let file = dir.join(format!("test.db{suffix}"));
        if !file.exists() {
            fs::File::create_new(&file).unwrap();
        }
        fs::set_permissions(file, fs::Permissions::from_mode(0o644)).unwrap();
    }
    protect_files(&path).unwrap();
    for suffix in ["", "-journal", "-wal", "-shm"] {
        private(&dir.join(format!("test.db{suffix}")));
    }
    let alias = dir.join("alias");
    symlink(&path, &alias).unwrap();
    assert!(open_database(&alias).is_err());
    fs::remove_dir_all(dir).unwrap();
}
