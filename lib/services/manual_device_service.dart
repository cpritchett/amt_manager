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

  static String _normalizeHost(String host) {
    var normalized = host.trim().toLowerCase();
    while (normalized.endsWith('.')) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
    return normalized;
  }

  /// Derive a stable device id from a host address.
  ///
  /// Matches the Rust core's `stable_device_id` so that a manually added
  /// device shares credentials and pins with the same host discovered later.
  static String stableDeviceId(String host) {
    final normalized = _normalizeHost(host);
    final digest = sha256.convert(utf8.encode(normalized)).toString();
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
    // Four DNS labels are valid too, e.g. nuc01.mgmt.home.arpa.
    final parts = host.split('.');
    if (RegExp(r'^[0-9.]+$').hasMatch(host)) {
      if (parts.length != 4 ||
          parts.any((p) =>
              p.isEmpty ||
              p.length > 3 ||
              (p.length > 1 && p.startsWith('0')) ||
              int.parse(p) > 255)) {
        return 'Invalid IP address';
      }
    } else {
      if (host.endsWith('.')) parts.removeLast();
      if (host.length > 254 ||
          parts.any((p) =>
              p.isEmpty ||
              p.length > 63 ||
              p.startsWith('-') ||
              p.endsWith('-'))) {
        return 'Invalid hostname';
      }
    }
    return null;
  }

  /// Add (or update) a manually added device.
  ///
  /// [name] may be empty, in which case the host address is used as the name.
  Future<AmtDevice> addDevice({
    required String host,
    String? registeredId,
    String amtVersion = '',
    String manufacturer = 'Intel',
    String model = 'AMT Device',
    String serialNumber = '',
    String managementMode = 'out-of-band',
    String uuid = '',
    String macAddress = '',
    String? name,
    int httpsPort = 16993,
    bool useTls = true,
  }) async {
    final normalizedHost = _normalizeHost(host);
    final device = AmtDevice(
      id: registeredId ?? stableDeviceId(normalizedHost),
      amtVersion: amtVersion,
      manufacturer: manufacturer,
      model: model,
      serialNumber: serialNumber,
      managementMode: managementMode,
      uuid: uuid,
      macAddress: macAddress,
      name: (name?.trim().isNotEmpty ?? false) ? name!.trim() : normalizedHost,
      ipAddress: normalizedHost,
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
      jsonEncode(device.copyWith(isManual: true, isOnline: false).toJson()),
    );
  }

  /// Load all manually added devices.
  Future<List<AmtDevice>> loadDevices() async {
    final entries = await _storage.getConfigEntriesWithPrefix(_configKeyPrefix);
    final devices = <AmtDevice>[];
    for (final value in entries.values) {
      try {
        final json = jsonDecode(value) as Map<String, dynamic>;
        devices.add(AmtDevice.fromJson(json).copyWith(isOnline: false));
      } catch (_) {
        // Skip corrupt entries rather than failing the whole list.
      }
    }
    return devices;
  }
}
