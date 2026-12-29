import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../bridge/api.dart';
import '../bridge/frb_generated.dart';
import '../models/device.dart';

import 'recovery.dart';
import 'relay_trust.dart';
import 'storage_service.dart';

String _normalizeFingerprint(String fingerprint) =>
    fingerprint.replaceAll(':', '').trim().toUpperCase();

/// Marker exception thrown when a device must be pinned before it can be
/// used. UI code catches this to offer direct navigation to the certificate
/// confirmation page instead of showing a plain error.
class CertificatePinRequiredException implements Exception {
  /// The device that requires pinning.
  final AmtDevice device;

  /// Uppercase hex SHA-256 fingerprint observed from the device certificate.
  final String observedFingerprint;

  CertificatePinRequiredException(this.device, this.observedFingerprint);

  @override
  String toString() => 'Certificate pin required for ${device.name}. '
      'Open Certificate details and confirm fingerprint $observedFingerprint';
}

/// A fresh observation may trigger a trust prompt, but cannot replace a pin.
Future<String?> verifiedDevicePin(StorageService storage, AmtDevice device,
    {Future<String> Function(AmtDevice)? observe}) async {
  if (!device.useTls) return null;
  final pinned = await storage.getDevicePin(device.id);
  final observed = _normalizeFingerprint(await (observe ?? _readLeaf)(device));
  if (!RegExp(r'^[A-F0-9]{64}$').hasMatch(observed)) throw Failure.trust;
  if (pinned == null || _normalizeFingerprint(pinned) != observed) {
    await storage.setDeviceCertFingerprint(device.id, observed);
    throw CertificatePinRequiredException(device, observed);
  }
  return _normalizeFingerprint(pinned).toLowerCase();
}

Future<String> _readLeaf(AmtDevice device) async {
  final socket = await SecureSocket.connect(
      device.ipAddress, device.managementPort,
      timeout: const Duration(seconds: 10), onBadCertificate: (_) => true);
  try {
    final cert = socket.peerCertificate;
    if (cert == null) throw Failure.trust;
    return sha256.convert(cert.der).toString();
  } finally {
    socket.destroy();
  }
}

/// Only a definite SOAP rejection or a successful transport response can
/// resolve a request. An acknowledgement does not verify final power state.
bool powerAcknowledged(int status, String? fault) {
  if (status == 401 || status == 403) throw Failure.denied;
  if (status == 408 ||
      status == 504 ||
      (fault != null &&
          RegExp(r'time[ -]?d?[ -]?out', caseSensitive: false)
              .hasMatch(fault))) {
    throw Failure.timeout;
  }
  if (fault != null && fault.trim().isNotEmpty) return false;
  if (status < 200 || status >= 300) throw Failure.unknown;
  return true;
}

/// Service for WSMAN communication with AMT devices
class AmtService {
  final StorageService _storage = StorageService();

  /// Test credentials without changing stored credentials or device records.
  Future<void> validateCredentials(
    AmtDevice device,
    String username,
    String password,
  ) async {
    if (username.trim().isEmpty) {
      throw Exception('Username is required');
    }
    if (password.isEmpty) {
      throw Exception('Password is required');
    }

    if (RustLib.instance.initialized) {
      final info = await testConnection(
        host: device.ipAddress,
        port: device.managementPort,
        username: username.trim(),
        password: password,
        useTls: device.useTls,
        skipCertCheck: true,
      );
      // Capture the observed certificate fingerprint so the device record
      // carries it for pinning (trust on first use).
      if (info.certFingerprint.isNotEmpty) {
        await _storage.setDeviceCertFingerprint(
            device.id, info.certFingerprint);
      }
      return;
    }

    final relayUrl = await _storage.getRelayServerUrl();
    if (relayUrl == null) {
      throw Exception(
        'Rust core unavailable and no relay server configured.',
      );
    }

    final client = await RelayTrust.instance.clientFor(relayUrl);
    try {
      final response = await client
          .post(
            Uri.parse('$relayUrl/api/credentials/validate'),
            headers: await _storage.relayHeaders(),
            body: jsonEncode({
              'host': device.ipAddress,
              'port': device.managementPort,
              'username': username.trim(),
              'password': password,
              'useTls': device.useTls,
            }),
          )
          .timeout(const Duration(seconds: 25));
      Failure.checkRelay(response.statusCode);
      if (response.statusCode != 200) {
        throw Exception(_relayError(response.body));
      }
    } finally {
      client.close();
    }
  }

