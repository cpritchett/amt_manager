# AMT Manager

Manage Intel AMT devices from a desktop or phone. Search by name, address,
tag, model or firmware, check the management endpoint and confirm the
target before a power operation.

![AMT Manager showing six sample devices](docs/images/inventory.png)

## Try it without hardware

With the [build prerequisites](#prerequisites) installed, launch the
standalone demo from the repository root.

```sh
flutter pub get
flutter run -d macos -t lib/demo.dart
```

Replace `macos` with your Flutter device ID as needed. The demo skips
discovery, storage and native core initialization. Try the Manual filter,
search for `NUC` and open a sample device.

Choose **KVM → Start KVM**. Enable **Keyboard** and **Mouse** to interact
with the simulated desktop. Drag a title bar or use the square and close
buttons. Click a dock icon or press Tab to switch apps.

- **Notes** lets you type, edit and scroll through a note.
- **Sketch** lets you draw with the mouse. Pick a color or press 1–5.
  Undo the last stroke with the arrow button or Backspace.
- **Terminal** understands `help`, `hostname`, `cat notes.txt` and a few
  other built-in commands. It has no access to a real shell or files.
- **Power** inside KVM simulates shutdown, startup and restart locally.

Typed text is visible on the simulated screen. Use sample text only.
The desktop lives in memory. **Reconnect** clears the session and returns
to view-only mode. **Stop** or leaving KVM also discards your work.

![The offline KVM desktop with Notes open](docs/images/kvm.png)

Restart with `lib/main.dart` to manage real devices.

## In a homelab

<img src="docs/images/device.png" alt="Device details on a phone in dark mode" width="245" align="right">

- The regular app starts discovery on launch. Use it on a management
  network you administer. For a device on a different VLAN, choose
  **Add device** and enter a reachable address such as
  `nuc01.mgmt.home.arpa`. Leave TLS enabled and verify fingerprints.
- **Online** means the AMT controller responded. The host operating
  system may still be off. **Unverified** means the app has no current
  confirmation. It can include saved machines outside the last scan.
- Drag a device illustration to reorder the unfiltered list. The saved
  order applies to the full inventory. Search and filters disable dragging.
- On a phone using a relay, enter its reachable HTTPS address and token
  in **Settings**. Compare the certificate fingerprint with the relay's
  startup log. Keep the relay on a trusted network.

<br clear="right">

See the [roadmap](ROADMAP.md) for platform, protocol and release limitations.

## Architecture

```mermaid
graph LR
    UI[Flutter UI] -->|FFI desktop| Core[Rust core rust-core/]
    UI -->|HTTP mobile| Relay[Rust relay server relay-server/]
    Core -->|WS-MAN / RMCP+ / SSDP| Device[Intel AMT device]
    Core -->|CIRA SOL/KVM 16994/16995| Device
    Relay -->|WS-MAN proxy| Device
```

- **Desktop mode**: the app loads `libamt_manager_core` directly through
  flutter_rust_bridge FFI and talks to AMT devices on the local network itself.
  The serial terminal (SOL) and the KVM screen connect straight to the
  device's CIRA redirection port through the Rust core — no relay involved.
- **Mobile mode**: the app proxies requests through the relay server, which
  runs on a machine that can reach the AMT devices.

## Components

| Component | Path | Purpose |
|---|---|---|
| Flutter app | `lib/` | Cross-platform UI: device list, device detail, KVM, serial terminal, settings |
| Generated bindings | `lib/bridge/` | flutter_rust_bridge Dart bindings (do not hand-edit) |
| Rust core | `rust-core/` | Protocol library: WS-MAN Digest client (with optional cert pinning), RMCP+/SSDP discovery, KVM/IDER/SOL session management, direct SOL and KVM streaming over CIRA, per-field-encrypted credential store |
| Relay server | `relay-server/` | Axum HTTP/WebSocket server that bridges clients to AMT devices on the local network |

The FFI surface is defined in [rust-core/src/api/mod.rs](rust-core/src/api/mod.rs).

## Building

### Prerequisites

- Flutter SDK (3.x)
- Rust toolchain (`cargo`)
- flutter_rust_bridge codegen: `cargo install flutter_rust_bridge_codegen`

### Automatic Rust build

macOS debug, profile, release, and Xcode builds run
`scripts/build-desktop-rust.sh` automatically before bundling the app.
The script builds `libamt_manager_core.dylib` and packages it as
`amt_manager_core.framework` in the app bundle.

### 1. Build the Rust core dylib

```bash
cd rust-core
cargo build --release
# produces target/release/libamt_manager_core.dylib (macOS)
# or .so / .dll on Linux / Windows
```

### 2. Regenerate bindings (after changing the Rust API)

```bash
flutter_rust_bridge_codegen generate
# regenerates lib/bridge/*.dart and rust-core/src/frb_generated.rs
```

### 3. Run the app

```bash
flutter pub get
flutter run -d macos   # or android / ios / linux / windows
```

On desktop the app initializes the native core at startup
(`RustLib.init()`); if the dylib cannot be loaded it falls back to relay mode.

### Mobile Builds

For self-contained mobile apps with the Rust core bundled:

```bash
# Android (requires NDK + cargo-ndk)
./scripts/build-android-rust.sh
flutter build apk --release

# iOS (requires Xcode)
./scripts/build-ios-rust.sh
# Then link the static library in Xcode (see scripts/README.md)
flutter build ios --release
```

See [scripts/README.md](scripts/README.md) for detailed setup instructions.

## Running the relay server

The relay server listens on port **3001** by default (matching the client's
default relay URL) and always serves TLS (HTTPS/WSS). Override the port with
the `RELAY_PORT` environment variable:

```bash
cd relay-server
cargo run            # binds 0.0.0.0:3001
RELAY_PORT=8443 cargo run
```

### API endpoints

All endpoints except `/health` require authentication. `RELAY_AUTH_TOKEN`
is required at startup. Clients send the token as an
`X-Relay-Token` header (HTTP). WebSocket upgrades use a separate 60-second,
single-use `ticket` issued by `/api/kvm/start` or `/api/serial/start`; the
long-lived relay bearer token is never placed in a WebSocket URL.
The app's Settings screen has a matching "Auth token" field.

- `GET /health` — health check (unauthenticated); also reports `tls: true`
  and the server certificate's `certFingerprint` (SHA-256, colon-separated hex)
  so clients can verify trust-on-first-use pins out-of-band
- `POST /api/discover` — trigger SSDP/RMCP+ device discovery
- `GET /api/devices` — list devices as `{"devices": [...]}` matching the client's `AmtDevice` JSON contract
- `POST /api/devices` — add a device manually (`host`, `port`, `username`, `password`)
- `DELETE /api/devices?deviceId=<id>` — remove a device and its stored credentials
- `POST /api/kvm/start` — start a KVM session (`deviceId`), returns `sessionId` + `wsUrl`
- `POST /api/kvm/stop` — stop a KVM session (`sessionId`)
- `POST /api/serial/start` — start a serial-over-LAN session (`deviceId`), returns `sessionId` + `wsUrl`
- `POST /api/wsman/proxy` — proxy WS-MAN requests to a device. The `action`
  field uses `Action@ResourceUri` syntax (e.g. `Enumerate@http://intel.com/wbem/wscim/1/amt-schema/1/AMT_Package`);
  `body` carries the raw XML fragment wrapped in a SOAP envelope by the server.
- `GET /ws/kvm?session=<id>` — KVM video WebSocket
- `GET /ws/serial?session=<id>` — serial-over-LAN WebSocket

The relay URL and auth token are configurable in the app under Settings; the
relay URL defaults to `https://localhost:3001`. Because the relay uses a
self-signed certificate by default, the app pins its fingerprint via
trust-on-first-use: the first connection shows the full SHA-256 fingerprint
and asks you to confirm it (compare against the fingerprint logged by the
relay at startup or reported by `/health`). The pin is stored permanently;
any later mismatch is a hard failure.

### Relay configuration

| Environment variable | Default | Purpose |
|---|---|---|
| `RELAY_PORT` | `3001` | Listen port |
| `RELAY_AUTH_TOKEN` | *(required)* | Bearer token for all non-health endpoints. The relay refuses to start if this is unset or empty |
| `RELAY_CRYPTO_KEY` | *(random)* | 64-hex-char AES key for encrypting stored credentials; if unset a key is generated and persisted to `relay.key` (mode 0600) in the data directory |
| `RELAY_DATA_DIR` | platform app-data dir (`amt_manager-relay`) | Where `relay.key`, `relay-cert.pem`, `relay-key.pem` and `relay-state.json` (persisted devices + credentials) live |
| `RELAY_TLS_CERT` | *(unset)* | Path to a PEM certificate for the relay listener. Must be set together with `RELAY_TLS_KEY`. This is the supported production path — use a CA-issued certificate here |
| `RELAY_TLS_KEY` | *(unset)* | Path to the matching PEM private key |

When `RELAY_TLS_CERT`/`RELAY_TLS_KEY` are not set, the relay generates a
persistent self-signed certificate (`relay-cert.pem`/`relay-key.pem`, key mode
0600) in the data directory on first run and logs its SHA-256 fingerprint at
startup so you can compare it against the app's trust-on-first-use prompt.

## Credentials and security

Honest description of what is and isn't protected:

- **Flutter app storage**: AMT credentials live in a plain SQLite file
  (`amt_credentials.db` in the app documents directory). Individual fields
  (password, certificate PEM) are encrypted with AES-256-GCM; the master key
  normally lives in the OS keychain via `flutter_secure_storage`. If
  keychain access fails, the current fallback can store the master key in
  that same SQLite database. In that case anyone with the file can recover
  the encrypted fields. Device IDs and usernames are visible to anyone
  who can read the file. The relay bearer token is stored separately in
  `flutter_secure_storage`; legacy plaintext rows are migrated and removed on
  first read.
- **Rust core secret store** (`rust-core/src/db/secrets.rs`): same model —
  plain SQLite in the platform app-data directory with per-field AES-256-GCM
  encryption and a keyring master key. Set `AMT_MANAGER_DB_PATH` to relocate
  the database.
- **Relay server**: credentials are encrypted with AES-256-GCM before being
  written to `relay-state.json`; the key comes from `RELAY_CRYPTO_KEY` or the
  generated `relay.key` file. All traffic between app and relay is TLS: the
  relay either uses an operator-provided certificate
  (`RELAY_TLS_CERT`/`RELAY_TLS_KEY`) or a persistent self-signed certificate
  pinned by the app via trust-on-first-use (strict: any fingerprint change
  after the first confirmed connection is refused). With the self-signed
  fallback, security rests on verifying the fingerprint once — ideally
  against the value printed in the relay's startup log or `/health`.
- **Device connections**: the Rust WS-MAN client defaults to system-trust
  validation. Factory AMT certificates are self-signed, so an operator must
  explicitly pin the observed SHA-256 fingerprint before direct or relay
  management and redirection traffic can proceed. Pinned connections enforce
  the leaf fingerprint on every response. Explicit `AcceptInvalid` support
  remains only as a low-level escape hatch and is not used by application
  connection paths.

## Feature support matrix

| Feature | Status | Notes |
|---|---|---|
| SSDP / RMCP+ discovery | Supported | Native (desktop) and via relay `/api/discover` |
| Manual device add | Supported | Add a device by IP address or hostname from the device list (amt_manager-style "Add Computer"); entries persist across scans and share credentials/pins with discovered devices for the same host |
| WS-MAN Digest authentication | Supported | Get / Enumerate / Pull / Set actions |
| Credential storage | Supported | AES-256-GCM per field, keychain with local fallback (see Security above) |
| Power management | Supported | On / ForceOff / GracefulShutdown / ForceRestart via `AMT_PowerService` RequestState |
| Device removal | Supported | Deletes local credential + relay-side device record |
| Serial-over-LAN (SOL) | Experimental | Real session via relay `/api/serial/start` + WebSocket tunnel into the xterm UI; the relay requires a pinned device certificate and performs a CIRA handshake on TLS redirection port 16995. Requires a reachable AMT device with SOL configured. The baud-rate menu is informational only — SOL uses the speed configured on the device |
| KVM | Experimental | Direct CIRA/RFB through the Rust core, with a relay fallback (`/api/kvm/start` + WebSocket bridge). Device input and reconnect still need firmware validation. |
| IDER | Experimental | Attach/detach ISO flow on the device detail screen via `IderService`; prefers the relay `/api/ider/start` and `/api/ider/stop` routes (works on all platforms) and falls back to the native core for direct desktop connections. Requires a reachable AMT device with IDER configured |
| Certificate management UI | Supported | Device detail screen shows the observed certificate fingerprint, flags pin mismatches, and supports trust-on-first-use pinning plus unpin; pins are enforced on direct connections and by the relay (pinned-TLS redirection and WS-MAN proxy) |
| Scripting / MeshCommander scripts | Not implemented | No equivalent of MeshCommander's script runner |
| TLS certificate pinning | Supported (required) | `CertPolicy::Pin` / `CertPolicy::PinOnly` enforce the SHA-256 leaf fingerprint after every response; unpinned devices are rejected by proxied WS-MAN and CIRA redirection |

### Using KVM

Sessions start in **View only**, with local input forwarding off. The direct
Rust client still sends one synthetic Ctrl press and release to wake the AMT
video stream on the first refresh. Once video appears, enable **Mouse** and
**Keyboard** independently. Tap the display to focus it. Switching away from
the app releases held input and restores view-only mode. **Fullscreen** fills
the app window. Use Escape, Back or the exit icon to return.

**Power** shows the connected device and asks for confirmation. A restart can
interrupt video. **Reconnect** closes the current session and opens a new one
for the same device. **Stop** ends the session and leaves the viewer open.

Clients without a native decoder can receive relay statistics only. The
offline demo exercises controls locally and does not emulate AMT firmware.
[Track hardware validation and deferred KVM features in issue #9](https://github.com/nlistgarten/amt_manager/issues/9).

## Current implementation status

This is a usable Rust/Flutter prototype, not a production-ready replacement.
The honest status of the principal UI and integration surfaces is:

- **Implemented:** discovery, manual device entry, search, credential entry,
  WS-MAN power operations, device removal, certificate pinning, relay
  authentication, and SOL/KVM/IDER relay endpoints.
- **Experimental:** CIRA framing, SOL, KVM, IDER, real AMT firmware variants,
  and hardware input. Several protocols pass fake-device or unit tests but
  require validation against the target firmware.
- **Relay-only gap:** the IDER UI path prefers or requires the relay; direct
  IDER in the Flutter UI is not implemented.
- **Not implemented:** the MeshCommander script runner, event/alarm views,
  inventory/configuration editors, provisioning, bulk operations, backup/
  restore, crash reporting, and accessibility/internationalization work.
- **Release gap:** Android release builds currently use the debug signing
  key, iOS and desktop signing/notarization are not production-ready, and
  GitHub Actions dependencies are pinned by mutable tags rather than immutable
  commit SHAs.

## Tests

```bash
flutter test                          # widget tests
cd rust-core && cargo test            # unit tests (protocol parsing, crypto, etc.)
cd relay-server && cargo build        # compile check
```

Lint gates: `rust-core` denies `clippy::all` and `clippy::pedantic`;
`flutter analyze` must be clean.

Widget tests exercise the settings screen with a fake storage provider.
Verify the system keychain and network paths separately on each target platform.

## CI/CD

GitHub Actions workflows automatically build all platforms (macOS, Linux, Windows, Android, iOS) and create releases for tagged versions. See [.github/workflows/README.md](.github/workflows/README.md) for details.

To create a release:
```bash
git tag v1.0.0
git push origin v1.0.0
```

## Known gaps

- KVM video rendering: the Flutter UI receives raw frames over WebSocket and
  decodes H.264 through the Rust core (openh264) when the native library is
  loaded; without it, only frame statistics are shown. Keyboard/mouse input
  event framing is provisional until verified against real hardware.
- The relay bridges KVM/SOL over the binary CIRA protocol on the device's
  TLS redirection port 16995. Unpinned devices are rejected; pinned devices
  use strict fingerprint enforcement.
- WebSocket relay credentials are currently carried in the `token` query
  parameter. This should be replaced by a short-lived, one-use session ticket
  or header-based authenticated upgrade before exposing the relay outside a
  trusted management network.
- Relay session IDs are UUIDs and have no separate expiration or replay
  lifecycle. Add expiry, one-time attachment, ownership, and close/cleanup
  semantics before production use.
- The relay, app, Rust core, and CI need integration, key-rotation, backup,
  rate-limit, request-size-limit, release-signing, and hardware-validation
  tests described in the roadmap.