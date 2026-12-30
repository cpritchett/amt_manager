//! All sockets use loopback and ephemeral ports. No network discovery.
use super::*;
use serde_json::{json, Value};
use tokio::{
    net::TcpListener,
    time::{sleep, timeout},
};
use tokio_tungstenite::{connect_async, tungstenite::Message as Frame};

mod enrollment;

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
            rustls::pki_types::PrivatePkcs8KeyDer::from(identity.signing_key.serialize_der())
                .into(),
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
            snapshot: Arc::default(),
            discovery: vec![DeviceInfo::new("127.0.0.2", 16992)],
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
            "/api/devices/certificate",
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
                ws.send(Frame::Binary(b"ok".as_slice().into()))
                    .await
                    .unwrap();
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

#[tokio::test]
async fn flutter_device_lifecycle_and_wsman_actions() {
    timeout(Duration::from_secs(20), exercise_api())
        .await
        .unwrap();
}

async fn exercise_api() {
    let lab = Lab::new(LIMIT, LIMIT).await;
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let actions = Arc::new(Mutex::new(Vec::new()));
    let log = actions.clone();
    async fn soap(
        State(log): State<Arc<Mutex<Vec<String>>>>,
        headers: HeaderMap,
        body: String,
    ) -> Response {
        let auth = headers
            .get("authorization")
            .and_then(|v| v.to_str().ok())
            .unwrap_or_default();
        if !auth.starts_with("Digest ") || auth.contains("rejected") {
            return (
                StatusCode::UNAUTHORIZED,
                [(
                    "www-authenticate",
                    r#"Digest realm="lab", nonce="fixture", qop="auth", algorithm=MD5"#,
                )],
            )
                .into_response();
        }
        log.lock().await.push(body.clone());
        if body.contains("urn:uncertain") {
            return (StatusCode::INTERNAL_SERVER_ERROR,"<s:Envelope xmlns:s='http://www.w3.org/2003/05/soap-envelope'><s:Body><s:Fault><s:Reason><s:Text>Timeout</s:Text></s:Reason></s:Fault></s:Body></s:Envelope>").into_response();
        }
        if body.contains("BrokenRead") {
            return (StatusCode::INTERNAL_SERVER_ERROR,"<s:Envelope xmlns:s='http://www.w3.org/2003/05/soap-envelope'><s:Body><s:Fault><s:Reason><s:Text>Access Denied</s:Text></s:Reason></s:Fault></s:Body></s:Envelope>").into_response();
        }
        "<s:Envelope xmlns:s='http://www.w3.org/2003/05/soap-envelope'><s:Body><SystemName>Desk</SystemName><InstanceID>AMT</InstanceID><VersionString>16.1</VersionString><SessionID>fixture-media</SessionID><ReturnValue>0</ReturnValue></s:Body></s:Envelope>".into_response()
    }
    let app = Router::new()
        .route("/wsman", get(soap).post(soap))
        .with_state(log);
    let server = tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
    let creds = json!({"host":"127.0.0.1","port":port,"useTls":false,"username":"admin","password":"placeholder"});
    let discovery = lab
        .post("/api/discover", json!({"range":"127.0.0.2"}))
        .await;
    assert_eq!(discovery, json!({"status":"ok","count":2}));
    let added = lab.post("/api/devices", creds.clone()).await;
    let device = &added["device"];
    let id = device["id"].as_str().unwrap();
    assert_eq!(device["httpPort"], port);
    assert_eq!(device["amtVersion"], "16.1");
    assert_eq!(device["ipAddress"], "127.0.0.1");
    assert_eq!(device["useTls"], false);
    assert!(device["lastSeen"].is_number() && device["managementMode"].is_string());
    let list = lab
        .client
        .get(lab.url("/api/devices"))
        .header("X-Relay-Token", TOKEN)
        .send()
        .await
        .unwrap()
        .json::<Value>()
        .await
        .unwrap();
    assert!(list["devices"].as_array().unwrap().contains(device));
    assert!(!list.to_string().contains("placeholder"));
    assert_eq!(
        lab.post("/api/credentials/validate", creds.clone()).await["status"],
        "ok"
    );
    let mut changed = creds.clone();
    changed["username"] = json!("rejected");
    let bad = lab
        .client
        .post(lab.url("/api/credentials/validate"))
        .header("X-Relay-Token", TOKEN)
        .json(&changed)
        .send()
        .await
        .unwrap();
    assert_eq!(bad.status(), 401);
    changed["username"] = json!("updated");
    assert_eq!(lab.post("/api/credentials", changed).await["status"], "ok");
    let stored = lab
        .state
        .devices
        .lock()
        .await
        .iter()
        .find(|d| d.id == id)
        .unwrap()
        .clone();
    assert_eq!(
        lookup_credentials(&lab.state, &stored).await.unwrap().0,
        "updated"
    );
    for (action, status) in [
        ("Get@urn:fixture", "ok"),
        ("RequestState@urn:power", "ok"),
        ("RequestState@urn:uncertain", "fault"),
        ("BrokenRead@urn:fixture", "fault"),
    ] {
        let result = lab
            .post(
                "/api/wsman/proxy",
                json!({"deviceId":id,"action":action,"body":"<Fixture/>"}),
            )
            .await;
        assert_eq!(result["status"], status, "{result}");
    }
    assert_eq!(
        actions
            .lock()
            .await
            .iter()
            .filter(|body| body.contains("urn:uncertain"))
            .count(),
        1,
        "uncertain write was replayed"
    );
    let media = lab
        .post(
            "/api/ider/start",
            json!({"deviceId":id,"isoPath":"fixture.iso"}),
        )
        .await;
    assert_eq!(media["status"], "Attached", "{media}");
    assert_eq!(media["sessionId"], "fixture-media");
    assert_eq!(
        lab.post(
            &format!("/api/ider/stop?deviceId={id}"),
            json!({"sessionId":media["sessionId"]})
        )
        .await["status"],
        "ok"
    );
    let seen = actions.lock().await.join("");
    for op in [
        "RequestState",
        "StartMediaFamily",
        "StopMediaFamily",
        "EndSession",
        "fixture.iso",
    ] {
        assert!(seen.contains(op), "{op}");
    }
    server.abort();
    let _ = server.await;
    let failed = lab
        .client
        .post(lab.url("/api/devices"))
        .header("X-Relay-Token", TOKEN)
        .json(&creds)
        .send()
        .await
        .unwrap();
    assert_eq!(failed.status(), 502);
    let bad = lab
        .client
        .post(lab.url("/api/kvm/start"))
        .header("X-Relay-Token", TOKEN)
        .json(&json!({"deviceId":5}))
        .send()
        .await
        .unwrap();
    assert_eq!(bad.status(), 422);
    assert_eq!(
        lab.post("/api/serial/start", json!({"deviceId":"missing"}))
            .await["status"],
        "error"
    );
    for status in [200, 404] {
        let response = lab
            .client
            .delete(lab.url(&format!("/api/devices?deviceId={id}")))
            .header("X-Relay-Token", TOKEN)
            .send()
            .await
            .unwrap();
        assert_eq!(response.status(), status);
    }
    assert!(lookup_credentials(&lab.state, &stored).await.is_none());
}

