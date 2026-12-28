import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../models/device.dart';
import 'storage_service.dart';

/// Service for managing devices the user added manually by IP address.
///
/// Mirrors MeshCommander's "Add Computer" flow: the entry is stored locally
/// (in the `app_config` table) and survives network scans, unlike discovered
/// devices which are replaced on every scan.
class ManualDeviceService {
  static final ManualDeviceService _instance = ManualDeviceService._internal();
  factory ManualDeviceService() => _instance;
  ManualDeviceService._internal();

  static const String _configKeyPrefix = 'manual_device_';

  final StorageService _storage = StorageService();

  /// Derive a stable device id from a host address.
  ///
  /// Matches the Rust core's `stable_device_id` so that a manually added
  /// device shares credentials and pins with the same host discovered later.
  static String stableDeviceId(String host) {
    final digest = sha256.convert(host.codeUnits).toString();
    return 'amt-${digest.substring(0, 16)}';
  }

  /// Validate an IP address or hostname entered by the user.
  ///
  /// Accepts dotted-quad IPv4 addresses and plain hostnames (letters,
  /// digits, dots, hyphens). Returns null when valid, or an error message.
  static String? validateHost(String input) {
    final host = input.trim();
    if (host.isEmpty) return 'Enter an IP address or hostname';
    if (!RegExp(r'^[A-Za-z0-9.\-]+$').hasMatch(host)) {
      return 'Invalid IP address or hostname';
    }
    // Dotted-quad check: each octet must be 0-255.
    final parts = host.split('.');
    if (parts.length == 4 &&
        parts.every((p) =>
            p.isNotEmpty &&
            int.tryParse(p) != null &&
            int.parse(p) >= 0 &&
            int.parse(p) <= 255)) {
      return null;
    }
    if (parts.length == 4) return 'Invalid IP address';
    return null;
  }

  /// Add (or update) a manually added device.
  ///
  /// [name] may be empty, in which case the host address is used as the name.
  Future<AmtDevice> addDevice({
    required String host,
    String? name,
    int httpsPort = 16993,
    bool useTls = true,
  }) async {
    final trimmedHost = host.trim();
    final device = AmtDevice(
      id: stableDeviceId(trimmedHost),
      name: (name?.trim().isNotEmpty ?? false) ? name!.trim() : trimmedHost,
      ipAddress: trimmedHost,
      httpPort: useTls ? 16992 : httpsPort,
      httpsPort: useTls ? httpsPort : 16993,
      useTls: useTls,
      isOnline: false,
      tags: const ['manual'],
      lastSeen: DateTime.now(),
      isManual: true,
    );
    await _storage.setConfig(
      '$_configKeyPrefix${device.id}',
      jsonEncode(device.toJson()),
    );
    return device;
  }

  /// Remove a manually added device from storage.
  Future<void> removeDevice(String deviceId) async {
    await _storage.deleteConfig('$_configKeyPrefix$deviceId');
  }

  /// Update a manually managed device while preserving its stable ID.
  Future<void> updateDevice(AmtDevice device) async {
    await _storage.setConfig(
      '$_configKeyPrefix${device.id}',
      jsonEncode(device.copyWith(isManual: true).toJson()),
    );
  }

  /// Load all manually added devices.
  Future<List<AmtDevice>> loadDevices() async {
    final entries = await _storage.getConfigEntriesWithPrefix(_configKeyPrefix);
    final devices = <AmtDevice>[];
    for (final value in entries.values) {
      try {
        final json = jsonDecode(value) as Map<String, dynamic>;
        devices.add(AmtDevice.fromJson(json));
      } catch (_) {
        // Skip corrupt entries rather than failing the whole list.
      }
    }
    return devices;
  }
}
