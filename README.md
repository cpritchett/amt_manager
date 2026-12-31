<p align="center"><img src="docs/images/mark.svg" width="78" alt=""></p>
<h1 align="center">AMT Manager</h1>
<p align="center">Find machines on your network, inspect their hardware and open a remote console.</p>
<p align="center">
  <a href="https://nlistgarten.github.io/amt_manager/">Handbook</a> &nbsp;·&nbsp;
  <a href="https://nlistgarten.github.io/amt_manager/demo.html">Offline demo</a> &nbsp;·&nbsp;
  <a href="https://nlistgarten.github.io/amt_manager/homelab.html">First device</a> &nbsp;·&nbsp;
  <a href="https://nlistgarten.github.io/amt_manager/relay.html">Relay setup</a> &nbsp;·&nbsp;
  <a href="https://nlistgarten.github.io/amt_manager/roadmap.html">Roadmap</a>
</p>

![Offline demo with six devices, management profiles, KVM availability and group checks](docs/images/inventory.png)

Intel® Active Management Technology (AMT) runs in a PC’s firmware. It can help you reach a home server even when the operating system won’t start. Some Intel vPro® PCs have AMT. Others have Standard Manageability, which lacks remote keyboard, video and mouse (KVM) access. [Find out what your machine supports](https://nlistgarten.github.io/amt_manager/#how-amt-fits-into-vpro).

## Try it without a device

Install [Flutter, Rust and the tools for your platform](https://nlistgarten.github.io/amt_manager/build.html). From the repository root on macOS, run

```sh
flutter pub get --enforce-lockfile
flutter run -d macos -t lib/demo.dart
```

Open **Atlas → KVM → Start KVM**. Enable **Keyboard** and **Mouse**. Write a line in Notes, then open Terminal and enter `cat notes.txt`. The [simulated desktop](https://nlistgarten.github.io/amt_manager/demo.html) runs in memory.

Back in **Devices**, choose **Check devices → Hardware & events → Select all → Check selected**. Two sample machines are offline. You can retry those two without querying the other four.

## Building

Follow the [platform build guide](https://nlistgarten.github.io/amt_manager/build.html) to run the full app. On macOS, use `flutter run -d macos -t lib/main.dart`. The app loads saved devices first. [Add a device](https://nlistgarten.github.io/amt_manager/homelab.html) or choose **Scan network** and review the scope before you start a scan.

<a id="feature-support-matrix"></a>

## Feature support

Save filtered views, read hardware and event logs, and connect directly or through an HTTPS relay. Remote consoles, virtual media and power changes still need tests on physical machines. Boot changes, the device lab and script previews run only in the offline demo.

[Feature support matrix](https://nlistgarten.github.io/amt_manager/support.html) · [Hardware test sheet](https://nlistgarten.github.io/amt_manager/firmware-qualification.html) · [Contribute](CONTRIBUTING.md) · [Releases](https://nlistgarten.github.io/amt_manager/releases.html)

---

AMT Manager is an independent project. Intel does not sponsor or endorse it. Intel and Intel vPro are trademarks of Intel Corporation or its subsidiaries. All other trademarks belong to their respective owners.
