# Test and contribute

Use an isolated checkout with the [build tools](build.md) installed. These checks use local fixtures. No AMT controller is required.

```sh
flutter pub get
flutter analyze
flutter test
cargo test --locked --manifest-path rust-core/Cargo.toml
cargo test --locked --manifest-path relay-server/Cargo.toml
cargo clippy --locked --manifest-path rust-core/Cargo.toml --all-targets -- -D warnings
cargo clippy --locked --manifest-path relay-server/Cargo.toml --all-targets -- -D warnings
```

## Choose a test

| Change | Evidence |
| --- | --- |
| Layout, keyboard or copy | [Interaction and accessibility checks](interaction-checks.md) and screenshots with synthetic hosts |
| Device identity or firmware parsing | [Read-only simulator](simulator.md) |
| Power recovery | `cargo test --locked --manifest-path relay-server/Cargo.toml power_delivery_and_audit` for both paths |
| TLS, serial or KVM | [Loopback peers](simulator.md#certificate-and-stream-regression-checks), then a coordinated hardware session |
| Published docs | [Local book build and link checks](publishing.md) |

The power fixture delays a reply, drops the body after receiving a write and counts device actions and audit rows. Widget tests cover cancellation, failed reads and explicit retries. OS keychains, firmware, real video and physical power changes need separate validation.

## Test capability detection

The normal Flutter suite uses synthetic profiles and a mock relay. To exercise the native bridge, start the [loopback simulator](simulator.md), build the [native library](build.md#desktop) and set `AMT_TEST_CORE` to its absolute path. Then run

```sh
flutter test test/amtsim_capability_test.dart
```

The pinned simulator reports KVM enabled but omits the Intel profile identifiers. Expect an unknown profile. This check reads configuration without opening a console or changing power.

## Submit a change

Describe any AI assistance and how you verified the result. Read the [contribution and AI guidance](https://github.com/nlistgarten/amt_manager/blob/main/CONTRIBUTING.md). Report the platform, commit, connection path, expected behavior and actual result. Distinguish mock, simulator and hardware evidence. Use synthetic addresses and redact tokens, tickets, keys, credentials, host identifiers and private screenshots. Keep security-sensitive details out of public issues.
