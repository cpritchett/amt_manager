# MeshCommander Replacement Roadmap

This list consolidates the work required to turn the current prototype into a
stable, feature-complete cross-platform AMT manager.

## Completed

- [x] Build a Rust WS-MAN, discovery, CIRA, KVM, SOL, and IDER core.
- [x] Build a Flutter UI for device discovery, credentials, power, KVM, SOL,
  IDER, certificates, and settings.
- [x] Add desktop FFI and the mobile relay-server architecture.
- [x] Encrypt AMT passwords and certificate fields with AES-256-GCM.
- [x] Store AMT master keys in platform secure storage/keychains.
- [x] Require `RELAY_AUTH_TOKEN` before the relay starts.
- [x] Reject plain HTTP and WebSocket relay URLs.
- [x] Migrate the legacy relay bearer token into secure storage.
- [x] Add relay authentication middleware and live 401/200 checks.
- [x] Add direct-device certificate-pin preflight checks.
- [x] Fail closed for unpinned direct WS-MAN, relay WS-MAN, and CIRA sessions.
- [x] Disable plaintext CIRA fallback for KVM and SOL.
- [ ] Pin third-party CI actions and native dependencies to immutable reviewed
  revisions (the current workflow uses mutable action tags and an unversioned
  Rust toolchain/tool package).
- [x] Run strict Rust linting and pass the Rust core test suite.
- [x] Pass Flutter analysis and widget/unit tests.
- [x] Build a macOS release application.
- [x] Build and run the relay-server release binary.

## P0 - Required before production use

### Real AMT hardware validation

- [ ] Test SSDP and RMCP discovery on isolated AMT networks.
- [ ] Test WS-MAN Digest authentication with MD5, SHA-256, and opaque/nonce
  variants.
- [ ] Test power operations: On, ForceOff, GracefulShutdown, ForceRestart,
  Sleep, Hibernate, and NMI.
- [ ] Test SOL against firmware from multiple generations.
- [ ] Test KVM video rendering and keyboard/mouse input against real hardware.
- [ ] Test IDER attachment and detachment with local and remote ISO sources.
- [ ] Test AMT certificate pinning and pin-mismatch recovery.
- [ ] Test behavior on AMT HTTP and HTTPS ports.
- [ ] Document firmware and AMT feature requirements.

### Security

- [ ] Add relay request-size limits and rate limiting.
- [ ] Remove relay bearer tokens from WebSocket query strings; use short-lived,
  expiring, one-use session tickets or an authenticated upgrade mechanism.
- [ ] Add session expiration, ownership checks, replay protection, and
  KVM/SOL WebSocket session cleanup.
- [ ] Configure a production Android release keystore and signing workflow.
- [ ] Replace mutable CI action tags with immutable commit SHAs.
- [ ] Pin Rust/Flutter/FRB/native tool versions and publish the exact build
  environment.
- [ ] Rotate or migrate the legacy AES-GCM certificate fallback after a
  documented migration period.
- [ ] Add key rotation and master-key recovery procedures.
- [ ] Protect relay session IDs and verify that WebSockets cannot access
  another device session.
- [ ] Add replay protection and audit logging for destructive operations.
- [ ] Add secrets scanning and dependency vulnerability scanning to CI.
- [ ] Pin or verify third-party GitHub Actions and native dependencies.
- [ ] Threat-model CIRA, KVM, SOL, IDER, relay, and local credential storage.
- [ ] Document a supported deployment architecture and least-privilege
  configuration.

### Relay-server integration

- [ ] Add endpoint integration tests for discovery, devices, credentials,
  WS-MAN, power, KVM, SOL, and IDER.
- [ ] Add tests for missing, wrong, and valid relay tokens.
- [ ] Test relay WebSocket authentication and session lifecycle.
- [ ] Test relay credential encryption, key persistence, and key rotation.
- [ ] Test CA-issued and self-signed relay certificates.
- [ ] Test relay startup on loopback and explicit network interfaces.
- [ ] Add graceful shutdown and persisted-state recovery tests.

## P1 - Cross-platform and release readiness

### Platform builds

