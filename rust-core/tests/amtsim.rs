//! Read-only interoperability check. See docs/simulator.md for the pinned fixture.
use amt_manager_core::{api, wsman::AmtWsmanClient};

#[tokio::test]
#[ignore = "requires amtsim on loopback"]
async fn reads_simulated_identity_and_power() {
    const HOST: &str = "127.0.0.1";
    const PORT: u16 = 26992;
    // Public test values from amtsim's internal/server/server.go.
    let password = std::env::var("AMTSIM_TEST_PASSWORD")
        .expect("Use the public fixture login shown in docs/simulator.md");
    let mut client = AmtWsmanClient::new(HOST, PORT, "admin", &password, false).unwrap();
    let settings = client
        .get(
            "http://intel.com/wbem/wscim/1/amt-schema/1/AMT_GeneralSettings",
            &[],
        )
        .await
        .unwrap();
    assert_eq!(
        settings.find_text("HostOSFQDN").as_deref(),
        Some("AMTSIM-HOST")
    );
    let power = client
        .enumerate_all("http://schemas.dmtf.org/wbem/wscim/1/cim-schema/2/CIM_AssociatedPowerManagementService")
        .await
        .unwrap();
    assert_eq!(power.find_text("PowerState").as_deref(), Some("2"));

    let device = api::test_connection(HOST.into(), PORT, "admin".into(), password, false, None)
        .await
        .unwrap();
    assert_eq!(device.mac_address, "00-00-00-00-00-00");
    assert_eq!(device.version, "14.0.45");
}