  String _relayError(String body) {
    try {
      final data = jsonDecode(body) as Map<String, dynamic>;
      final message = data['message']?.toString();
      if (message != null && message.isNotEmpty) return message;
    } catch (_) {}
    return 'Credential validation failed';
  }

  /// Connect to an AMT device and verify connectivity.
  ///
  /// [overrideUsername]/[overridePassword] let callers supply credentials
  /// directly (e.g. the add-device dialog before anything is persisted),
  /// bypassing the stored-credential lookup.
  Future<bool> connect(
    AmtDevice device, {
    String? overrideUsername,
    String? overridePassword,
  }) async {
    final password = overridePassword ?? await _storage.getPassword(device.id);
    if (password == null) {
      throw Exception('No credentials found for device ${device.name}');
    }

    // Desktop: talk to the device directly through the Rust core.
    if (RustLib.instance.initialized) {
      return _connectDirect(device, password,
          overrideUsername: overrideUsername);
    }

    final relayUrl = await _storage.getRelayServerUrl();
    if (relayUrl != null) {
      // Mobile: proxy through relay server
      return _connectViaRelay(device, password, relayUrl);
    }
    throw Exception(
      'Rust core unavailable and no relay server configured. '
      'Set a relay server URL in Settings.',
    );
  }

  /// Connect directly to AMT device (desktop mode, via Rust FFI)
  Future<bool> _connectDirect(
    AmtDevice device,
    String password, {
    String? overrideUsername,
  }) async {
    try {
      final pinned = await verifiedDevicePin(_storage, device);
      final credential = await _storage.getCredential(device.id);
      final username = overrideUsername ?? credential?.username ?? 'admin';

      final info = await testConnection(
        host: device.ipAddress,
        port: device.managementPort,
        username: username,
        password: password,
        useTls: device.useTls,
        // AMT devices ship factory self-signed certificates, so chain
        // validation always fails out of the box. Accept any chain here and
        // enforce pinning explicitly below when a pin is stored (fail closed
        // on mismatch), which also captures the fingerprint on first use.
        skipCertCheck: true,
      );
      // Enforce an explicitly pinned certificate: fail closed on mismatch.
      if (pinned != null && pinned.isNotEmpty) {
        final normalizedPinned = _normalizeFingerprint(pinned);
        final normalizedObserved = _normalizeFingerprint(info.certFingerprint);
        if (normalizedObserved.isEmpty ||
            normalizedObserved != normalizedPinned) {
          throw Exception(
            'Certificate pin mismatch for ${device.name}: expected '
            '$normalizedPinned, observed $normalizedObserved',
          );
        }
      }

      // Capture the certificate fingerprint observed during this connection
      // so the UI can display and pin it even when discovery missed it.
      if (info.certFingerprint.isNotEmpty &&
          info.certFingerprint != device.certFingerprint) {
        await _storage.setDeviceCertFingerprint(
            device.id, info.certFingerprint);
      }
      return info.status.isNotEmpty;
    } on CertificatePinRequiredException {
      // Preserve the typed exception so the UI can offer navigation to the
      // certificate confirmation page.
      rethrow;
    } catch (e) {
      throw Exception('Connection failed: $e');
    }
  }

