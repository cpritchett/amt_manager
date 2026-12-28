import 'dart:convert';
import '../bridge/api.dart';
import '../bridge/frb_generated.dart';
import '../models/device.dart';
import 'relay_trust.dart';
import 'storage_service.dart';

/// Service for discovering AMT devices on the local network
class DiscoveryService {
  static final DiscoveryService _instance = DiscoveryService._internal();
  factory DiscoveryService() => _instance;
  DiscoveryService._internal();

  final StorageService _storage = StorageService();
  List<AmtDevice> _cachedDevices = [];
  DateTime? _lastDiscovery;

  /// Discover AMT devices.
  ///
  /// Uses the Rust core (RMCP presence ping + SSDP) when the native library
  /// is available; otherwise falls back to the relay server's discovery API.
  Future<List<AmtDevice>> discover({String? range}) async {
    if (RustLib.instance.initialized) {
      return _discoverViaRust(range: range);
    }
    return _discoverViaRelay(range: range);
  }

  /// Discover devices through the Rust core FFI (desktop mode).
  Future<List<AmtDevice>> _discoverViaRust({String? range}) async {
    try {
      final devices = await discoverDevices(
        timeoutSecs: BigInt.from(5),
        range: range,
      );
      final mapped = devices.map(_fromRustDeviceInfo).toList();
      _cachedDevices = mapped;
      _lastDiscovery = DateTime.now();
      return mapped;
    } catch (e) {
      // Fall through to the relay path if the native call fails.
      return _discoverViaRelay(range: range);
    }
  }

  /// Map a Rust [`DeviceInfo`] onto the client's [`AmtDevice`] model.
  AmtDevice _fromRustDeviceInfo(DeviceInfo info) {
    return AmtDevice(
      id: info.id,
      name: info.host,
      ipAddress: info.host,
      httpPort: info.port == 16993 ? 16992 : info.port,
      httpsPort: info.port,
      useTls: info.port == 16993,
      amtVersion: info.version,
      manufacturer: info.manufacturer,
      model: info.model,
      serialNumber: info.serialNumber,
      uuid: info.macAddress,
      isOnline: true,
      managementMode: info.mode.toLowerCase(),
      tags: [info.status],
      lastSeen: DateTime.now(),
      certFingerprint: info.certFingerprint,
    );
  }

  /// Discover AMT devices via the relay server (mobile / fallback mode).
  Future<List<AmtDevice>> _discoverViaRelay({String? range}) async {
    final relayUrl = await _storage.getRelayServerUrl();
    if (relayUrl == null) {
      throw Exception('Relay server URL not configured');
    }

    try {
      final client = await RelayTrust.instance.clientFor(relayUrl);

      // Trigger discovery on the relay server
      await client.post(
        Uri.parse('$relayUrl/api/discover'),
        headers: await _storage.relayHeaders(),
        body: range == null ? null : jsonEncode({'range': range.trim()}),
      );

      // Fetch discovered devices
      final response = await client.get(
        Uri.parse('$relayUrl/api/devices'),
        headers: await _storage.relayHeaders(),
      );
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        final devices = (data['devices'] as List<dynamic>)
            .map((d) => AmtDevice.fromJson(d as Map<String, dynamic>))
            .toList();

        _cachedDevices = devices;
        _lastDiscovery = DateTime.now();
        return devices;
      }
      return [];
    } catch (e) {
      // Return cached devices if discovery fails
      if (_lastDiscovery != null &&
          DateTime.now().difference(_lastDiscovery!).inMinutes < 5) {
        return _cachedDevices;
      }
      rethrow;
    }
  }

  /// Get cached devices without triggering discovery
  List<AmtDevice> get cachedDevices => List.unmodifiable(_cachedDevices);

  /// Check if cache is fresh (within 5 minutes)
  bool get isCacheFresh =>
      _lastDiscovery != null &&
      DateTime.now().difference(_lastDiscovery!).inMinutes < 5;

  /// Validate a scan target accepted by the native discovery scanner.
  /// Returns an error message, or null when [range] is valid.
  static String? validateScanRange(String range) {
    final value = range.trim();
    if (value.isEmpty) return null;

    if (value.contains('-')) {
      final parts = value.split('-');
      if (parts.length != 2) return 'Enter a valid IP range';
      final min = _ipv4ToInt(parts[0].trim());
      final max = _ipv4ToInt(parts[1].trim());
      if (min == null || max == null) return 'Enter a valid IP range';
      if (min > max) return 'The range start must be before the range end';
      if (max - min + 1 > 65536) return 'A scan may cover at most 65,536 hosts';
      return null;
    }

    if (value.contains('/')) {
      final parts = value.split('/');
      if (parts.length != 2) return 'Enter a valid CIDR subnet';
      final ip = _ipv4ToInt(parts[0].trim());
      final prefix = int.tryParse(parts[1].trim());
      if (ip == null) return 'Enter a valid IPv4 address';
      if (prefix == null || prefix < 16 || prefix > 32) {
        return 'Subnet prefix must be between /16 and /32';
      }
      return null;
    }

    if (_ipv4ToInt(value) == null) {
      return 'Enter an IPv4 address, subnet, or IP range';
    }
    return null;
  }

  static int? _ipv4ToInt(String value) {
    final octets = value.split('.');
    if (octets.length != 4) return null;
    var result = 0;
    for (final octet in octets) {
      if (octet.isEmpty || octet.length > 3) return null;
      final number = int.tryParse(octet);
      if (number == null || number < 0 || number > 255) return null;
      result = (result << 8) | number;
    }
    return result;
  }

  /// Clear the device cache
  void clearCache() {
    _cachedDevices = [];
    _lastDiscovery = null;
  }
}
