import 'dart:convert';
import 'dart:io';

import '../models/capabilities.dart';
import '../models/device.dart';
import 'boot_plan.dart';

/// Closed set of synthetic scenarios. There are no user-supplied destinations.
enum Change {
  move('Switch subnet',
      'Switching to the test subnet changes the IP address and DNS server. You’ll need to reconnect.'),
  reconnect(
      'Reconnect', 'Connect to the new IP address and check the DNS settings.'),
  restore('Restore network settings',
      'Use the recovery console to restore DHCP and the original DNS server.'),
  backup('Add recovery admin',
      'Create a second administrator account on the sample device.'),
  verify('Verify recovery login',
      'Sign in as the recovery admin in a separate session.'),
  retire('Disable original admin',
      'Only the recovery admin will be able to sign in.'),
  reinstate(
      'Enable original admin', 'Allow the original admin to sign in again.'),
  trust('Add trusted root',
      'Trust both root certificates on the sample device. This won’t change the app’s saved fingerprints.'),
  renew('Replace certificate',
      'Verify the new device certificate against the new root.'),
  revert('Restore original chain',
      'Restore the original device certificate before removing the new root.'),
  consent('Grant local consent',
      'Simulate approval at the console for this session only.'),
  provision('Apply lab policy', 'Enable auditing on this sample device.'),
  schedule('Schedule wake',
      'Wake the sample device once at 07:00 on the demo clock.'),
  cancelAlarm('Cancel wake', 'Remove the scheduled wake before it fires.'),
  advance('Advance to 07:00',
      'Move the demo clock to the scheduled time and check that the alarm fires once.'),
  undo('Remove lab policy', 'Restore the previous audit policy.');

  const Change(this.label, this.effect);
  final String label;
  final String effect;
}

enum Scenario {
  normal('Normal'),
  denied('Access denied'),
  before('Disconnect before change'),
  after('Disconnect after change');

  const Scenario(this.label);
  final String label;
}

class LabDevice {
  LabDevice(this.host);
  final SampleHost host;
  Scenario next = Scenario.normal;
  Change? _unconfirmed;
  bool _applied = false;
  Change? get unconfirmed => _unconfirmed;
  bool _scheduled = false;
  bool _fired = false;
  String get alarm => _scheduled
      ? 'Wake set for 07:00'
      : _fired
          ? 'Woke at 07:00'
          : 'No wake scheduled';
  bool get hasPolicy => _policy;
  bool _moved = false,
      _pending = false,
      _backup = false,
      _verified = false,
      _retired = false,
      _root = false,
      _renewed = false,
      _consent = false,
      _policy = false;
  String? get excluded => host.needsConsent &&
          host.device.isOnline &&
          host.profile == ManagementProfile.amt
      ? null
      : host.blocked;
  bool get needsConsent => host.needsConsent && !_consent;
  bool get pending => _pending;
  String get address => _moved
      ? '198.51.100.${switch (host.device.id) {
          'Atlas' => 10,
          'Juniper' => 37,
          _ => 20
        }}'
      : host.device.ipAddress;
  String get dns => _moved ? '198.51.100.53' : '192.0.2.53';
  String get admins => _retired
      ? 'Only the recovery admin is active'
      : !_backup
          ? 'One administrator'
          : _verified
              ? 'Recovery login verified'
              : 'Recovery login not yet verified';
  String get chain => _renewed
      ? 'New certificate verified'
      : _root
          ? 'Both roots trusted'
          : 'Original chain';
  String get policy => needsConsent
      ? 'Awaiting consent'
      : _policy
          ? 'Audit policy applied'
          : 'No lab policy applied';
  String? reason(Change action) {
    if (excluded != null) return excluded;
    if (_unconfirmed != null) return 'Check settings first';
    if (needsConsent) {
      return action == Change.consent ? null : 'Grant local consent first';
    }
    if (_pending && !{Change.reconnect, Change.restore}.contains(action)) {
      return 'Recover the connection first';
    }
    return switch (action) {
      Change.move when !_moved => null,
      Change.reconnect when _pending => null,
      Change.restore when _moved => null,
      Change.backup when !_backup => null,
      Change.verify when _backup && !_verified => null,
      Change.retire when !_verified => 'Keep a verified administrator',
      Change.retire when !_retired => null,
      Change.reinstate when _retired => null,
      Change.trust when !_root => null,
      Change.renew when !_root => 'Add the replacement root first',
      Change.renew when !_renewed => null,
      Change.revert when _root => null,
      Change.provision when !_policy => null,
      Change.schedule when _policy && !_scheduled => null,
      Change.cancelAlarm || Change.advance when _scheduled => null,
      Change.undo when _scheduled => 'Cancel the wake alarm first',
      Change.undo when _policy => null,
      _ => 'No change needed',
    };
  }

  // A lost reply leaves the operator unable to tell which side of the write
  // the disconnect occurred on. Never replay the operation on read-back.
  String checkSettings() {
    if (_unconfirmed == null) throw StateError('No pending change');
    _unconfirmed = null;
    return _applied ? 'Change confirmed' : 'Settings unchanged';
  }

  String apply(Change action) {
    final error = reason(action);
    if (error != null) throw StateError(error);
    final scenario = next;
    next = Scenario.normal;
    if (scenario == Scenario.denied) return 'Access denied';
    if (scenario == Scenario.before || scenario == Scenario.after) {
      _unconfirmed = action;
      _applied = scenario == Scenario.after;
      if (!_applied) return 'Result unknown';
    }
    switch (action) {
      case Change.move:
        _pending = _moved = true;
      case Change.reconnect:
        _pending = false;
      case Change.restore:
        _pending = _moved = false;
      case Change.backup:
        _backup = true;
      case Change.verify:
        _verified = true;
      case Change.retire:
        _retired = true;
      case Change.reinstate:
        _retired = false;
      case Change.trust:
        _root = true;
      case Change.renew:
        _renewed = true;
      case Change.revert:
        _root = _renewed = false;
      case Change.consent:
        _consent = true;
      case Change.provision:
        _policy = true;
      case Change.schedule:
        _scheduled = true;
        _fired = false;
      case Change.cancelAlarm:
        _scheduled = false;
      case Change.advance:
        _scheduled = false;
        _fired = true;
      case Change.undo:
        _policy = _fired = false;
    }
    if (_unconfirmed != null) return 'Result unknown';
    return pending ? 'Route lost' : 'Verified';
  }
}