  /// Connect via relay server (mobile mode)
  Future<bool> _connectViaRelay(
    AmtDevice device,
    String password,
    String relayUrl,
  ) async {
    try {
      final client = await RelayTrust.instance.clientFor(relayUrl);
      final response = await client.post(
        Uri.parse('$relayUrl/api/wsman/proxy'),
        headers: await _storage.relayHeaders(),
        body: jsonEncode({
          'deviceId': device.id,
          'action': 'Enumerate@$_amtPackageUri',
          'body': '',
        }),
      );
      return response.statusCode == 200;
    } catch (e) {
      throw Exception('Connection via relay failed: $e');
    }
  }

  /// Enumerate AMT settings on a device
  Future<Map<String, dynamic>> enumerate(AmtDevice device) async {
    final password = await _storage.getPassword(device.id);
    if (password == null) {
      throw Exception('No credentials found for device ${device.name}');
    }

    if (RustLib.instance.initialized) {
      final pinned = await verifiedDevicePin(_storage, device);
      final credential = await _storage.getCredential(device.id);
      final username = credential?.username ?? 'admin';

      final response = await wsmanRequest(
        host: device.ipAddress,
        port: device.managementPort,
        username: username,
        password: password,
        useTls: device.useTls,
        certificatePin: pinned,
        action: 'Enumerate',
        resourceUri: _amtPackageUri,
      );
      if (response.fault != null) {
        throw Exception('Enumeration fault: ${response.fault}');
      }
      return {'xml': response.xml, 'status': response.status};
    }

    final relayUrl = await _storage.getRelayServerUrl();
    if (relayUrl == null) {
      throw Exception('No relay server configured');
    }

    final client = await RelayTrust.instance.clientFor(relayUrl);
    final response = await client.post(
      Uri.parse('$relayUrl/api/wsman/proxy'),
      headers: await _storage.relayHeaders(),
      body: jsonEncode({
        'deviceId': device.id,
        'action': 'Enumerate@$_amtPackageUri',
        'body': '',
      }),
    );

    if (response.statusCode != 200) {
      throw Exception('Enumeration failed with status ${response.statusCode}');
    }

    return jsonDecode(response.body) as Map<String, dynamic>;
  }

  /// Get a specific AMT setting
  Future<Map<String, dynamic>> getSetting(
    AmtDevice device,
    String resourceId,
  ) async {
    final password = await _storage.getPassword(device.id);
    if (password == null) {
      throw Exception('No credentials found for device ${device.name}');
    }

    if (RustLib.instance.initialized) {
      final pinned = await verifiedDevicePin(_storage, device);
      final credential = await _storage.getCredential(device.id);
      final username = credential?.username ?? 'admin';

      final response = await wsmanRequest(
        host: device.ipAddress,
        port: device.managementPort,
        username: username,
        password: password,
        useTls: device.useTls,
        certificatePin: pinned,
        action: 'Get',
        resourceUri: resourceId,
      );
      if (response.fault != null) {
        throw Exception('Get fault: ${response.fault}');
      }
      return {'xml': response.xml, 'status': response.status};
    }

    final relayUrl = await _storage.getRelayServerUrl();
    if (relayUrl == null) {
      throw Exception('No relay server configured');
    }

    final client = await RelayTrust.instance.clientFor(relayUrl);
    final response = await client.post(
      Uri.parse('$relayUrl/api/wsman/proxy'),
      headers: await _storage.relayHeaders(),
      body: jsonEncode({
        'deviceId': device.id,
        'action': 'Get@$resourceId',
        'body': '',
      }),
    );

    if (response.statusCode != 200) {
      throw Exception('Get setting failed with status ${response.statusCode}');
    }

    return jsonDecode(response.body) as Map<String, dynamic>;
  }

