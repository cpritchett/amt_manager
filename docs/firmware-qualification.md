# Firmware qualification test sheet

Use this sheet to contribute one result at a time to [#16](https://github.com/nlistgarten/amt_manager/issues/16). The [README support matrix](https://github.com/nlistgarten/amt_manager/blob/main/README.md#feature-support-matrix) and the [installation and hardware results](qualification.md) summarize what is known. An empty cell never means supported.

Start with one read-only baseline on a machine and network you administer. Keep console, media and power tests in a separate session with explicit permission. No physical firmware is hardware-verified yet. Simulated evidence from [amtsim and loopback peers](simulator.md) is not a hardware result.

## Status vocabulary

Use these terms exactly. Do not mark a result hardware-verified without a hardware pass record containing every field below.

| Status | Meaning |
| --- | --- |
| Untested | No authorized observation has been recorded. A timeout, missing credentials, insufficient privilege or missing consent does not establish lack of support. |
| Simulated | Observed against amtsim, synthetic WS-MAN/TLS peers or the offline demo. This makes no claim about physical firmware. |
| Unsupported | The controller explicitly reported the feature absent or refused the request. Record the response; leave unsupported settings unchanged. |
| Hardware pass | Observed working on an authorized physical controller, with the record fields and independent verification below. |
| Hardware failure | Observed failing on an authorized physical controller, including the effect and any recovery. |

Keep simulator evidence linked separately from [#5](https://github.com/nlistgarten/amt_manager/issues/5) and the [simulator guide](simulator.md). Track KVM hardware results in [#9](https://github.com/nlistgarten/amt_manager/issues/9) and link them; do not duplicate the KVM checklist here.

## Before testing

- Use an isolated, authorized test network and a machine you have permission to manage. Coordinate console and power tests with its operator. Use expendable hardware with a local recovery path for disruptive tests.
- Record the commit, OS, architecture, install method, management profile, generation, firmware, provisioning mode and connection path. Use fictional addresses such as `192.0.2.10` and `nuc01.example.invalid`.
- Remove credentials, tokens, cookies, tickets, private keys, pins, fingerprints, serial numbers, device identifiers, raw traffic, packet captures and console contents before posting. Never enable plaintext HTTP or weaken certificate checks for a test.
- Preserve recovery options and backups before changing anything. Stop after an ambiguous result and check the machine independently before another action.

## Record one result

Copy this record into [#16](https://github.com/nlistgarten/amt_manager/issues/16) for firmware and connection checks, or into [#9](https://github.com/nlistgarten/amt_manager/issues/9) for KVM. Keep one check per report so another owner can reproduce it.

```text
Date (UTC):
Client build, version, commit, OS and architecture:
Install method and app source (local build, package or simulator):
Relay version, if used:
Management profile (Intel AMT or Standard Manageability):
AMT generation and firmware reported:
Provisioning mode (for example CCM or ACM), TLS or HTTP, redirection state:
Required features, privileges and consent:
Connection path (direct or relay), transport, port and how the pin was checked:
Check ID from the tables below:
Prerequisites and starting state:
Expected outcome:
Observed outcome and state:
How the outcome was verified independently:
Recovery performed or reason skipped:
Redacted evidence link, if any:
```

## Read-only baseline

Run these first. They do not change power, boot media or configuration. Record the result for direct and relay paths separately.

| ID | Check | Expected outcome to confirm | Record |
| --- | --- | --- | --- |
| R1 | Add a fictional manual device by IP address or hostname with TLS enabled on port 16993. Restart the app and rescan. | The entry persists across scans and restarts. A later discovered entry for the same host shares credentials and the certificate pin instead of creating a duplicate. | Manual address/port, TLS setting, persistence after restart and duplicate handling. |
| R2 | Review SSDP/RMCP discovery on an authorized, isolated range. Try an explicit range and automatic local discovery separately, directly and through the relay. | Only authorized targets respond. Record whether RMCP UDP 623 and SSDP multicast to 239.255.255.250:1900 were observed. A range alone does not confine multicast; restrict egress or add hosts manually. | Scan mode, scope, selected path and whether multicast or out-of-range replies appeared. Do not publish network captures. |
| R3 | Compare HTTP 16992 and HTTPS 16993 behavior under the trust policy. | HTTPS with an independently verified pin works. An unapproved or changed pin is refused and cannot be bypassed. Record how plaintext HTTP is handled and any refusal message. Leave 16992 blocked unless deliberately enabled in an isolated lab. | Transport, port, pin state, refusal message and recovery. Remove fingerprints and addresses. |
| R4 | Read identity, management profile, firmware, KVM state and serial/media capability. Refresh capabilities after any firmware change. | Intel AMT or Standard Manageability is shown when reported. Standard Manageability has no remote KVM. A disabled service differs from an absent feature and from an unreadable setting. Profile unknown does not disable power. | Profile, firmware, each service state and whether the result was reported, unsupported or unreadable. |
| R5 | Open Hardware & events and refresh a read-only snapshot. | Firmware, BIOS, CPU, memory, boot flags and up to one window of events show as reported. Not reported, unsupported and read failed stay distinct. No write is sent. | Which fields were reported, absent or failed, without serial numbers or log contents. |
| R6 | Authenticate with WS-MAN Digest where the device offers MD5, MD5-sess or SHA-256. | The negotiated algorithm is accepted for Get, Enumerate, Pull and the requested read. Record the algorithm actually negotiated and any refusal. | Challenge algorithm, qop, whether authentication succeeded and the operation tested. Do not publish headers or credentials. |
| R7 | Exercise challenge variation: qop auth and legacy responses, nonce refresh, stale nonce and opaque fields where the controller sends them. | The request succeeds or is refreshed as required. A stale nonce does not turn into an unauthenticated write or an automatic retry. | Offered qop, nonce/opaque behavior and result. Redact the challenge values. |
| R8 | Complete certificate trust-on-first-use after comparing the SHA-256 fingerprint independently. Then test a mismatched or changed certificate, unpin and recovery. | The verified pin is required. A mismatch is refused and stays blocked until independently verified and approved. Unpin requires confirmation and the relay pin remains separate from the device pin. | How the fingerprint was verified independently, refusal behavior, recovery and whether the pin changed. |
| R9 | Where supported, check certificate enrollment, renewal or replacement and recovery. | Enrollment or renewal leaves a usable trusted connection; an unexpected identity is refused until verified. Leave unsupported cases unchanged. | Profile, provisioning mode, enrollment result and recovery. Never publish keys, certificates, identities or fingerprints. |

## Console and media checks

Schedule these with the operator. Starting a console session can be visible on the host. Confirm whether each service is enabled and whether the management profile supports it before testing.

| ID | Check | Expected outcome to confirm | Record |
| --- | --- | --- | --- |
| S1 | Open Serial over LAN, interact with the console, detach and reconnect after a dropped connection. Repeat directly and through the relay. | The session uses the baud rate configured on the device. Reconnect shows the current prompt and does not replay earlier input. Disconnect cleans up the session. Test across the firmware generations you have access to. | Firmware, path, baud, attach/detach behavior, drop/reconnect and cleanup. Remove console output. |
| S2 | Attach a local ISO image through IDER from the desktop native path. Verify the target firmware and guest actually see the media, then detach it. | The target sees the image as removable media and no longer sees it after detach. The image path is reachable by the system handling the request. | Image type, how visibility was checked independently, detach result and recovery. |
| S3 | Attach a local ISO image through IDER using the relay path, then detach it. | The relay-side media location is reachable and approved read-only. The target sees the media and releases it after detach; no attachment or session remains. | Path, where the image was served, independent media check and cleanup. |
| S4 | Attach a remote ISO URL through IDER from the desktop native path, then detach it. | The controller can fetch the approved read-only image. The target sees the media and releases it after detach. Record any refusal or timeout without retrying blindly. | URL type only, fetch result, target visibility and detach result. |
| S5 | Attach a remote ISO URL through IDER using the relay path, then detach it. | The same visibility and release checks pass through the relay, and the relay does not retain the session after detach or disconnect. | Relay version, visibility, detach/cleanup and any limitation. |
| S6 | Repeat detach and cleanup on every path above with a fresh attach. | Detach stops the media family and ends the IDER session. The target no longer sees the media and a fresh attach succeeds. | Starting state, detach result and whether a fresh attach worked. |

## Disruptive power tests

Use only expendable hardware with explicit permission and a local recovery path. Test each command separately and verify the machine's state independently. A response acknowledging a request does not prove the transition occurred. Leave unsafe or unavailable cases untested.

The current desktop UI exposes **Power on**, **Shut down** (GracefulShutdown), **Force restart** and **Force off**. Sleep, Hibernate and NMI are accepted by the native and relay power service but have no UI control in this build; record the client and interface used if you verify them through a supported path.

| ID | Command | Expected outcome to confirm | Record |
| --- | --- | --- | --- |
| P1 | On | Starting from the documented off state, the machine starts and reports the new state. | Target confirmation, cancellation, starting state, independent state check and recovery. |
| P2 | GracefulShutdown | The operating system shuts down when it can. Running services stop; cancellation leaves the machine unchanged. | Prompt/OS response, observed state, independent check and recovery. |
| P3 | ForceRestart | The machine restarts immediately; unsaved work may be lost. Confirm the action names the target and defaults to cancel. | Starting state, expected data loss warning, independent restart check and journal/outcome. |
| P4 | ForceOff | Power is removed immediately; unsaved work may be lost. Confirm the target and cancellation behavior. | Starting state, observed state, independent check and recovery. |
| P5 | Sleep | Where firmware and OS support it, the machine enters sleep and can be recovered locally. Otherwise mark unsupported or untested. | Support reported, state before/after, independent check and recovery. |
| P6 | Hibernate | Where firmware and OS support it, the machine hibernates and recovers. Otherwise mark unsupported or untested. | Support reported, state before/after, independent check and recovery. |
| P7 | NMI | Where supported and safe on this hardware, the observed effect matches expectation. Leave untested when it could hang or damage the machine. | Support reported, effect, independent check and recovery. |

For every power test, check that a missing reply becomes **unknown**, not success, and that a repeated request is checked before another write. Record the observed state and any recovery step. Leave Sleep, Hibernate and NMI untested where support or recovery is unclear.

## Publish a result and update the summary

1. Paste one completed record into [#16](https://github.com/nlistgarten/amt_manager/issues/16) or [#9](https://github.com/nlistgarten/amt_manager/issues/9). State whether the result is untested, simulated, unsupported, hardware pass or hardware failure.
2. Link KVM hardware results from [#9](https://github.com/nlistgarten/amt_manager/issues/9) and simulator evidence from [#5](https://github.com/nlistgarten/amt_manager/issues/5) separately. Do not combine them into a hardware claim.
3. List supported combinations, firmware prerequisites and limitations only from completed hardware pass records. Record explicit unsupported combinations with the refusal observed; never leave an unsupported case implied by an empty cell.
4. Record prerequisites with each combination: management profile, generation and firmware, provisioning mode, TLS/HTTP, redirection state, required privileges, consent behavior, direct or relay path, and any media or console requirement. Consent prompts, timeouts and insufficient privileges remain untested or failures to read, not unsupported features.
