# Roadmap

[Issue #27](https://github.com/nlistgarten/amt_manager/issues/27) tracks the remaining work and the decisions that need a maintainer. For current capabilities and test coverage, see the [feature support matrix](support.md).

## Tests on physical devices

- [Remote KVM](https://github.com/nlistgarten/amt_manager/issues/9). Test the first picture, local consent, wake behavior, keyboard, pointer and reconnects. Compare direct and relay connections on the same machine. Screen sharing and file transfer remain deferred.
- [Device administration](https://github.com/nlistgarten/amt_manager/issues/23). The [offline demo](demo.md#try-the-recovery-options) covers boot changes, recovery, consent and alarms. Before enabling changes on real devices, test permissions, interrupted requests and recovery on one authorized machine. Read the settings again after each change.

Use the [firmware test sheet](firmware-qualification.md) to report the client, connection method and firmware version. The [group checks](homelab.md#check-a-group) for live devices are read-only.

## Installation and distribution

The [upgrade tests](qualification.md#test-upgrades-across-revisions) cover Windows and Linux packages and encrypted profiles on an Android emulator and an iOS simulator. Both mobile builds use database schema 1.

| Open issue | What remains |
| --- | --- |
| [Clean installs and upgrades](https://github.com/nlistgarten/amt_manager/issues/18) | Test fresh user accounts, locked credential stores and upgrades on physical devices. |
| [Mobile distribution](https://github.com/nlistgarten/amt_manager/issues/19) | Choose distribution channels and app identifiers. Test signed upgrades with the project owner’s credentials. |
| [Desktop releases](https://github.com/nlistgarten/amt_manager/issues/20) | Test signed installers and notarized downloads. Follow the [release guide](releases.md) to verify a published manifest and the files it covers. |
| [Repository protections](https://github.com/nlistgarten/amt_manager/issues/41) | The repository owner can enable security features and protect the main branch and release tags. |

## Desktop sessions

The [first version of desktop tabs](https://github.com/nlistgarten/amt_manager/issues/106#issuecomment-8243342649) will keep each session connected when you switch devices. [Side-by-side consoles can wait](https://github.com/nlistgarten/amt_manager/issues/106#issuecomment-8248779200).