  /// Set an AMT configuration value.
  ///
  /// Uses the native Rust core when available; falls back to the relay
  /// server otherwise.
  Future<bool> setSetting(
    AmtDevice device,
    String resourceId,
    Map<String, dynamic> properties,
  ) async {
    final password = await _storage.getPassword(device.id);
    if (password == null) {
      throw Exception('No credentials found for device ${device.name}');
    }

    if (RustLib.instance.initialized) {
      final pinned = await verifiedDevicePin(_storage, device);
      final credential = await _storage.getCredential(device.id);
      final username = credential?.username ?? 'admin';

      final response = await wsmanRequest(
        host: device.ipAddress,
        port: device.managementPort,
        username: username,
        password: password,
        useTls: device.useTls,
        certificatePin: pinned,
        action: 'Set',
        resourceUri: resourceId,
        bodyXml: _buildSetBody(properties),
      );
      return response.fault == null;
    }

    final relayUrl = await _storage.getRelayServerUrl();
    if (relayUrl == null) {
      throw Exception('No relay server configured');
    }

    final client = await RelayTrust.instance.clientFor(relayUrl);
    final response = await client.post(
      Uri.parse('$relayUrl/api/wsman/proxy'),
      headers: await _storage.relayHeaders(),
      body: jsonEncode({
        'deviceId': device.id,
        'action': 'Set@$resourceId',
        'body': _buildSetBody(properties),
      }),
    );

    return response.statusCode == 200;
  }

  /// Power-manage a device via WS-MAN RequestState on AMT_PowerService.
  ///
  /// [powerState] is one of `On`, `Off`, `ForceOff`, `GracefulShutdown`,
  /// `ForceRestart`, `Nmi`, `Sleep`, `Hibernate`, `MasterBusReset`.
  Future<bool> powerAction(AmtDevice device, String powerState) async {
    const powerUri =
        'http://intel.com/wbem/wscim/1/amt-schema/1/AMT_PowerService';
    final body = '<e:RequestState>'
        '<w:SelectorSet>'
        '<w:Selector Name="PowerState">$powerState</w:Selector>'
        '</w:SelectorSet>'
        '</e:RequestState>';

    final password = await _storage.getPassword(device.id);
    if (password == null) {
      throw Exception('No credentials found for device ${device.name}');
    }

    if (RustLib.instance.initialized) {
      final pinned = await verifiedDevicePin(_storage, device);
      final credential = await _storage.getCredential(device.id);
      final username = credential?.username ?? 'admin';

      final response = await wsmanRequest(
        host: device.ipAddress,
        port: device.managementPort,
        username: username,
        password: password,
        useTls: device.useTls,
        certificatePin: pinned,
        action: 'RequestState',
        resourceUri: powerUri,
        bodyXml: body,
      );
      return powerAcknowledged(response.status, response.fault);
    }

    final relayUrl = await _storage.getRelayServerUrl();
    if (relayUrl == null) {
      throw Exception('No relay server configured');
    }

    final client = await RelayTrust.instance.clientFor(relayUrl);
    try {
      final response = await client
          .post(
            Uri.parse('$relayUrl/api/wsman/proxy'),
            headers: await _storage.relayHeaders(),
            body: jsonEncode({
              'deviceId': device.id,
              'action': 'RequestState@$powerUri',
              'body': body,
            }),
          )
          .timeout(const Duration(seconds: 25));
      Failure.checkRelay(response.statusCode);

      final decoded = jsonDecode(response.body) as Map<String, dynamic>;
      if (decoded['status'] == 'ok') return true;
      if (decoded['status'] == 'fault' && decoded['fault'] is String) {
        return powerAcknowledged(
            response.statusCode, decoded['fault'] as String);
      }
      throw Failure.relay;
    } finally {
      client.close();
    }
  }

  /// Delete a device's stored credentials and remove it from the relay.
  /// Returns false if the relay could not confirm removal.
  Future<bool> deleteDevice(AmtDevice device) async {
    await _storage.deleteCredential(device.id);
    final relayUrl = await _storage.getRelayServerUrl();
    if (relayUrl == null) return true;
    try {
      final client = await RelayTrust.instance.clientFor(relayUrl);
      try {
        final response = await client
            .delete(
                Uri.parse('$relayUrl/api/devices')
                    .replace(queryParameters: {'deviceId': device.id}),
                headers: await _storage.relayHeaders())
            .timeout(const Duration(seconds: 15));
        return response.statusCode == 404 ||
            (response.statusCode == 200 &&
                jsonDecode(response.body)['status'] == 'ok');
      } finally {
        client.close();
      }
    } catch (_) {
      return false;
    }
  }

