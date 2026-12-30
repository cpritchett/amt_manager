import '../models/capabilities.dart';
import '../models/device.dart';

enum NextBoot {
  network('Network (PXE)'),
  setup('BIOS setup');

  const NextBoot(this.label);
  final String label;
}

enum Outcome {
  queued('Queued'),
  staging('Applying…'),
  verified('Verified'),
  unknown('No reply'),
  unchanged('Unchanged'),
  cancelled('Cancelled'),
  consumed('Booted');

  const Outcome(this.label);
  final String label;
  bool get retryable => this == unchanged || this == cancelled;
}

/// Explicit fixture policy, not a claim about a firmware generation or SKU.
class SampleHost {
  SampleHost(this.device, this.profile, {this.training = false});
  final bool training;
  final AmtDevice device;
  final ManagementProfile profile;
  bool get needsConsent => device.id == 'Juniper';
  String get provisioning => switch (profile) {
        ManagementProfile.unknown => 'Not reported',
        _ when needsConsent => 'Client control · consent pending',
        _ => 'Admin control',
      };
  String? get blocked {
    if (profile == ManagementProfile.unknown) return 'Profile unknown';
    if (!device.isOnline) return 'Offline';
    if (profile == ManagementProfile.standard) return 'Boot change unsupported';
    if (needsConsent) return 'Consent required';
    if (!training && !{'Atlas', 'Nightingale'}.contains(device.id)) {
      return 'Unavailable in this demo';
    }
    return null;
  }
}

/// In-memory boot simulation. The simulation cannot dispatch a command.
class BootPlan {
  BootPlan(Iterable<SampleHost> selection, this.target)
      : hosts = List.unmodifiable(selection.where((h) => h.blocked == null)) {
    if (hosts.isEmpty ||
        hosts.map((h) => h.device.id).toSet().length != hosts.length) {
      throw ArgumentError('Select unique eligible machines');
    }
    for (final host in hosts) {
      _results[host] = Outcome.queued;
    }
  }
  final List<SampleHost> hosts;
  final NextBoot target;
  final _results = <SampleHost, Outcome>{};
  final _next = <SampleHost, NextBoot>{};
  final _attempts = <SampleHost, int>{};
  bool running = false;
  bool _cancelled = false;
  Outcome? result(SampleHost host) => _results[host];
  NextBoot? overrideFor(SampleHost host) => _next[host];
  int attempts(SampleHost host) => _attempts[host] ?? 0;
  List<SampleHost> get retry =>
      hosts.where((h) => _results[h]!.retryable).toList();

  Future<void> run(void Function() changed,
      {required Future<void> Function() wait}) async {
    if (running) return;
    final queue = hosts
        .where((h) => _results[h] == Outcome.queued || _results[h]!.retryable)
        .toList();
    running = true;
    _cancelled = false;
    try {
      for (final host in queue) {
        if (_cancelled) break;
        _results[host] = Outcome.staging;
        changed();
        await wait();
        if (_cancelled) break;
        _attempts[host] = attempts(host) + 1;
        if (host.device.id == 'Nightingale' && attempts(host) == 1) {
          // A lost reply must be reconciled before another attempt.
          // One fixture lost the reply after the change. The other lost it
          // before the change. Only read-back distinguishes the two.
          if (target == NextBoot.setup) _next[host] = target;
          _results[host] = Outcome.unknown;
        } else {
          _next[host] = target;
          _results[host] = Outcome.verified;
        }
      }
    } finally {
      running = false;
      changed();
    }
  }

  void cancel() {
    if (!running) return;
    _cancelled = true;
    _results.updateAll((host, value) =>
        value == Outcome.queued || value == Outcome.staging || value.retryable
            ? Outcome.cancelled
            : value);
  }

  void checkState() {
    if (running) return;
    for (final host in hosts.where((h) => result(h) == Outcome.unknown)) {
      _results[host] =
          _next[host] == target ? Outcome.verified : Outcome.unchanged;
    }
  }

  void restart() {
    if (running) return;
    for (final host in hosts.where((h) => result(h) == Outcome.verified)) {
      _next.remove(host);
      _results[host] = Outcome.consumed;
    }
  }
}
