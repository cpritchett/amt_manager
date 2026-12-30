//! Isolated TLS fixtures. Never connect to a physical device.
use super::*;
use amt_manager_core::api;

const HOST: &str = "127.0.0.1";

impl Lab {
    // Accept one TLS request at a time so the test can change the leaf at
    // any request boundary. Only record the operation and presence of auth.
    async fn serve_wsman(&self, count: usize, reject: bool) -> Vec<(String, bool)> {
        self.respond(count, reject, false).await
    }

    async fn respond(&self, count: usize, reject: bool, stale: bool) -> Vec<(String, bool)> {
        let events = Arc::new(Mutex::new(Vec::new()));
        for index in 0..count {
            let (stream, _) = self.device.accept().await.unwrap();
            let tls = self.tls.accept(stream).await.unwrap();
            let log = events.clone();
            let handler = move |headers: HeaderMap, body: String| async move {
                let auth = headers.contains_key("authorization");
                log.lock().await.push((body, auth));
                if stale && auth && index == 1 {
                    return (StatusCode::UNAUTHORIZED, [("www-authenticate",
                         r#"Digest realm="fixture", nonce="replacement", qop="auth", stale=true"#)]).into_response();
                }
                if stale && index == 2 {
                    let value = headers["authorization"].to_str().unwrap();
                    assert!(value.contains("nc=00000001") && value.contains("replacement"));
                }
                if !auth || reject {
                    return (
                        StatusCode::UNAUTHORIZED,
                        [(
                            "www-authenticate",
                            r#"Digest realm="fixture", nonce="test", qop="auth", stale=false"#,
                        )],
                    )
                        .into_response();
                }
                "<Envelope><SessionID>fixture</SessionID><SystemName>Test</SystemName></Envelope>"
                    .into_response()
            };
            let app = Router::new().route("/wsman", get(handler.clone()).post(handler));
            let builder =
                hyper_util::server::conn::auto::Builder::new(hyper_util::rt::TokioExecutor::new());
            builder
                .serve_connection(
                    hyper_util::rt::TokioIo::new(tls),
                    hyper_util::service::TowerToHyperService::new(app),
                )
                .await
                .unwrap();
        }
        Arc::try_unwrap(events).unwrap().into_inner()
    }

    pub(super) async fn registration_status(&self, path: &str, body: Value) -> StatusCode {
        self.client
            .post(self.url(path))
            .header("X-Relay-Token", TOKEN)
            .json(&body)
            .send()
            .await
            .unwrap()
            .status()
    }
}

#[tokio::test]
async fn enrollment_requires_approval_and_rechecks_every_tls_connection() {
    timeout(Duration::from_secs(30), check_enrollment())
        .await
        .unwrap();
}

async fn check_enrollment() {
    let lab = Lab::new(LIMIT, LIMIT).await;
    let other = Lab::new(LIMIT, LIMIT).await;
    let port = lab.state.redirect_port;
    let pin = normalize_fingerprint(&lab.state.devices.lock().await[0].cert_fingerprint);
    lab.state.devices.lock().await.clear();
    lab.state.credentials.lock().await.clear();
    let mut body = json!({"host":HOST,"port":port,"useTls":true,"username":"admin","password":uuid::Uuid::new_v4().to_string()});
    for path in ["/api/devices", "/api/credentials/validate"] {
        assert_eq!(
            lab.registration_status(path, body.clone()).await,
            StatusCode::PRECONDITION_REQUIRED
        );
    }
    let (status, ()) = tokio::join!(
        lab.registration_status("/api/devices/certificate", json!({"host":HOST,"port":port})),
        async { drop(lab.device.accept().await.unwrap()) }
    );
    assert_eq!(status, StatusCode::BAD_GATEWAY);
    let (observed, ()) = tokio::join!(
        lab.post("/api/devices/certificate", json!({"host":HOST,"port":port})),
        async {
            // The probe must stop at the certificate, before any HTTP request.
            let (stream, _) = lab.device.accept().await.unwrap();
            assert!(lab.tls.accept(stream).await.is_err());
        }
    );
    assert_eq!(observed["fingerprint"], pin);
    assert!(lab.state.devices.lock().await.is_empty());
    body["certificatePin"] = json!(pin);
    // Change identity just before an authenticated POST and again
    // during a later identity read. No request can cross that handshake.
    for reads in [2, 5] {
        let change = async {
            let events = lab.serve_wsman(reads, false).await;
            let (stream, _) = lab.device.accept().await.unwrap();
            assert!(other.tls.accept(stream).await.is_err());
            events
        };
        let (status, events) = tokio::join!(
            lab.registration_status("/api/devices", body.clone()),
            change
        );
        assert_eq!(status, StatusCode::BAD_GATEWAY);
        assert_eq!(
            events.iter().filter(|(_, auth)| *auth).count(),
            (reads - 1) / 2
        );
        assert!(lab.state.devices.lock().await.is_empty());
        assert!(lab.state.credentials.lock().await.is_empty());
    }
    let (status, events) = tokio::join!(
        lab.registration_status("/api/credentials/validate", body.clone()),
        lab.serve_wsman(3, true)
    );
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    assert_eq!(events.iter().filter(|(_, auth)| *auth).count(), 1);
    let (added, _) = tokio::join!(
        lab.post("/api/devices", body.clone()),
        lab.serve_wsman(9, false)
    );
    assert_eq!(added["device"]["httpsPort"], port);
    assert_eq!(lab.state.devices.lock().await[0].cert_fingerprint, pin);
    body["certificatePin"] = json!("ab".repeat(32));
    for path in ["/api/devices", "/api/credentials/validate"] {
        assert_eq!(
            lab.registration_status(path, body.clone()).await,
            StatusCode::CONFLICT
        );
    }
    assert_eq!(lab.state.devices.lock().await[0].cert_fingerprint, pin);
    // A connection closed before the peer presents a certificate is a transport
    // failure, not a changed saved identity. Never replace the saved pin.
    body["certificatePin"] = json!(pin);
    let (status, _) = tokio::join!(
        lab.registration_status("/api/credentials/validate", body),
        async { drop(lab.device.accept().await.unwrap()) }
    );
    assert_eq!(status, StatusCode::BAD_GATEWAY);
    assert_eq!(lab.state.devices.lock().await[0].cert_fingerprint, pin);
    let (result, _) = tokio::join!(
        api::test_connection(
            HOST.into(),
            port,
            "admin".into(),
            uuid::Uuid::new_v4().to_string(),
            true,
            Some(pin.clone())
        ),
        lab.serve_wsman(9, false)
    );
    assert_eq!(result.unwrap().cert_fingerprint, pin);
}

#[tokio::test]
async fn direct_session_ffi_keeps_custom_tls_port_for_start_and_cleanup() {
    timeout(Duration::from_secs(30), async {
        let lab = Lab::new(LIMIT, LIMIT).await;
        let port = lab.state.redirect_port;
        let pin = lab.state.devices.lock().await[0].cert_fingerprint.clone();
        let password = uuid::Uuid::new_v4().to_string();
        let run = async {
            let session = api::start_kvm_session(
                "d".into(),
                HOST.into(),
                port,
                "a".into(),
                password.clone(),
                true,
                Some(pin.clone()),
            )
            .await
            .unwrap();
            assert_eq!(session.ws_url, format!("wss://{HOST}:{port}/kvm/fixture"));
            api::end_kvm_session(
                HOST.into(),
                port,
                "a".into(),
                password.clone(),
                true,
                Some(pin.clone()),
                session.session_id,
            )
            .await
            .unwrap();
            let serial = api::start_serial_session(
                "d".into(),
                HOST.into(),
                port,
                "a".into(),
                password.clone(),
                true,
                Some(pin.clone()),
                115200,
            )
            .await
            .unwrap();
            api::end_serial_session(
                HOST.into(),
                port,
                "a".into(),
                password.clone(),
                true,
                Some(pin.clone()),
                serial.session_id,
            )
            .await
            .unwrap();
            let media = api::start_ider_session(
                "d".into(),
                HOST.into(),
                port,
                "a".into(),
                password.clone(),
                true,
                Some(pin.clone()),
                "test.iso".into(),
            )
            .await
            .unwrap();
            api::end_ider_session(
                HOST.into(),
                port,
                "a".into(),
                password.clone(),
                true,
                Some(pin),
                media.session_id,
            )
            .await
            .unwrap();
        };
        let ((), events) = tokio::join!(run, lab.serve_wsman(16, false));
        assert_eq!(events.iter().filter(|(_, auth)| *auth).count(), 8);
        for op in [
            "RequestState",
            "StartMediaFamily",
            "StopMediaFamily",
            "EndSession",
        ] {
            assert!(events.iter().any(|(body, auth)| *auth && body.contains(op)));
        }
        assert!(api::end_serial_session(
            HOST.into(),
            port,
            "a".into(),
            password.clone(),
            true,
            None,
            "fixture".into()
        )
        .await
        .is_err());
        let changed = api::end_kvm_session(
            HOST.into(),
            port,
            "a".into(),
            password.clone(),
            true,
            Some("ff".repeat(32)),
            "fixture".into(),
        );
        let reject = async {
            let (stream, _) = lab.device.accept().await.unwrap();
            assert!(lab.tls.accept(stream).await.is_err());
        };
        let (result, ()) = tokio::join!(changed, reject);
        assert!(result.is_err());
    })
    .await
    .unwrap();
}

#[tokio::test]
async fn incomplete_media_starts_release_exactly_once_with_the_same_pin() {
    timeout(Duration::from_secs(15), check_media_cleanup())
        .await
        .unwrap();
}

async fn check_media_cleanup() {
    let lab = Lab::new(LIMIT, LIMIT).await;
    let port = lab.state.redirect_port;
    let pin = normalize_fingerprint(&lab.state.devices.lock().await[0].cert_fingerprint);
    let password = uuid::Uuid::new_v4().to_string();
    let start = || {
        api::start_ider_session(
            "d".into(),
            HOST.into(),
            port,
            "a".into(),
            password.clone(),
            true,
            Some(pin.clone()),
            "test.iso".into(),
        )
    };
    let failed = async {
        lab.serve_wsman(2, false).await;
        lab.serve_wsman(2, true).await;
        lab.serve_wsman(2, false).await
    };
    let (result, events) = tokio::join!(start(), failed);
    assert!(result.is_err());
    assert!(events[1].1 && events[1].0.contains("EndSession") && events[1].0.contains("fixture"));

    let task = tokio::spawn(start());
    lab.serve_wsman(2, false).await;
    let (pending, _) = lab.device.accept().await.unwrap();
    task.abort();
    assert!(task.await.unwrap_err().is_cancelled());
    drop(pending);
    let cleanup = lab.serve_wsman(2, false).await;
    assert!(cleanup[1].1 && cleanup[1].0.contains("EndSession"));

    let retry = async {
        let mut events = lab.respond(3, false, true).await;
        events.extend(lab.serve_wsman(2, false).await);
        events
    };
    let (result, events) = tokio::join!(start(), retry);
    assert!(result.is_ok());
    assert!(events[4].1 && events[4].0.contains("StartMediaFamily"));
}
