# Roadmap

[Issue #27](https://github.com/nlistgarten/amt_manager/issues/27) tracks the open work and links each proposed change to its pull request. The sections below describe what remains to test or decide.

## Connections and device information

- [Direct console timeouts](https://github.com/nlistgarten/amt_manager/issues/110) and [relay video](https://github.com/nlistgarten/amt_manager/issues/108) cover stalled connections, the first picture, input and reconnects. A simulated peer can test the protocol. [KVM hardware testing](https://github.com/nlistgarten/amt_manager/issues/9) covers real firmware, consent prompts, wake behavior and performance.
- [Virtual media](https://github.com/nlistgarten/amt_manager/issues/109) must use the connection that mounted the ISO. [Device identity](https://github.com/nlistgarten/amt_manager/issues/111) keeps the firmware UUID, network address and saved device ID separate.
- [Hardware and events](inventory.md) are read-only. [Issue #105](https://github.com/nlistgarten/amt_manager/issues/105) covers the last reading during a refresh. The [desktop proposal](https://github.com/nlistgarten/amt_manager/issues/106#issuecomment-8243342649) asks whether switching tabs is enough or two consoles need to stay visible side by side.

Screen sharing and file transfer remain deferred. Before adding either, decide who can grant access, how to revoke it and whether mounting an ISO meets the file transfer need.

## Installation and releases

[Build checks](https://github.com/nlistgarten/amt_manager/issues/97) cover formatting, dependency licenses, withdrawn packages and release notes. The repository owner controls [branch and tag protections](https://github.com/nlistgarten/amt_manager/issues/41).

Before publishing, record [clean installation and upgrade results](https://github.com/nlistgarten/amt_manager/issues/18), choose [mobile distribution and signing](https://github.com/nlistgarten/amt_manager/issues/19) and test [desktop packages and signed manifests](https://github.com/nlistgarten/amt_manager/issues/20). Follow the [installation guide](qualification.md) and [release instructions](releases.md).

## Device administration

The [offline demo](demo.md) covers boot options, recovery and mixed results across a fleet. [Device configuration](https://github.com/nlistgarten/amt_manager/issues/23) and [multi-device actions](https://github.com/nlistgarten/amt_manager/issues/24) still need tests on authorized machines. Start with one device and confirm the result before expanding the scope. Record the firmware, client and connection path in the [hardware results](firmware-qualification.md).
