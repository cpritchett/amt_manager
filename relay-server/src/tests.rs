//! All sockets use loopback and ephemeral ports. No network discovery.
use super::*;
use serde_json::{json, Value};
use tokio::{
    net::TcpListener,
    time::{sleep, timeout},
};
use tokio_tungstenite::{connect_async, tungstenite::Message as Frame};

const TOKEN: &str = "fixture-only";
const LIMIT: Duration = Duration::from_secs(10);

struct Lab {
    state: RelayState,
    addr: std::net::SocketAddr,
    client: reqwest::Client,
    server: tokio::task::JoinHandle<()>,
    _dir: tempfile::TempDir,
    device: TcpListener,
    tls: tokio_rustls::TlsAcceptor,
}

impl Drop for Lab {
    fn drop(&mut self) {
        self.state.sessions.shutdown();
        self.server.abort();
    }
}

impl Lab {
    async fn new(pending: Duration, active: Duration) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let device = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let identity = rcgen::generate_simple_self_signed(vec!["127.0.0.1".into()]).unwrap();
        let config = rustls::ServerConfig::builder_with_provider(Arc::new(
            rustls::crypto::aws_lc_rs::default_provider(),
        ))
        .with_safe_default_protocol_versions()
        .unwrap()
        .with_no_client_auth()
        .with_single_cert(
            vec![identity.cert.der().clone()],
            rustls::pki_types::PrivatePkcs8KeyDer::from(identity.key_pair.serialize_der()).into(),
        )
        .unwrap();
        let mut host = DeviceInfo::new("127.0.0.1", 16992);
        host.id = "test".into();
        host.cert_fingerprint = pem_fingerprint(&identity.cert.pem()).unwrap();
        let key = [8; 32];
        let cred = CredentialEntry {
            device_id: host.id.clone(),
            username: "admin".into(),
            password_encrypted: crypto::encrypt(&key, "synthetic").unwrap(),
        };
        let state = RelayState {
            devices: Arc::new(Mutex::new(vec![host])),
            sessions: Sessions::default(),
            pending_ttl: pending,
            active_ttl: active,
            redirect_port: device.local_addr().unwrap().port(),
            credentials: Arc::new(Mutex::new(HashMap::from([("test".into(), cred)]))),
            crypto_key: Arc::new(key),
            auth_token: Some(Arc::from(TOKEN)),
            tls_fingerprint: Arc::from("fixture"),
            data_dir: Some(dir.path().into()),
        };
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let app = router(state.clone());
        let server = tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
        let client = reqwest::Client::builder()
            .no_proxy()
            .timeout(LIMIT)
            .build()
            .unwrap();
        Self {
            state,
            addr,
            client,
            server,
            _dir: dir,
            device,
            tls: tokio_rustls::TlsAcceptor::from(Arc::new(config)),
        }
    }

    fn url(&self, path: &str) -> String {
        format!("http://{}{path}", self.addr)
    }
    async fn post(&self, path: &str, body: Value) -> Value {
        let reply = self
            .client
            .post(self.url(path))
            .header("X-Relay-Token", TOKEN)
            .json(&body)
            .send()
            .await
            .unwrap();
        assert_eq!(reply.status(), 200, "{path}");
        reply.json().await.unwrap()
    }
    async fn start(&self, kind: &str) -> (String, String) {
        let reply = self
            .post(&format!("/api/{kind}/start"), json!({"deviceId":"test"}))
            .await;
        let url = reply["wsUrl"].as_str().unwrap();
        assert!(url.starts_with(&format!("/ws/{kind}?session=")));
        assert!(!url.contains(TOKEN));
        (
            reply["sessionId"].as_str().unwrap().into(),
            format!("ws://{}{url}", self.addr),
        )
    }
    async fn empty(&self) {
        timeout(Duration::from_secs(2), async {
            while self.state.sessions.len() != 0 {
                sleep(Duration::from_millis(5)).await;
            }
        })
        .await
        .expect("session leak");
    }

    async fn negotiate(&self, kind: &str) -> tokio_rustls::server::TlsStream<TcpStream> {
        let (tcp, _) = self.device.accept().await.unwrap();
        let mut s = self.tls.accept(tcp).await.unwrap();
        let protocol = if kind == "kvm" {
            Protocol::Kvm
        } else {
            Protocol::Sol
        };
        async fn expect(s: &mut tokio_rustls::server::TlsStream<TcpStream>, expected: Vec<u8>) {
            let mut actual = vec![0; expected.len()];
            s.read_exact(&mut actual).await.unwrap();
            assert_eq!(actual, expected);
        }
        expect(&mut s, cira::build_start_session(protocol)).await;
        s.write_all(&[0x11, 0, 0, 0]).await.unwrap();
        s.write_all(&[0; 9]).await.unwrap();
        expect(&mut s, cira::build_auth_query_methods()).await;
        s.write_all(&[0x14, 0, 0, 0, 0, 2, 0, 0, 0, 1, 4])
            .await
            .unwrap();
        expect(&mut s, cira::build_auth_query_digest("admin")).await;
        s.write_all(b"\x14\x01\0\0\x04\x0c\0\0\0\x03lab\x02ab\x04auth")
            .await
            .unwrap();
        let mut header = [0; 9];
        s.read_exact(&mut header).await.unwrap();
        assert_eq!(header[0], 0x13);
        let mut response = vec![0; u32::from_le_bytes(header[5..].try_into().unwrap()) as usize];
        s.read_exact(&mut response).await.unwrap();
        assert!(response.starts_with(b"\x05admin"));
        s.write_all(&[0x14, 0, 0, 0, 4, 0, 0, 0, 0]).await.unwrap();
        if kind == "kvm" {
            expect(&mut s, cira::build_kvm_start()).await;
        } else {
            expect(&mut s, cira::build_sol_settings(1)).await;
            expect(&mut s, cira::build_serial_state(2)).await;
        }
        s
    }
}

