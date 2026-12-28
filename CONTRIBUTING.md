# Contributing to AMT Manager

Small fixes, reproductions and hardware test reports are welcome. Check
[open issues](https://github.com/nlistgarten/amt_manager/issues) and the
[roadmap](ROADMAP.md) first. For a protocol change, describe the firmware
and connection path you want to support.

## Report a problem

Include the commit, OS, AMT firmware if known, direct or relay mode,
steps, expected result and what happened. Use fictional hostnames and
documentation addresses such as `192.0.2.10`. Remove tokens, credentials,
cookies, tickets, private keys, device identifiers and personal data from
logs and screenshots. Keep sensitive security reports out of public issues.
Use private vulnerability reporting if enabled, or ask the maintainer for
a private channel without posting the details.

## Make a change

1. Fork the repository and branch from the latest upstream `main`.
2. Follow the [build instructions](README.md#building). Keep changes focused.
   Edit the Rust API in `rust-core/src/api/mod.rs` and regenerate both sides of
   the bridge when it changes. Avoid hand edits to generated files.
3. Add a regression test and run the relevant checks below. Test only on
   devices and networks you have permission to manage. Coordinate any power,
   console or boot media tests with the operator first.
4. Open a pull request against `nlistgarten/amt_manager:main`. Describe the
   user-visible change and how to reproduce it. Include before and after
   screenshots for UI changes. List checks that passed, failed or could
   not run. Distinguish local fixtures, simulators and physical devices.

Run these commands from the project root for the components you touched.

```sh
flutter pub get
flutter analyze
flutter test

cargo test --locked --manifest-path rust-core/Cargo.toml
cargo clippy --locked --manifest-path rust-core/Cargo.toml --all-targets -- -D warnings

cargo test --locked --manifest-path relay-server/Cargo.toml
cargo build --locked --manifest-path relay-server/Cargo.toml
```

## Responsible use of AI

You are responsible for the changes you submit. If an AI tool helped write
code, tests or documentation, briefly describe its role in the PR and how
you checked the result. There is no need to share a chat transcript.

- Use synthetic inputs. Keep keys, relay data directories, device databases,
  packet captures and private network details out of prompts and tool logs.
- Review every change. Verify API names, protocol details and dependencies
  against source or documentation. Preserve third-party notices and only
  submit material you have permission to contribute.
- Review changes to certificate checks, credential storage and power commands
  especially carefully. Include failure cases. Never weaken verification
  to make a test pass.
- Report only checks that actually ran. If you cannot explain or validate a
  generated change, leave it out or ask for help with a small example.
