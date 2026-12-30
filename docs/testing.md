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

## Pull request checks

The [quality workflow](https://github.com/nlistgarten/amt_manager/blob/main/.github/workflows/quality.yml) runs on Ubuntu for PRs to `main`, pushes to `main`, manual runs and Tuesdays at 05:17 UTC. It checks workflow syntax, runs Flutter analysis, checks both Rust crates with Clippy, and runs the Rust core suite. It also runs the three tests that need a simulator or a live relay. The platform workflow runs the relay suite.

### Review screenshots and coverage

The Linux job opens the offline Atlas console at 1280 × 800 and 390 × 844. The reference images live in `tool/visual/goldens/`. When a screenshot fails, download **flutter-evidence** from the workflow run. Compare the actual and expected PNGs and inspect the differences before accepting any change. The artifact also includes the Flutter LCOV report and expires after 14 days.

Reproduce on Ubuntu 24.04 x64 with Flutter 3.50.4. Use the SDK fonts and the committed lockfile. Rendering can differ on other hosts. For an intentional change only, run the comparison with `--update-goldens`, inspect both images, then rerun without that flag. Commit only the approved PNGs with the UI change.

```sh
flutter pub get --enforce-lockfile
flutter test --no-pub tool/visual/console_test.dart
flutter test --no-pub --coverage
python3 scripts/flutter_coverage.py
```

The summary compares measured Dart lines in `lib/` against the Linux reference at `2fb9736` (2,872 of 4,063 lines, 70.69%). It excludes generated bridge files and counts each line once. Files missing from LCOV are outside the denominator. A drop greater than one percentage point is a warning. Inspect uncovered lines before updating the reference with a reviewed test run. Empty coverage fails the job.

Only successful quality runs on `main` after pushes or on the weekly schedule save public Pub packages and Cargo archives under a key derived from all three lockfiles. PRs only restore. Keep credentials, binaries, build outputs and signing material out of the cache. Bump the key prefix in `quality.yml` to discard a bad cache. Release packaging never consumes this cache.

### Activate dependency review

The owner must verify access to the dependency graph in repository security settings, then set the repository variable `DEPENDENCY_REVIEW_ENABLED` to `true` under **Settings → Secrets and variables → Actions → Variables**. Open a PR or push another revision to test it. Confirm **Review dependency changes** runs successfully before requiring it in a ruleset.

Without that setting the job is skipped. Once enabled, an unavailable API or a new high or critical advisory in a dependency GitHub recognizes fails the PR check. This includes development tools. Inspect the job summary and update the affected package or its parent. Keep full lockfile scans for vulnerabilities disclosed after a merge.

### Reproduce the loopback checks

On Linux or macOS, use the [documented simulator checkout](simulator.md) and leave port 26992 free. From the app root, set `AMTSIM_SRC` to that checkout and use Go 1.27.5, Rust 1.101.0 and Flutter 3.50.4 to match CI.

```sh
export CARGO_TARGET_DIR="$PWD/build/loopback"
flutter pub get --enforce-lockfile
cargo build --locked --manifest-path rust-core/Cargo.toml
cargo build --locked --manifest-path relay-server/Cargo.toml
go -C "$AMTSIM_SRC" build -mod=readonly -o "$CARGO_TARGET_DIR/amtsim" ./cmd/amtsim
bash scripts/check-loopback.sh "$CARGO_TARGET_DIR/amtsim"
```

The script starts a fresh simulator on loopback and stops it on exit. The Rust probe reads identity and power. Flutter loads the debug bridge, checks how the client handles missing profile data and exercises relay certificate replacement. Unknown profile and KVM resource messages are expected from the simulator. These checks cannot qualify physical AMT hardware.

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