#[tokio::test]
async fn restart_preserves_pins_credentials_and_identity_but_never_live_grants() {
    timeout(LIMIT, async {
        let lab = Lab::new(LIMIT, LIMIT).await;
        let (_, url) = lab.start("serial").await;
        let pin = lab.state.devices.lock().await[0].cert_fingerprint.clone();
        let mut state = lab.state.clone();
        state.discovery = vec![DeviceInfo::new("127.0.0.1", 16992)];
        run_discovery_scan(&state, None).await;
        flush_state(&state).await.unwrap();
        let path = state_file_path(state.data_dir.as_ref().unwrap());
        let raw = std::fs::read_to_string(&path).unwrap();
        assert!(!raw.contains("synthetic") && !raw.contains("ticket"));
        let mut restarted = Lab::new(LIMIT, LIMIT).await;
        restarted.state.data_dir = state.data_dir.clone();
        restarted.state.devices.lock().await.clear();
        restarted.state.credentials.lock().await.clear();
        load_persisted_state(&restarted.state).await.unwrap();
        let device = restarted.state.devices.lock().await[0].clone();
        assert_eq!(device.id, "test");
        assert_eq!(device.cert_fingerprint, pin);
        assert_eq!(
            lookup_credentials(&restarted.state, &device)
                .await
                .unwrap()
                .1,
            "synthetic"
        );
        denied(&url.replace(&lab.addr.to_string(), &restarted.addr.to_string())).await;
        let mut wrong = restarted.state.clone();
        wrong.crypto_key = Arc::new([9; 32]);
        assert!(load_persisted_state(&wrong).await.is_err());
        assert_eq!(std::fs::read_to_string(&path).unwrap(), raw);
        std::fs::write(&path, "broken").unwrap();
        assert!(load_persisted_state(&restarted.state).await.is_err());
        assert_eq!(std::fs::read_to_string(&path).unwrap(), "broken");
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn direct_and_proxied_tls_require_the_approved_leaf_and_allow_explicit_recovery() {
    timeout(Duration::from_secs(15), exercise_trust())
        .await
        .unwrap();
}

async fn exercise_trust() {
    let lab = Lab::new(LIMIT, LIMIT).await;
    let port = lab.state.redirect_port;
    let approved = lab.state.devices.lock().await[0].cert_fingerprint.clone();
    let changed = "ab".repeat(32);
    let direct = |pin: Option<String>| {
        amt_manager_core::api::wsman_request(
            "127.0.0.1".into(),
            port,
            "admin".into(),
            "fixture".into(),
            true,
            pin,
            "Get".into(),
            "urn:fixture".into(),
            None,
            None,
        )
    };
    let proxy = || {
        lab.post(
            "/api/wsman/proxy",
            json!({"deviceId":"test","action":"Get@urn:fixture","body":""}),
        )
    };

    {
        let mut devices = lab.state.devices.lock().await;
        let host = &mut devices[0];
        host.use_tls = true;
        host.https_port = port;
        host.cert_fingerprint.clear();
    }
    assert!(direct(None).await.is_err());
    assert_eq!(proxy().await["status"], "error");
    assert!(amt_manager_core::sol::build_tls_config(None).is_err());
    assert!(amt_manager_core::sol::build_tls_config(Some("malformed")).is_err());
    let (_, url) = lab.start("serial").await;
    let (mut ws, _) = connect_async(url).await.unwrap();
    assert!(!matches!(ws.next().await, Some(Ok(Frame::Binary(_)))));
    lab.empty().await;

    // A new certificate must not update the saved pin automatically.
    lab.state.devices.lock().await[0]
        .cert_fingerprint
        .clone_from(&changed);
    let handshake = || async {
        let (stream, _) = lab.device.accept().await.unwrap();
        lab.tls.accept(stream).await
    };
    let (result, peer) = tokio::join!(direct(Some(changed.clone())), handshake());
    assert!(result.is_err() && peer.is_err());
    let (result, peer) = tokio::join!(proxy(), handshake());
    assert_eq!(result["status"], "error");
    assert!(peer.is_err());
    for kind in ["kvm", "serial"] {
        let (_, url) = lab.start(kind).await;
        let (mut ws, _) = connect_async(url).await.unwrap();
        assert!(handshake().await.is_err());
        assert!(!matches!(ws.next().await, Some(Ok(Frame::Binary(_)))));
        lab.empty().await;
    }
    assert_eq!(lab.state.devices.lock().await[0].cert_fingerprint, changed);
    // Model deliberate operator approval following out-of-band verification.
    lab.state.devices.lock().await[0]
        .cert_fingerprint
        .clone_from(&approved);
    let serve = || async {
        let tls = handshake().await.unwrap();
        let app = Router::new().route(
            "/wsman",
            post(|| async { "<Envelope><Body>ready</Body></Envelope>" }),
        );
        let builder =
            hyper_util::server::conn::auto::Builder::new(hyper_util::rt::TokioExecutor::new());
        builder
            .serve_connection(
                hyper_util::rt::TokioIo::new(tls),
                hyper_util::service::TowerToHyperService::new(app),
            )
            .await
            .unwrap();
    };
    let (result, ()) = tokio::join!(direct(Some(approved)), serve());
    assert!(result.unwrap().xml.contains("ready"));
    let (result, ()) = tokio::join!(proxy(), serve());
    assert_eq!(result["status"], "ok", "{result}");
    let (_, url) = lab.start("serial").await;
    let (ws, _) = connect_async(url).await.unwrap();
    let _peer = lab.negotiate("serial").await;
    drop(ws);
    lab.empty().await;
}

#[derive(Clone, Default)]
struct PowerFixture {
    reads: Arc<std::sync::atomic::AtomicUsize>,
    writes: Arc<std::sync::atomic::AtomicUsize>,
    started: Arc<tokio::sync::Notify>,
    release: Arc<tokio::sync::Notify>,
}

async fn power_device(
    State(fake): State<PowerFixture>,
    headers: HeaderMap,
    body: String,
) -> Response {
    use std::sync::atomic::Ordering::SeqCst;
    if !headers.contains_key("authorization") {
        assert!(!body.contains("RequestState"));
        return (
            StatusCode::UNAUTHORIZED,
            [(
                "www-authenticate",
                r#"Digest realm="lab", nonce="fixture", qop="auth", algorithm=MD5"#,
            )],
        )
            .into_response();
    }
    if body.contains("CIM_AssociatedPowerManagementService") {
        let reply = match fake.reads.fetch_add(1, SeqCst) {
            0 => "<EnumerationContext>first</EnumerationContext>",
            1 => {
                assert!(body.contains(">first</e:EnumerationContext>"));
                "<Items><Name>page</Name></Items><EnumerationContext>next&amp;last</EnumerationContext>"
            }
            _ => {
                assert!(body.contains(">next&amp;last</e:EnumerationContext>"));
                "<Items><PowerState>2</PowerState></Items><EndOfSequence />"
            }
        };
        return format!("<s:Envelope xmlns:s='http://www.w3.org/2003/05/soap-envelope'><s:Body>{reply}</s:Body></s:Envelope>").into_response();
    }
    assert!(body.contains("RequestState"));
    assert!(
        body.contains("xmlns:e=\"http://intel.com/wbem/wscim/1/amt-schema/1/AMT_PowerService\"")
    );
    match fake.writes.fetch_add(1, SeqCst) {
        0 => {
            fake.started.notify_one();
            fake.release.notified().await;
            // Drop the reply body after the write has already taken effect.
            let broken = futures_util::stream::once(async {
                Err::<String, _>(std::io::Error::other("fixture disconnected"))
            });
            axum::body::Body::from_stream(broken).into_response()
        }
        1 => {
            "<s:Envelope xmlns:s='http://www.w3.org/2003/05/soap-envelope'><s:Body><ReturnValue>0</ReturnValue></s:Body></s:Envelope>".into_response()
        }
        3 => "<s:Envelope xmlns:s='http://www.w3.org/2003/05/soap-envelope'><s:Body><s:Fault><s:Reason><s:Text>Denied</s:Text></s:Reason></s:Fault></s:Body></s:Envelope>".into_response(),
        4 => "<s:Envelope xmlns:s='http://www.w3.org/2003/05/soap-envelope'><s:Body><Name>Fault indicator</Name><ReturnValue>0</ReturnValue></s:Body></s:Envelope>".into_response(),
        5 => "<s:Envelope><ReturnValue>0</ReturnValue>".into_response(),
        _ => {
            "<s:Envelope xmlns:s='http://www.w3.org/2003/05/soap-envelope'><s:Body><ReturnValue>2</ReturnValue></s:Body></s:Envelope>".into_response()
        }
    }
}

#[tokio::test]
async fn power_delivery_and_audit() {
    for direct in [false, true] {
        timeout(LIMIT, exercise_power(direct)).await.unwrap();
    }
}

async fn exercise_power(direct: bool) {
    use std::sync::atomic::Ordering::SeqCst;
    let lab = Lab::new(LIMIT, LIMIT).await;
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    lab.state.devices.lock().await[0].http_port = port;
    let fake = PowerFixture::default();
    let app = Router::new()
        .route("/wsman", post(power_device))
        .with_state(fake.clone());
    let server = tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
    let dir = lab._dir.path();
    let call = |body: Value| {
        let lab = &lab;
        async move {
            if direct {
                let caller = if body["denied"] == true {
                    Caller::Unauthenticated
                } else {
                    Caller::Local
                };
                let mut client =
                    AmtWsmanClient::new("127.0.0.1", port, "admin", "synthetic", false).unwrap();
                let op = serde_json::from_value(body).unwrap();
                serde_json::to_value(power::execute(dir, caller, &mut client, op).await.unwrap())
                    .unwrap()
            } else {
                lab.post("/api/power", body).await
            }
        }
    };
    let input = |command: &str| json!({"requestId":uuid::Uuid::new_v4().to_string(),"deviceId":"test","command":command});
    if direct {
        let mut denied = input("On");
        denied["denied"] = json!(true);
        assert_eq!(call(denied).await["outcome"], "denied");
        assert_eq!(fake.writes.load(SeqCst), 0);
    }
    let first = input("ForceRestart");
    let (lost, ()) = tokio::join!(call(first.clone()), async {
        fake.started.notified().await;
        let duplicate = call(first.clone()).await;
        assert_eq!(duplicate["outcome"], "pending");
        assert_eq!(duplicate["replayed"], true);
        assert_eq!(call(input("ForceRestart")).await["outcome"], "busy");
        assert_eq!(fake.writes.load(SeqCst), 1);
        fake.release.notify_one();
    });
    assert_eq!(lost["outcome"], "unknown");
    assert_eq!(call(first.clone()).await["replayed"], true);
    assert_eq!(
        call(input("ForceRestart")).await["outcome"],
        "checkRequired"
    );
    let retry = || {
        let mut req = input("ForceRestart");
        req["retryOf"] = first["requestId"].clone();
        req
    };
    assert_eq!(call(retry()).await["outcome"], "conflict");
    let status = call(input("Status")).await;
    assert_eq!(status["powerState"], 2);
    assert_eq!(fake.reads.load(SeqCst), 3);
    assert_eq!(status["retryOf"], first["requestId"]);
    assert_eq!(fake.writes.load(SeqCst), 1);
    let second = retry();
    assert_eq!(call(second.clone()).await["outcome"], "accepted");
    assert_eq!(call(second).await["replayed"], true);
    assert_eq!(
        call(input("ForceRestart")).await["outcome"],
        "checkRequired"
    );
    assert_eq!(call(input("ForceOff")).await["outcome"], "rejected");
    assert_eq!(call(input("secret xml")).await["outcome"], "invalid");
    if !direct {
        let mut missing = input("On");
        missing["deviceId"] = json!("missing");
        assert_eq!(call(missing).await["outcome"], "denied");
        let bypass = lab.client.post(lab.url("/api/wsman/proxy")).header("X-Relay-Token", TOKEN)
            .json(&json!({"deviceId":"test","action":"RequestState@urn:AMT_PowerService","body":"<PowerState/>"}))
            .send().await.unwrap();
        assert_eq!(bypass.status(), 403);
        assert_eq!(
            lab.client
                .post(lab.url("/api/power"))
                .json(&input("On"))
                .send()
                .await
                .unwrap()
                .status(),
            401
        );
    }
    assert_eq!(fake.writes.load(SeqCst), 3);
    for (index, (command, outcome)) in [
        ("Off", "rejected"),
        ("On", "accepted"),
        ("ForceOff", "unknown"),
    ]
    .iter()
    .enumerate()
    {
        assert_eq!(call(input(command)).await["outcome"], *outcome);
        assert_eq!(fake.writes.load(SeqCst), index + 4);
    }
    let path = dir.join("power-audit.sqlite3");
    let db = rusqlite::Connection::open(&path).unwrap();
    let mut query = db
        .prepare("SELECT outcome FROM audit ORDER BY seq")
        .unwrap();
    let rows: Vec<String> = query
        .query_map([], |r| r.get(0))
        .unwrap()
        .collect::<Result<_, _>>()
        .unwrap();
    let mut expected = vec![
        "unknown",
        "replayed",
        "busy",
        "replayed",
        "checkRequired",
        "conflict",
        "observed",
        "accepted",
        "replayed",
        "checkRequired",
        "rejected",
        "invalid",
    ];
    if direct {
        expected.insert(0, "denied");
    } else {
        expected.extend(["denied", "denied"]);
    }
    expected.extend(["rejected", "accepted", "unknown"]);
    assert_eq!(rows, expected);
    let bytes = std::fs::read(path).unwrap();
    for secret in [TOKEN, "synthetic", "secret xml", "127.0.0.1", "Envelope"] {
        assert!(!String::from_utf8_lossy(&bytes).contains(secret));
    }
    server.abort();
}

#[tokio::test]
async fn request_limits_preserve_inventory_and_cleanup_capacity() {
    let lab = Lab::new(LIMIT, LIMIT).await;
    let post = |path: &str| {
        lab.client
            .post(lab.url(path))
            .header("X-Relay-Token", TOKEN)
    };
    for (path, max) in [("/api/devices", 16384), ("/api/wsman/proxy", 524288)] {
        let reply = post(path).body(vec![0; max + 1]).send().await.unwrap();
        assert_eq!(reply.status(), 413);
    }
    for i in 0..7 {
        let reply = post("/api/discover")
            .json(&json!({"range":"127.0.0.2"}))
            .send()
            .await
            .unwrap();
        assert_eq!(reply.status(), if i < 6 { 200 } else { 429 });
    }
    let mut last = String::new();
    for _ in 0..limits::SESSIONS {
        (last, _) = lab.start("kvm").await;
    }
    let busy = post("/api/kvm/start")
        .json(&json!({"deviceId":"test"}))
        .send()
        .await
        .unwrap();
    assert_eq!(busy.status(), 503);
    lab.post("/api/kvm/stop", json!({"sessionId":last})).await;
    lab.start("serial").await;
    let list = lab
        .client
        .get(lab.url("/api/devices"))
        .header("X-Relay-Token", TOKEN)
        .send()
        .await
        .unwrap();
    assert_eq!(list.status(), 200);
}

#[test]
fn private_by_default_and_explicit_management_ip() {
    assert_eq!(
        relay_address(None, None).unwrap().to_string(),
        "127.0.0.1:3001"
    );
    assert_eq!(
        relay_address(Some("192.0.2.20"), Some("8443"))
            .unwrap()
            .to_string(),
        "192.0.2.20:8443"
    );
    assert_eq!(
        relay_address(Some("::1"), None).unwrap().to_string(),
        "[::1]:3001"
    );
    assert!(relay_address(Some("bad-address"), None).is_err());
}

#[tokio::test]
async fn rotation_rehearsal_keeps_a_restorable_snapshot_until_verified() {
    let original = Lab::new(LIMIT, LIMIT).await;
    flush_state(&original.state).await.unwrap();
    let source = original.state.data_dir.as_ref().unwrap();
    let before = std::fs::read(state_file_path(source)).unwrap();
    let mut staged = Lab::new(LIMIT, LIMIT).await;
    staged.state.data_dir = Some(source.clone());
    load_persisted_state(&staged.state).await.unwrap();
    let next = Arc::new([9; 32]);
    for record in staged.state.credentials.lock().await.values_mut() {
        let password =
            crypto::decrypt(&staged.state.crypto_key, &record.password_encrypted).unwrap();
        record.password_encrypted = crypto::encrypt(&next, &password).unwrap();
    }
    staged.state.crypto_key = next;
    // A blocked staging path simulates an interrupted write. Never modify the source.
    staged.state.data_dir = Some(state_file_path(source));
    assert!(flush_state(&staged.state).await.is_err());
    assert_eq!(std::fs::read(state_file_path(source)).unwrap(), before);

    let dest = tempfile::tempdir().unwrap();
    staged.state.data_dir = Some(dest.path().into());
    flush_state(&staged.state).await.unwrap();
    let rotated = std::fs::read_to_string(state_file_path(dest.path())).unwrap();
    assert_ne!(rotated.as_bytes(), before);
    assert!(!rotated.contains("synthetic") && !rotated.contains(TOKEN));
    let mut restarted = Lab::new(LIMIT, LIMIT).await;
    restarted.state.data_dir = staged.state.data_dir.clone();
    restarted.state.credentials.lock().await.clear();
    assert!(load_persisted_state(&restarted.state).await.is_err());
    assert!(restarted.state.credentials.lock().await.is_empty());
    for state in [&staged.state, &original.state] {
        restarted.state.data_dir = state.data_dir.clone();
        restarted.state.crypto_key = state.crypto_key.clone();
        restarted.state.credentials.lock().await.clear();
        load_persisted_state(&restarted.state).await.unwrap();
        let device = restarted.state.devices.lock().await[0].clone();
        assert!(
            lookup_credentials(&restarted.state, &device)
                .await
                .unwrap()
                .1
                == "synthetic"
        );
    }
}
