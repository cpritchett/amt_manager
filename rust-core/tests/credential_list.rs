#![cfg(not(target_os = "android"))]
//! Isolated process so the path override cannot affect other tests.
use amt_manager_core::api;

#[tokio::test]
async fn bridge_inventory_does_not_select_or_decrypt_secrets() {
    let dir = std::env::temp_dir().join(uuid::Uuid::new_v4().to_string());
    let path = dir.join("db");
    std::env::set_var("AMT_MANAGER_DB_PATH", &path);
    assert!(api::list_devices().await.unwrap().is_empty());
    let db = rusqlite::Connection::open(&path).unwrap();
    db.execute("INSERT INTO credentials (id, device_id, username, password_encrypted, cert_pem) VALUES ('a','node','operator','sentinel-password','sentinel-certificate')",[]).unwrap();
    drop(db);
    let list = api::list_devices().await.unwrap();
    assert_eq!(list.len(), 1);
    assert_eq!(list[0].device_id, "node");
    assert!(list[0].password.is_none() && list[0].cert_pem.is_none());
    assert!(!serde_json::to_string(&list).unwrap().contains("sentinel"));
    assert!(!format!("{list:?}").contains("sentinel"));
    std::fs::remove_dir_all(dir).unwrap();
}
