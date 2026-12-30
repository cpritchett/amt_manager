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

## Check relay certificate renewal

From the repository root on macOS or Linux, run the relay tests above to check the generated leaf, CA intermediate chain, restart and overload handling. Then test the app against a real, disposable HTTPS listener.

```sh
cargo build --locked --manifest-path relay-server/Cargo.toml
AMT_TEST_RELAY="$PWD/relay-server/target/debug/amt_manager-relay" \
  flutter test test/relay_identity_test.dart
```

The fixture creates temporary identities on loopback, refuses an unconfirmed leaf, restarts, replaces the certificate and requires explicit reapproval. It does not read your relay settings.

## Exercise credential recovery

Run these checks in a disposable checkout with synthetic records. The Flutter suite uses a mock secure store with real SQLite. The native tests supply keys in memory. Relay tests use temporary directories and local peers.

```sh
flutter test test/credential_recovery_test.dart
cargo test --locked --manifest-path rust-core/Cargo.toml db::secrets
cargo test --locked --manifest-path relay-server/Cargo.toml rotation_rehearsal
cargo test --locked --manifest-path relay-server/Cargo.toml --test process
```

Check that rollback and repeated migration pass. The Unix process test checks startup and failure logs for fixture values. The committed PEM is a disposable public certificate. No private key is needed. See [credential recovery](credential-recovery.md) for the restore procedure.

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

## Check overlapping pull requests

Use Git 2.43 or newer, Python 3.10+ and a full clone with the relevant objects. Fetch the PR heads you want to review. This example uses two local names and assumes `upstream` points to `nlistgarten/amt_manager`.

```sh
git fetch upstream main
git fetch upstream pull/31/head:refs/review/31 pull/34/head:refs/review/34
python3 scripts/check-integration.py upstream/main refs/review/31 refs/review/34
```

The first revision is the base. Every remaining revision is a candidate. The checker prints the exact commits, tests each pair (including the base) and lists conflicting paths. When the pairs are clean it projects the complete set in the supplied order and in reverse. It uses temporary Git objects, leaves your index and checkout alone, and runs no builds or network requests. Use a trusted local Git configuration. The pair count grows quadratically, so group related changes for routine review.

| Exit | Meaning |
| --- | --- |
| 0 | Both orders produced the same source tree. |
| 1 | A conflict or an order-dependent tree needs review. |
| 2 | Missing, duplicate or invalid inputs, or a Git error. |

Choose one implementation when two PRs address the same issue. If a PR depends on another, retain the shared commits so Git can see the common history. After resolving overlaps in a disposable checkout, review both sides and test the resulting code.

- For Rust dependency conflicts, preserve the selected versions and feature flags. Reconcile **both** Cargo lockfiles from the final manifests, inspect the dependency changes and run locked tests for both crates.
- Resolve native API changes in Rust first. Regenerate both sides of the Flutter bridge and check the diff before testing. A successful text merge can still change runtime behavior.
- For relay enrollment and credential changes, exercise the failure paths together. Check that identity changes stop the operation, saved pins survive, and retry still uses the approved transport.
- Record the commit IDs and test results in the PR. Recheck when a head changes. A matching tree does not establish runtime compatibility.

Run `python3 scripts/test-integration.py` for the isolated checker tests.

## Submit a change

Describe any AI assistance and how you verified the result. Read the [contribution and AI guidance](https://github.com/nlistgarten/amt_manager/blob/main/CONTRIBUTING.md). Report the platform, commit, connection path, expected behavior and actual result. Distinguish mock, simulator and hardware evidence. Use synthetic addresses and redact tokens, tickets, keys, credentials, host identifiers and private screenshots. Keep security-sensitive details out of public issues.
