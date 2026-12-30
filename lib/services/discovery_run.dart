/// The operator can stop a run while the transport or secure storage opens.
/// A late callback from that run must never affect its replacement.
enum DiscoveryStage {
  preparing('Preparing to scan'),
  local('Scanning for AMT devices'),
  relay('Waiting for the relay'),
  inventory('Getting the device list from the relay'),
  saving('Updating the device list');

  const DiscoveryStage(this.label);
  final String label;
}

class DiscoveryRun {
  DiscoveryRun(this._onStage);

  final void Function(DiscoveryStage) _onStage;
  void Function()? _stop;
  bool _cancelled = false;
  bool get cancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final action = _stop;
    _stop = null;
    action?.call();
  }

  void attach(void Function() stop) {
    if (_cancelled) {
      stop();
    } else {
      _stop = stop;
    }
  }

  void detach() => _stop = null;

  void stage(DiscoveryStage stage) {
    check();
    _onStage(stage);
    check();
  }

  void check() {
    if (_cancelled) throw StateError('Discovery cancelled');
  }
}
