# Read AMT data without hardware

Use [Scott Baker’s amtsim](https://github.com/scottmbaker/amtsim) as a
disposable device. The project focuses on CIRA and client control mode.
Its local WS-MAN listener also answers the reads below without activation,
a relay or an MPS server.

Start a fresh instance in a temporary directory with Git and Go 1.25.5
or newer. Keep it on loopback. The fixture uses HTTP and a public test
login. Never give it real credentials or expose it on your LAN.

```sh
cd "$(mktemp -d)"
git clone https://github.com/scottmbaker/amtsim.git
cd amtsim
git checkout --detach 2f57273f68353dd226826c78d759284db883a69a
go run ./cmd/amtsim -listen 127.0.0.1:26992
```

Wait for the listener. The message about the device being unprovisioned
is expected. In another terminal at the AMT Manager repository root, run

```sh
cargo test --locked --manifest-path rust-core/Cargo.toml --test amtsim -- --ignored
```

The test uses the Rust client and the same connection probe as the Flutter
bridge. It checks Digest, Get, Enumerate and Pull against the simulator's
host name, power state, MAC address and firmware. A fresh instance reports
power state 2 and firmware 14.0.45. Stop the simulator with Ctrl+C.

This test sends no power commands. The simulator implements
`CIM_PowerManagementService/RequestPowerStateChange` while the app sends
`AMT_PowerService/RequestState`. An HTTP success alone cannot confirm a
power operation. Test actual power changes, discovery, TLS pinning, KVM,
serial and virtual media separately with authorized hardware.
