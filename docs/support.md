# Feature support matrix

The [offline demo](demo.md) uses fictional devices. The [loopback simulator](simulator.md) and other local test programs exchange messages with the app or relay. Neither proves that a specific machine supports a feature.

There are no recorded results from physical AMT controllers yet. When you test a real controller, record the firmware, connection method and outcome on the [hardware test sheet](firmware-qualification.md). See [installation results](qualification.md) for tests of the app and its storage on each platform.

## Finding and monitoring devices

| Feature | What the app does | Test evidence |
| --- | --- | --- |
| [Discovery](homelab.md#review-discovery) | Review the scope before a direct or relay scan. Scan only networks you administer. Local discovery uses RMCP on UDP 623 and SSDP multicast on `239.255.255.250:1900`. | Local tests cover the scan range, cancellation and duplicate results. Firmware responses need testing. |
| [Manual devices](homelab.md#add-and-verify-a-machine) | Add a machine by address. Saved entries survive scans. HTTPS uses port 16993 by default. Plain HTTP on 16992 requires explicit approval in an isolated lab. | Local tests cover saved identities. Physical devices remain untested. |
| [Profile and capabilities](console.md#why-a-control-is-disabled) | The app distinguishes Intel AMT from Standard Manageability. It reports unavailable controls separately from settings it cannot read. | Simulated profiles and device responses. |
| [Inventory and events](inventory.md) | Read hardware, firmware, boot settings and event logs. The last successful reading stays visible during a refresh. | Simulated reads through direct and relay connections. |
| [Group checks](homelab.md#check-a-group) | Check profiles and KVM availability or read inventory on up to 32 devices. Retry incomplete checks without repeating successful ones. | Sample fleets cover cancellation, partial results and retries. Group checks are read-only. |

## Access and control

| Feature | What the app does | Test evidence |
| --- | --- | --- |
| [WS-MAN authentication](simulator.md) | The client supports Digest authentication with MD5, MD5-sess and SHA-256. It handles `qop=auth`, legacy responses, nonce and opaque fields. | Local tests cover Get, Enumerate, Pull and power requests. Firmware compatibility remains untested. |
| [Certificate trust](homelab.md#add-and-verify-a-machine) | Approve a SHA-256 certificate fingerprint on first contact. A mismatch blocks access. The relay has a separate pin. | Simulated certificates and pin changes. Device certificate enrollment and recovery remain untested. |
| [Credentials](credential-recovery.md) | AES-256-GCM protects stored credential fields. The app uses the operating system’s secure store for keys. | Local storage and [upgrade tests](qualification.md#test-upgrades-across-revisions). |
| [Power](power.md) | The app records requests to turn on, shut down, force off or force a restart through `AMT_PowerService`. The core also accepts Sleep, Hibernate and NMI. These three commands have no controls in the app. | Simulated responses and lost replies. Use expendable hardware and get permission for disruptive tests. |
| [Serial over LAN](console.md#serial-and-virtual-media) | Use the configured baud rate and an enabled redirection listener. Reconnects never replay input. | Simulated sessions over direct and relay connections. |
| [Remote KVM](console.md) | Both paths use the Remote Framebuffer protocol (RFB). The relay sends complete desktop images to the app. KVM requires Intel AMT and enabled redirection. | Simulated video, keyboard, pointer and reconnects. [Physical KVM tests](https://github.com/nlistgarten/amt_manager/issues/9) remain open. |
| [Virtual media](console.md#serial-and-virtual-media) | Mount an ISO from a path or URL through the native core when available. Otherwise use the relay. Eject it through the same connection. | Simulated routing tests. Make sure the physical host sees and releases the media. |

## Offline demo only

- [Boot options](demo.md) let you try a one-time boot change on sample machines and inspect the result after a simulated restart.
- [Device lab](demo.md#try-the-recovery-options) simulates network changes, administrator access, certificates, local consent, policy and wake alarms.
- [Script preview](script-preview.md) accepts a limited set of instructions against sample data. The app cannot run MeshCommander scripts on live devices.

[Screen sharing and file transfer](roadmap.md) remain deferred.