List<SampleHost> trainingFleet() => [
      for (var i = 1; i <= 24; i++)
        SampleHost(
            AmtDevice(
                id: 'Pod $i',
                name: 'Pod $i',
                ipAddress: '203.0.113.$i',
                isOnline: i % 8 != 0,
                lastSeen: DateTime.utc(2026)),
            i % 5 == 0 ? ManagementProfile.standard : ManagementProfile.amt,
            training: true),
    ];

/// Retain reports only. A history entry can never restore or dispatch a plan.
class LabHistory {
  LabHistory([this._file]);
  final File? _file;
  static const limit = 100;
  final _rows = <Map<String, String>>[];
  List<Map<String, String>> get rows => List.unmodifiable(_rows);
  Future<void> _writes = Future.value();
  bool failed = false;
  String get storage => failed
      ? 'Local history unavailable · this session only'
      : _file == null
          ? 'Session only'
          : 'Local history';
  String export() => const JsonEncoder.withIndent('  ')
      .convert({'simulated': true, 'events': _rows});
  Future<void> load() async {
    final file = _file;
    if (file == null) return;
    try {
      if (!await file.exists()) return;
      if (await file.length() > 100000) throw const FormatException();
      final data = jsonDecode(await file.readAsString());
      if (data['simulated'] != true) throw const FormatException();
      final records = (data['events'] as List).take(limit).map((item) {
        final row = {
          for (final field in ['utc', 'device', 'operation', 'result'])
            field: item[field] as String
        };
        DateTime.parse(row['utc']!);
        if (row.values.any((v) => v.length > 80)) throw const FormatException();
        return row;
      }).toList();
      _rows.addAll(records);
    } catch (_) {
      failed = true;
    }
  }

  Future<void> record(String device, String operation, String result) {
    _rows.insert(0, {
      'utc': DateTime.now().toUtc().toIso8601String(),
      'device': device,
      'operation': operation,
      'result': result
    });
    if (_rows.length > limit) _rows.removeLast();
    return _save();
  }

  Future<void> clear() {
    _rows.clear();
    return _save();
  }

  Future<void> _save() {
    final file = _file;
    if (file == null || failed) return Future.value();
    return _writes = _writes.then((_) async {
      if (failed) return;
      try {
        final draft = File('${file.path}.tmp');
        await draft.writeAsString(export(), flush: true);
        await draft.rename(file.path);
      } catch (_) {
        failed = true;
      }
    });
  }
}