async fn denied(url: &str) {
    match connect_async(url).await {
        Err(tokio_tungstenite::tungstenite::Error::Http(r)) => assert_eq!(r.status(), 401),
        _ => panic!("expected denied upgrade"),
    }
}

#[tokio::test]
async fn protected_routes_require_token_and_upgrades_require_matching_single_use_grant() {
    timeout(LIMIT, async {
        let lab = Lab::new(LIMIT, LIMIT).await;
        assert_eq!(
            lab.client
                .get(lab.url("/health"))
                .send()
                .await
                .unwrap()
                .status(),
            200
        );
        for path in [
            "/api/devices",
            "/api/discover",
            "/api/credentials",
            "/api/credentials/validate",
            "/api/wsman/proxy",
            "/api/ider/start",
            "/api/ider/stop",
            "/api/kvm/start",
            "/api/kvm/stop",
            "/api/serial/start",
            "/api/serial/stop",
        ] {
            for token in [None, Some("wrong"), Some(TOKEN)] {
                let mut req = lab
                    .client
                    .post(lab.url(path))
                    .json(&json!({"range":"invalid"}));
                if let Some(t) = token {
                    req = req.header("X-Relay-Token", t);
                }
                assert_eq!(
                    req.send().await.unwrap().status() == 401,
                    token != Some(TOKEN),
                    "{path}"
                );
            }
        }
        let mut disabled = lab.state.clone();
        disabled.auth_token = None;
        assert!(!disabled.is_authenticated(&HeaderMap::new()));
        let (id, url) = lab.start("kvm").await;
        denied(&url.replace(&id, "other")).await;
        denied(&url.replace("/kvm", "/serial")).await;
        denied(&format!("{url}wrong")).await;
        let (a, b) = tokio::join!(connect_async(&url), connect_async(&url));
        assert_ne!(a.is_ok(), b.is_ok());
        let (ws, _) = a.or(b).unwrap();
        denied(&url).await;
        let device = lab.negotiate("kvm").await;
        drop(ws);
        lab.empty().await;
        drop(device);
        let (_, url) = lab.start("serial").await;
        assert!(!lab
            .client
            .get(url.replacen("ws:", "http:", 1))
            .send()
            .await
            .unwrap()
            .status()
            .is_success());
        lab.empty().await;
        denied(&url).await;
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn reconnect_both_streams_after_close_device_loss_and_explicit_stop() {
    timeout(Duration::from_secs(20), async {
        let lab = Lab::new(LIMIT, LIMIT).await;
        for kind in ["kvm", "serial"] {
            for end in ["client", "device", "stop", "client"] {
                let (id, url) = lab.start(kind).await;
                let (mut ws, _) = connect_async(&url).await.unwrap();
                let mut device = lab.negotiate(kind).await;
                ws.send(Frame::Binary(b"ok".to_vec())).await.unwrap();
                let expected = if kind == "kvm" {
                    b"ok".to_vec()
                } else {
                    cira::build_sol_data(2, b"ok")
                };
                let mut buf = vec![0; expected.len()];
                device.read_exact(&mut buf).await.unwrap();
                assert_eq!(buf, expected);
                if kind == "serial" {
                    device.write_all(&[0x2a, 0, 0, 0, 0]).await.unwrap();
                    device
                        .write_all(&[
                            0, 0, 0, 2, 0, 65, 66, 0x2b, 0, 0, 0, 0, 0, 0, 0, 0x2a, 0, 0, 0, 0, 0,
                            0, 0, 1, 0, 67,
                        ])
                        .await
                        .unwrap();
                    if end == "device" {
                        let mut heartbeat = [0; 8];
                        device.read_exact(&mut heartbeat).await.unwrap();
                        assert_eq!(heartbeat.to_vec(), cira::build_keepalive(3));
                    }
                } else {
                    device.write_all(b"A").await.unwrap();
                    device.write_all(b"BC").await.unwrap();
                }
                let mut data = Vec::new();
                while data.len() < 3 {
                    data.extend(ws.next().await.unwrap().unwrap().into_data());
                }
                assert_eq!(data, b"ABC");
                match end {
                    "client" => ws.close(None).await.unwrap(),
                    "device" => drop(device),
                    _ => {
                        assert_eq!(
                            lab.post(&format!("/api/{kind}/stop"), json!({"sessionId":id}))
                                .await["status"],
                            "ok"
                        );
                        assert!(!matches!(ws.next().await, Some(Ok(Frame::Binary(_)))));
                    }
                }
                lab.empty().await;
                denied(&url).await;
            }
        }
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn expired_stopped_and_shutdown_sessions_cannot_attach() {
    timeout(LIMIT, async {
        let lab = Lab::new(Duration::from_millis(150), Duration::from_millis(200)).await;
        let (_, url) = lab.start("kvm").await;
        lab.empty().await;
        denied(&url).await;
        let (id, url) = lab.start("serial").await;
        lab.post("/api/serial/stop", json!({"sessionId":id})).await;
        denied(&url).await;
        for shutdown in [false, true] {
            let (_, url) = lab.start("kvm").await;
            let (mut ws, _) = connect_async(&url).await.unwrap();
            let _device = lab.negotiate("kvm").await;
            if shutdown {
                lab.state.sessions.shutdown();
            }
            assert!(!matches!(ws.next().await, Some(Ok(Frame::Binary(_)))));
            lab.empty().await;
        }
    })
    .await
    .unwrap();
}