  /// Start a KVM session for remote desktop.
  ///
  /// Uses the native Rust core when available; falls back to the relay
  /// server on mobile platforms.
  Future<Map<String, dynamic>> startKvm(AmtDevice device) async {
    if (RustLib.instance.initialized) {
      await verifiedDevicePin(_storage, device);
      final password = await _storage.getPassword(device.id);
      if (password == null) {
        throw Exception('No credentials found for device ${device.name}');
      }
      try {
        final credential = await _storage.getCredential(device.id);
        final username = credential?.username ?? 'admin';

        final session = await startKvmSession(
          deviceId: device.id,
          host: device.ipAddress,
          port: device.managementPort,
          username: username,
          password: password,
          useTls: device.useTls,
        );
        return <String, dynamic>{
          'session_id': session.sessionId,
          'rtc_config': session.rtcConfig,
        };
      } catch (e) {
        throw Exception('KVM session start failed: $e');
      }
    }

    final relayUrl =
        await _storage.getRelayServerUrl() ?? 'https://localhost:3001';

    final client = await RelayTrust.instance.clientFor(relayUrl);
    final response = await client.post(
      Uri.parse('$relayUrl/api/kvm/start'),
      headers: await _storage.relayHeaders(),
      body: jsonEncode({'deviceId': device.id}),
    );

    if (response.statusCode != 200) {
      throw Exception('KVM session start failed');
    }

    return jsonDecode(response.body) as Map<String, dynamic>;
  }

  /// Stop a KVM session
  Future<void> stopKvm(String sessionId, {AmtDevice? device}) async {
    if (RustLib.instance.initialized && device != null) {
      await verifiedDevicePin(_storage, device);
      final password = await _storage.getPassword(device.id);
      if (password != null) {
        try {
          final credential = await _storage.getCredential(device.id);
          final username = credential?.username ?? 'admin';

          await endKvmSession(
            host: device.ipAddress,
            port: device.managementPort,
            username: username,
            password: password,
            sessionId: sessionId,
          );
          return;
        } catch (_) {
          // Fall through to relay cleanup below.
        }
      }
    }

    final relayUrl =
        await _storage.getRelayServerUrl() ?? 'https://localhost:3001';

    final client = await RelayTrust.instance.clientFor(relayUrl);
    final response = await client.post(
      Uri.parse('$relayUrl/api/kvm/stop'),
      headers: await _storage.relayHeaders(),
      body: jsonEncode({'sessionId': sessionId}),
    );
    if (response.statusCode != 200) {
      throw Exception('Failed to stop KVM session: ${response.statusCode}');
    }
  }

  /// Resource URI of the AMT package instance.
  static const String _amtPackageUri =
      'http://intel.com/wbem/wscim/1/amt-schema/1/AMT_Package';

  /// Build the XML fragment for a WS-MAN `Set` action.
  ///
  /// The relay server wraps fragments in the SOAP envelope itself, so only
  /// the inner `<n:Properties>` element is produced here.
  String _buildSetBody(Map<String, dynamic> properties) {
    final buffer = StringBuffer('<n:Properties>');
    properties.forEach((key, value) {
      buffer.write('<n:$key>${_escapeXml(value.toString())}</n:$key>');
    });
    buffer.write('</n:Properties>');
    return buffer.toString();
  }

  String _escapeXml(String value) => value
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;');

  /// Normalize fingerprints so formats can be compared: the Rust core emits
  /// lowercase hex without colons; UI-formatted pins may use uppercase with
  /// colons.
  static String _normalizeFingerprint(String fp) =>
      fp.replaceAll(':', '').trim().toUpperCase();
}

/// IDER (IDE Redirection) operations — attach/detach ISO images.
///
/// Prefers the relay server when one is configured (works on all platforms,
/// including mobile); falls back to the native Rust core for direct
/// desktop connections.
class IderService {
  final _storage = StorageService();

