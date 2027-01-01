import 'dart:convert';
import 'package:http/http.dart' as http;
import '../bridge/api.dart';
import '../bridge/frb_generated.dart';
import '../models/device.dart';
import 'amt_service.dart';
import 'capability_probe.dart';
import 'recovery.dart';
import 'kvm_consent.dart';
import 'relay_trust.dart';
import 'storage_service.dart';

/// Uses only approved pins. A missing credential or pin never starts enrollment.
class DeviceReads {
  DeviceReads(this.target, this.store, this.trust);
  final AmtDevice target;
  final StorageService store;
  final RelayTrust trust;
  bool _closed = false;
  bool get active => !_closed;
  http.Client? client;
  bool get direct => RustLib.instance.initialized;

  void close() {
    _closed = true;
    client?.close();
    client = null;
  }

  Future<ReadResource?> open({bool distinguishFaults = false}) async {
    final read = await _transport(distinguishFaults: distinguishFaults);
    if (read == null) return null;
    return (action, uri, body) {
      const log = 'http://intel.com/wbem/wscim/1/amt-schema/1/AMT_MessageLog';
      if (!const {'Get', 'Enumerate', 'Pull'}.contains(action) &&
          !(uri == log && action == '$log/GetRecords')) {
        throw ArgumentError('Expected a read operation');
      }
      return read(action, uri, body);
    };
  }

  bool _relayConsentTls = false;

  // Keep the unrestricted transport private. Consent uses a fixed resource
  // and three typed methods. Inventory callers still receive a read-only API.
  Future<KvmConsent?> openConsent() async {
    final send = await _transport(distinguishFaults: true);
    if (send == null) return null;
    return WsmanConsent(
        send, () => direct ? target.useTls : _relayConsentTls, close);
  }

  Future<ReadResource?> _transport({required bool distinguishFaults}) async {
    String? fault(Object? value) {
      if (distinguishFaults &&
          value is String &&
          RegExp(r'\b(ActionNotSupported|InvalidResourceURI|NotSupported)\b',
                  caseSensitive: false)
              .hasMatch(value)) {
        throw UnsupportedError('Unsupported resource');
      }
      return null;
    }

    late final ReadResource read;
    if (RustLib.instance.initialized) {
      final credential = await store.getCredential(target.id);
      if (credential == null || !active) return null;
      if (target.useTls && await store.getDevicePin(target.id) == null) {
        return null;
      }
      if (!active) return null;
      final pin = await verifiedDevicePin(store, target);
      read = (action, uri, body) async {
        if (!active) return null;
        final reply = await wsmanRequest(
          host: target.ipAddress,
          port: target.managementPort,
          username: credential.username,
          password: credential.passwordEncrypted,
          useTls: target.useTls,
          certificatePin: pin,
          action: action,
          resourceUri: uri,
          bodyXml: body,
        );
        if (reply.fault != null) return fault(reply.fault);
        return reply.status >= 200 && reply.status < 300 ? reply.xml : null;
      };
    } else {
      final url = await store.getRelayServerUrl();
      final endpoint = Uri.tryParse(url ?? '');
      if (endpoint == null ||
          endpoint.scheme != 'https' ||
          await store.getRelayPin(RelayTrust.hostKeyFor(endpoint)) == null) {
        return null;
      }
      final headers = await store.relayHeaders();
      if (!active || !headers.containsKey('X-Relay-Token')) {
        return null;
      }
      final relay = await trust.clientFor(url!);
      if (!active) {
        relay.close();
        return null;
      }
      client = relay;
      read = (action, uri, body) async {
        if (!active) return null;
        final response = await relay.post(Uri.parse('$url/api/wsman/proxy'),
            headers: headers,
            body: jsonEncode({
              'deviceId': target.id,
              'action': '$action@$uri',
              'body': body
            }));
        if (response.statusCode != 200) throw Failure.relay;
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        if (data['status'] == 'fault') return fault(data['fault']);
        if (data['status'] != 'ok') throw Failure.relay;
        if (uri == WsmanConsent.resource) {
          _relayConsentTls = data['consentTls'] == true;
        }
        return data['body'] as String?;
      };
    }
    return read;
  }
}
