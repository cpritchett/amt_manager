import 'dart:convert';

import '../bridge/api.dart';
import '../bridge/api/stop.dart';
import '../bridge/frb_generated.dart';
import '../models/device.dart';

import 'discovery_run.dart';
import 'recovery.dart';
import 'relay_trust.dart';
import 'storage_service.dart';

/// Service for discovering AMT devices on the local network
class DiscoveryService {
  DiscoveryService({StorageService? storage, RelayTrust? trust})
      : _storage = storage ?? StorageService(),
        _trust = trust ?? RelayTrust.instance;

  final StorageService _storage;
  final RelayTrust _trust;
  static bool get direct => RustLib.instance.initialized;

  /// Bind this request to the reviewed path. A native error must never
  /// trigger discovery from a different network.
  Future<List<AmtDevice>> discover(
      {String? range, required String? relay, DiscoveryRun? run}) async {
    run?.check();
    final scope = canonicalScanRange(range);
    if (direct) {
      if (relay != null) throw Failure.relay;
      final stop = DiscoveryStop.create();
      try {
        run?.attach(stop.cancel);
        run?.stage(DiscoveryStage.local);
        final devices = await discoverUntilStopped(
            timeoutSecs: BigInt.from(5), range: scope, stop: stop);
        run?.check();
        return devices.map(_fromRustDeviceInfo).toList();
      } finally {
        run?.detach();
        stop.dispose();
      }
    }
    if (relay == null || relay != await _storage.getRelayServerUrl()) {
      throw Failure.relay;
    }
    run?.check();
    return _discoverViaRelay(relay, range: scope, run: run);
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
  Future<List<AmtDevice>> _discoverViaRelay(String relayUrl,
      {String? range, DiscoveryRun? run}) async {
    final client = await _trust.clientFor(relayUrl);
    var closed = false;
    void close() {
      if (closed) return;
      closed = true;
      client.close();
    }

    try {
      run?.attach(close);
      run?.check();
      final headers = await _storage.relayHeaders();
      run?.stage(DiscoveryStage.relay);
      final scan = await client
          .post(
            Uri.parse('$relayUrl/api/discover'),
            headers: headers,
            body: jsonEncode({'range': range}),
          )
          .timeout(const Duration(seconds: 45));
      Failure.checkRelay(scan.statusCode);
      run?.stage(DiscoveryStage.inventory);
      final inventoryHeaders = await _storage.relayHeaders();
      run?.check();
      final response = await client
          .get(Uri.parse('$relayUrl/api/devices'), headers: inventoryHeaders)
          .timeout(const Duration(seconds: 15));
      run?.check();
      Failure.checkRelay(response.statusCode);
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      return (data['devices'] as List)
          .map((d) => AmtDevice.fromJson(d as Map<String, dynamic>))
          .toList();
    } catch (e) {
      throw Failure.from(e, viaRelay: true);
    } finally {
      run?.detach();
      close();
    }
  }

  /// Validate a scan target accepted by the native discovery scanner.
  /// Returns an error message, or null when [range] is valid.
  static String? validateScanRange(String range) {
    try {
      canonicalScanRange(range);
      return null;
    } on FormatException catch (error) {
      return error.message;
    }
  }

  /// Return the exact scope for review and transmission. Only the automatic
  /// local option has no address. Bad input must never fall back to that scan.
  static String? canonicalScanRange(String? range) {
    final value = range?.trim() ?? '';
    if (value.isEmpty) return null;

    if (value.contains('-')) {
      final parts = value.split('-');
      const invalid = FormatException('Enter a valid IP range');
      if (parts.length != 2) throw invalid;
      final min = _ipv4ToInt(parts.first.trim());
      final max = _ipv4ToInt(parts.last.trim());
      if (min == null || max == null) throw invalid;
      if (min > max) {
        throw const FormatException(
            'The range start must be before the range end');
      }
      if (max - min + 1 > 65536) {
        throw const FormatException('A scan may cover at most 65,536 hosts');
      }
      return '${_address(min)}-${_address(max)}';
    }

    if (value.contains('/')) {
      final parts = value.split('/');
      if (parts.length != 2) {
        throw const FormatException('Enter a valid CIDR subnet');
      }
      final ip = _ipv4ToInt(parts.first.trim());
      if (ip == null) throw const FormatException('Enter a valid IPv4 address');
      final bits = parts.last.trim();
      final prefix =
          _decimal.hasMatch(bits) ? int.tryParse(bits, radix: 10) : null;
      if (prefix == null || prefix < 16 || prefix > 32) {
        throw const FormatException(
            'Subnet prefix must be between /16 and /32');
      }
      final hostBits = 32 - prefix;
      final network = (ip >> hostBits) << hostBits;
      return '${_address(network)}/$prefix';
    }

    final ip = _ipv4ToInt(value);
    if (ip == null) {
      throw const FormatException('Enter an IPv4 address, subnet, or IP range');
    }
    return _address(ip);
  }

  static final _decimal = RegExp(r'^[0-9]+$');

  static String _address(int value) => [
        for (final shift in [24, 16, 8, 0]) (value >> shift) & 255
      ].join('.');

  static int? _ipv4ToInt(String value) {
    final octets = value.split('.');
    if (octets.length != 4) return null;
    var result = 0;
    for (final octet in octets) {
      if (octet.length > 3 || !_decimal.hasMatch(octet)) return null;
      final number = int.tryParse(octet, radix: 10);
      if (number == null || number < 0 || number > 255) return null;
      result = (result << 8) | number;
    }
    return result;
  }
}