  /// Attach an ISO image to [device] via IDER.
  ///
  /// [isoPath] may be a URL the device can fetch directly (recommended) or
  /// a local path shared with the device. Returns the created session.
  Future<IderSession> attachIso(AmtDevice device, String isoPath) async {
    // Prefer the relay path: it holds device credentials and works on every
    // platform, including mobile where the native FFI library is absent.
    final relayUrl = await _storage.getRelayServerUrl();
    if (relayUrl != null && relayUrl.isNotEmpty) {
      return _attachViaRelay(device, isoPath, relayUrl);
    }
    if (!RustLib.instance.initialized) {
      throw Exception(
        'IDER requires either a configured relay server or the native '
        'Rust core; neither is available',
      );
    }
    await verifiedDevicePin(_storage, device);
    final password = await _storage.getPassword(device.id);
    if (password == null) {
      throw Exception('No credentials found for device ${device.name}');
    }
    final credential = await _storage.getCredential(device.id);
    return startIderSession(
      deviceId: device.id,
      host: device.ipAddress,
      port: device.managementPort,
      username: credential?.username ?? 'admin',
      password: password,
      isoPath: isoPath,
    );
  }

  /// Detach previously attached IDER media for [device].
  Future<void> detachIso(AmtDevice device, String sessionId) async {
    final relayUrl = await _storage.getRelayServerUrl();
    if (relayUrl != null && relayUrl.isNotEmpty) {
      await _detachViaRelay(device, sessionId, relayUrl);
      return;
    }
    if (!RustLib.instance.initialized) {
      throw Exception(
        'IDER requires either a configured relay server or the native '
        'Rust core; neither is available',
      );
    }
    await verifiedDevicePin(_storage, device);
    final password = await _storage.getPassword(device.id);
    if (password == null) {
      throw Exception('No credentials found for device ${device.name}');
    }
    final credential = await _storage.getCredential(device.id);
    await endIderSession(
      host: device.ipAddress,
      port: device.managementPort,
      username: credential?.username ?? 'admin',
      password: password,
      sessionId: sessionId,
    );
  }

  Future<IderSession> _attachViaRelay(
    AmtDevice device,
    String isoPath,
    String relayUrl,
  ) async {
    final client = await RelayTrust.instance.clientFor(relayUrl);
    try {
      final response = await client
          .post(
            Uri.parse('$relayUrl/api/ider/start'),
            headers: await _storage.relayHeaders(),
            body: jsonEncode({'deviceId': device.id, 'isoPath': isoPath}),
          )
          .timeout(const Duration(seconds: 25));
      Failure.checkRelay(response.statusCode);
      if (response.statusCode != 200) {
        throw Exception('Relay rejected IDER attach (${response.statusCode})');
      }
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      if (data['status'] == 'error') {
        throw Exception(data['message'] ?? 'Relay IDER attach failed');
      }
      return IderSession(
        sessionId: data['sessionId'] as String,
        deviceId: data['deviceId'] as String? ?? device.id,
        isoPath: data['isoPath'] as String? ?? isoPath,
        status: data['status'] as String? ?? 'Attached',
      );
    } finally {
      client.close();
    }
  }

  Future<void> _detachViaRelay(
    AmtDevice device,
    String sessionId,
    String relayUrl,
  ) async {
    final client = await RelayTrust.instance.clientFor(relayUrl);
    try {
      final uri = Uri.parse('$relayUrl/api/ider/stop')
          .replace(queryParameters: {'deviceId': device.id});
      final response = await client
          .post(
            uri,
            headers: await _storage.relayHeaders(),
            body: jsonEncode({'sessionId': sessionId}),
          )
          .timeout(const Duration(seconds: 25));
      Failure.checkRelay(response.statusCode);
      if (response.statusCode != 200) {
        throw Exception('Relay rejected IDER detach (${response.statusCode})');
      }
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      if (data['status'] == 'error') {
        throw Exception(data['message'] ?? 'Relay IDER detach failed');
      }
    } finally {
      client.close();
    }
  }
}
