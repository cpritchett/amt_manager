<p align="center"><img src="docs/images/mark.svg" width="78" alt=""></p>
<h1 align="center">AMT Manager</h1>
<p align="center">Find Intel AMT machines, check their power state and open a remote console from your own network.</p>
<p align="center">
  <a href="docs/index.md"><strong>Handbook</strong></a> &nbsp;·&nbsp;
  <a href="docs/homelab.md">First device</a> &nbsp;·&nbsp;
  <a href="docs/relay.md">Relay setup</a> &nbsp;·&nbsp;
  <a href="docs/roadmap.md">Roadmap</a>
</p>

![AMT Manager inventory with six sample machines](docs/images/inventory.png)

**New to AMT?** Intel® Active Management Technology (AMT) lets you manage a PC remotely even when its operating system won’t start. It’s one feature of select Intel vPro® business PCs. [Learn how AMT fits into vPro and what to look for on your machine](docs/index.md#how-amt-fits-into-vpro).

## Try it without a device

From a checkout with [Flutter, Rust and the platform tools](docs/build.md) installed, run the offline demo on macOS.

```sh
flutter pub get
flutter run -d macos -t lib/demo.dart
```

Open **Atlas → KVM → Start KVM**. Turn on **Keyboard** and **Mouse**, type a note, then open Terminal and run `cat notes.txt`. The [simulated desktop](docs/demo.md) runs in memory. It never scans your network or sends a power command.

## Building

For real devices, [check your management network](docs/homelab.md) first. The regular app starts discovery on launch. Run `flutter run -d macos -t lib/main.dart` or see [other platforms](docs/build.md).

**Experimental** · Console input, virtual media and power changes still need [hardware validation](https://github.com/nlistgarten/amt_manager/issues/16). Check the [recovery guide](docs/power.md) before repeating a command.

[Run the simulator](docs/simulator.md) · [Test a change](docs/testing.md) · [Contribute](docs/testing.md#submit-a-change) · [Release process](docs/releases.md)

---

AMT Manager is an independent project. Intel does not sponsor or endorse it. Intel and Intel vPro are trademarks of Intel Corporation or its subsidiaries. All other trademarks belong to their respective owners.
