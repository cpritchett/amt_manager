#![cfg(unix)]
use std::io::Read;
use std::process::{Child, Command, Stdio};
use std::time::{Duration, Instant};

struct Relay(Child);

impl Drop for Relay {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

#[test]
fn sigterm_flushes_state_and_damaged_state_prevents_startup() {
    let dir = tempfile::tempdir().unwrap();
    let file = dir.path().join("relay-state.json");
    let start = || {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        drop(listener);
        let child = Command::new(env!("CARGO_BIN_EXE_amt_manager-relay"))
            .env_clear()
            .env("RELAY_DATA_DIR", dir.path())
            .env("RELAY_AUTH_TOKEN", "synthetic-token-sentinel")
            .env("RELAY_BIND", "127.0.0.1")
            .env("RELAY_PORT", addr.port().to_string())
            .env("RELAY_BACKGROUND_DISCOVERY", "off")
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .unwrap();
        (Relay(child), addr)
    };
    let wait = |child: &mut Child| {
        let deadline = Instant::now() + Duration::from_secs(15);
        loop {
            if let Some(status) = child.try_wait().unwrap() {
                let mut logs = String::new();
                child
                    .stdout
                    .take()
                    .unwrap()
                    .read_to_string(&mut logs)
                    .unwrap();
                child
                    .stderr
                    .take()
                    .unwrap()
                    .read_to_string(&mut logs)
                    .unwrap();
                for secret in ["synthetic-token-sentinel", "synthetic-record-sentinel"] {
                    assert!(!logs.contains(secret));
                }
                if let Ok(key) = std::fs::read_to_string(dir.path().join("relay.key")) {
                    assert!(!logs.contains(key.trim()));
                }
                break status;
            }
            assert!(Instant::now() < deadline, "relay failed to exit");
            std::thread::sleep(Duration::from_millis(20));
        }
    };
    for _ in 0..2 {
        let (mut relay, addr) = start();
        let deadline = Instant::now() + Duration::from_secs(5);
        let _stalled_handshake = loop {
            if let Ok(stream) = std::net::TcpStream::connect(addr) {
                break stream;
            }
            assert!(Instant::now() < deadline, "relay failed to start");
            std::thread::sleep(Duration::from_millis(25));
        };
        assert!(Command::new("kill")
            .args(["-TERM", &relay.0.id().to_string()])
            .status()
            .unwrap()
            .success());
        assert!(wait(&mut relay.0).success());
        assert!(std::net::TcpStream::connect(addr).is_err());
        let state: serde_json::Value =
            serde_json::from_slice(&std::fs::read(&file).unwrap()).unwrap();
        assert_eq!(state["devices"], serde_json::json!([]));
    }
    let damaged = r#"{"devices":"synthetic-record-sentinel","credentials":{}}"#;
    std::fs::write(&file, damaged).unwrap();
    let (mut relay, _) = start();
    assert!(!wait(&mut relay.0).success());
    assert_eq!(std::fs::read_to_string(file).unwrap(), damaged);
}
