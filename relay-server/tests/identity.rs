//! Exercise the shipped TLS listener with temporary keys, never the host's trust store.
use rcgen::{BasicConstraints, CertificateParams, DistinguishedName, DnType, IsCa, KeyPair};
use std::{
    net::{SocketAddr, TcpListener},
    path::Path,
    process::{Child, Command, Stdio},
    time::Duration,
};

struct Server(Child, SocketAddr);
impl Drop for Server {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

fn start(dir: &Path, operator: bool) -> Server {
    let addr = TcpListener::bind("127.0.0.1:0")
        .unwrap()
        .local_addr()
        .unwrap();
    let mut cmd = Command::new(env!("CARGO_BIN_EXE_amt_manager-relay"));
    cmd.env_clear()
        .env("RELAY_DATA_DIR", dir)
        .env("RELAY_AUTH_TOKEN", "fixture-only")
        .env("RELAY_PORT", addr.port().to_string())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    if operator {
        cmd.env("RELAY_BIND", "127.0.0.1")
            .env("RELAY_TLS_CERT", dir.join("chain.pem"))
            .env("RELAY_TLS_KEY", dir.join("key.pem"));
    }
    Server(cmd.spawn().unwrap(), addr)
}

impl Server {
    async fn ready(&mut self) {
        for _ in 0..200 {
            if tokio::net::TcpStream::connect(self.1).await.is_ok() {
                return;
            }
            assert!(self.0.try_wait().unwrap().is_none());
            tokio::time::sleep(Duration::from_millis(25)).await;
        }
        panic!("relay not ready");
    }
    async fn fingerprint(&self, root: &str) -> Result<String, reqwest::Error> {
        let client = reqwest::Client::builder()
            .no_proxy()
            .tls_built_in_root_certs(false)
            .add_root_certificate(reqwest::Certificate::from_pem(root.as_bytes())?)
            .timeout(Duration::from_secs(3))
            .build()?;
        let reply: serde_json::Value = client
            .get(format!("https://{}/health", self.1))
            .send()
            .await?
            .error_for_status()?
            .json()
            .await?;
        Ok(reply["certFingerprint"].as_str().unwrap().to_owned())
    }
}

fn identity(name: &str, ca: bool) -> (CertificateParams, KeyPair) {
    let mut params = CertificateParams::new(vec!["127.0.0.1".into()]).unwrap();
    params.distinguished_name = DistinguishedName::new();
    params.distinguished_name.push(DnType::CommonName, name);
    if ca {
        params.is_ca = IsCa::Ca(BasicConstraints::Unconstrained);
    }
    (params, KeyPair::generate().unwrap())
}

#[tokio::test]
async fn loopback_identity_survives_restart_and_partial_identity_fails_closed() {
    let dir = tempfile::tempdir().unwrap();
    let mut server = start(dir.path(), false);
    server.ready().await;
    let pem = std::fs::read_to_string(dir.path().join("relay-cert.pem")).unwrap();
    let pin = server.fingerprint(&pem).await.unwrap();
    drop(server);
    let mut again = start(dir.path(), false);
    again.ready().await;
    assert_eq!(again.fingerprint(&pem).await.unwrap(), pin);
    drop(again);
    std::fs::remove_file(dir.path().join("relay-key.pem")).unwrap();
    let mut broken = start(dir.path(), false);
    for _ in 0..200 {
        if let Some(status) = broken.0.try_wait().unwrap() {
            assert!(!status.success());
            assert!(!dir.path().join("relay-key.pem").exists());
            return;
        }
        tokio::time::sleep(Duration::from_millis(25)).await;
    }
    panic!("incomplete identity should stop startup");
}

#[tokio::test]
async fn explicit_bind_serves_intermediate_and_renewed_leaf() {
    let dir = tempfile::tempdir().unwrap();
    let (params, rk) = identity("test root", true);
    let root = rcgen::CertifiedIssuer::self_signed(params, rk).unwrap();
    let (params, ik) = identity("test intermediate", true);
    let issuer = rcgen::CertifiedIssuer::signed_by(params, ik, &root).unwrap();
    let mut pins = Vec::new();
    for renew in [false, false, true] {
        if pins.is_empty() || renew {
            let (params, key) = identity("test leaf", false);
            let leaf = params.signed_by(&key, &issuer).unwrap();
            std::fs::write(dir.path().join("chain.pem"), leaf.pem() + &issuer.pem()).unwrap();
            std::fs::write(dir.path().join("key.pem"), key.serialize_pem()).unwrap();
        }
        let mut server = start(dir.path(), true);
        server.ready().await;
        let (foreign, key) = identity("other root", true);
        assert!(server
            .fingerprint(&foreign.self_signed(&key).unwrap().pem())
            .await
            .is_err());
        pins.push(server.fingerprint(&root.pem()).await.unwrap());
    }
    assert_eq!(pins[0], pins[1]);
    assert_ne!(pins[1], pins[2]);
}