- [ ] Build and test Android APK and App Bundle.
- [ ] Build and test iOS for real devices and supported simulators.
- [ ] Build and test Windows desktop and native FFI library.
- [ ] Build and test Linux desktop and native FFI library.
- [ ] Remove the remaining macOS CocoaPods integration.
- [ ] Verify secure storage and database locations on every platform.
- [ ] Test release native-library loading and fallback behavior.

### Flutter and Rust integration

- [ ] Add secure-storage migration tests for relay tokens.
- [ ] Add certificate-pin mismatch tests for WS-MAN and redirection.
- [ ] Test settings persistence and database initialization on all platforms.
- [ ] Add error and retry handling for offline devices and relay failures.
- [ ] Add CIRA fake-device integration tests for KVM and SOL parsing.
- [ ] Remove generated build artifacts from source-control recommendations.

### Packaging and release

- [ ] Initialize or restore a complete Git repository with branch and tag
  rules.
- [ ] Add macOS code signing and notarization.
- [ ] Add Windows signing and installer generation.
- [ ] Add Linux packages or a documented portable release.
- [ ] Add Android signing and Play/App Store metadata.
- [ ] Add iOS signing and App Store metadata.
- [ ] Produce checksums and signed release manifests.
- [ ] Add immutable release and artifact retention policies.

## P2 - MeshCommander feature parity

### KVM session controls

Keep each control hidden until it works on the current platform and connection
path. Test direct and relay sessions separately.

- [ ] **Mouse** — The Keyboard toggle currently forwards both keyboard and
  pointer input. Give the mouse its own toggle so an operator can move and
  click without forwarding keystrokes. Start in view-only mode and release
  held buttons when control ends.
- [ ] **Power** — Reuse the device page’s power menu and confirmation inside
  KVM. Show the connected machine’s name and address. Cancelling must leave
  the session untouched. Explain a dropped connection after a restart.
- [ ] **Fullscreen** — Expand the remote display, keep pointer coordinates
  aligned with the video and provide a visible way back to the window.
- [ ] **Reconnect** — Replace the old Reset Session action, which only stopped
  the stream. Close the old session before reconnecting to the same device.
  Return to view-only mode and offer a retry if reconnecting fails.

#### Ideas to evaluate

- [ ] **Share Screen** — Explore letting a second operator watch the remote
  console. Require an explicit invitation, show who is watching and let the
  operator revoke access. Keep the viewer read-only and end sharing when the
  session closes.
- [ ] **File Transfer** — Determine whether the goal is to mount installation
  media or copy files into a running OS. For media, explore a shortcut to the
  existing IDER flow. For file copies, identify a supported transport and
  permissions model before promising uploads or downloads.

### Scripting

- [ ] Inventory the MeshCommander script model and supported commands.
- [ ] Add a sandboxed script parser or explicitly adopt a documented scripting
  engine.
- [ ] Implement script execution, variables, waits, conditions, and error
  handling.
- [ ] Add script storage, import/export, and permission controls.
- [ ] Add script execution logs and cancellation.
- [ ] Add tests using representative MeshCommander scripts.

### Advanced administration

- [ ] Add AMT event-log viewing and filtering.
- [ ] Add firmware and hardware inventory views.
- [ ] Add network and DNS configuration management.
- [ ] Add AMT user-account management.
- [ ] Add TLS certificate and trusted-root management.
- [ ] Add boot configuration and remote boot selection.
- [ ] Add Intel AMT setup/provisioning flows.
- [ ] Add policy, audit, and alarm configuration where supported.
- [ ] Add bulk discovery and bulk-device operations.

### Usability

- [ ] Add consistent loading, offline, permission, and destructive-action states.
- [ ] Add confirmed cancel/remove actions and session timeouts.
- [ ] Add search and filtering for large device lists.
- [ ] Add accessibility and keyboard-navigation checks.
- [ ] Add localized UI text and an internationalization process.
- [ ] Publish a feature-support matrix for each firmware and platform.

## P3 - Operations and ongoing quality

- [ ] Add crash reporting with explicit opt-in and credential-safe redaction.
- [ ] Add privacy and telemetry documentation.
- [ ] Add upgrade, backup, restore, and uninstall procedures.
- [ ] Add troubleshooting diagnostics and support bundles.
- [ ] Add architecture and threat-model documentation.
- [ ] Add contribution and release documentation.
- [ ] Schedule regular dependency updates and security reviews.
