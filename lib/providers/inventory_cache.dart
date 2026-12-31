import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/device.dart';
import '../services/device_inventory.dart';

final inventoryCacheProvider = Provider((ref) => InventoryCache());

typedef _Key = ({
  String id,
  String host,
  int port,
  bool tls,
  String pin,
  bool demo
});

/// Last successful reads for this app session. Never retain credentials,
/// connections or pending requests when a detail page closes.
class InventoryCache {
  static const capacity = 32;
  final _entries = <_Key, DeviceInventory>{};

  _Key _key(AmtDevice device, bool demo) => (
        id: device.id,
        host: device.ipAddress,
        port: device.managementPort,
        tls: device.useTls,
        pin: device.certFingerprint,
        demo: demo,
      );

  DeviceInventory? lookup(AmtDevice device, {required bool demo}) =>
      _entries[_key(device, demo)];

  void remember(AmtDevice device, DeviceInventory snapshot,
      {required bool demo}) {
    final key = _key(device, demo);
    final previous = _entries[key];
    if (previous != null && previous.at.isAfter(snapshot.at)) return;
    _entries.remove(key);
    _entries[key] = snapshot;
    if (_entries.length > capacity) _entries.remove(_entries.keys.first);
  }

  void forget(String id) => _entries.removeWhere((key, _) => key.id == id);
}
