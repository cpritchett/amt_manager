import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../bridge/api.dart';
import '../bridge/frb_generated.dart';
import '../models/capabilities.dart';
import '../models/device.dart';
import '../services/amt_service.dart';
import '../services/capability_probe.dart';
import '../services/recovery.dart';
import '../services/relay_trust.dart';
import 'device_provider.dart';
import 'storage_provider.dart';

final capabilityRelayProvider = Provider((ref) => RelayTrust.instance);

/// Scope observations to the selected device, never to a subnet scan.
/// A new endpoint or a new visit gets fresh observations.
final capabilitiesProvider = FutureProvider.autoDispose
    .family<DeviceCapabilities, AmtDevice>((ref, target) async {
  if (ref.watch(demoModeProvider)) return const DeviceCapabilities();

  final store = ref.watch(storageProvider);
  final trust = ref.watch(capabilityRelayProvider);
  CapabilityProbe? probe;
  final cancelled = Completer<DeviceCapabilities>();
  final timer = Timer(const Duration(seconds: 12), () {
    cancelled.complete(probe?.observed ?? const DeviceCapabilities());
  });
  var active = true;
  http.Client? client;
  void stop() {
    if (!active) return;
    active = false;
    timer.cancel();
    if (!cancelled.isCompleted) cancelled.complete(const DeviceCapabilities());
    client?.close();
    client = null;
  }

  ref.onDispose(stop);

  Future<DeviceCapabilities> check() async {
    late final ReadResource read;
    if (RustLib.instance.initialized) {
      final credential = await store.getCredential(target.id);
      if (credential == null || !active) return const DeviceCapabilities();
      if (target.useTls && await store.getDevicePin(target.id) == null) {
        return const DeviceCapabilities();
      }
      if (!active) return const DeviceCapabilities();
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
        return reply.status >= 200 && reply.status < 300 && reply.fault == null
            ? reply.xml
            : null;
      };
    } else {
      final url = await store.getRelayServerUrl();
      final endpoint = Uri.tryParse(url ?? '');
      if (endpoint == null ||
          endpoint.scheme != 'https' ||
          await store.getRelayPin('${endpoint.host}:${endpoint.port}') ==
              null) {
        return const DeviceCapabilities();
      }
      final headers = await store.relayHeaders();
      if (!active || !headers.containsKey('X-Relay-Token')) {
        return const DeviceCapabilities();
      }
      final relay = await trust.clientFor(url!);
      if (!active) {
        relay.close();
        return const DeviceCapabilities();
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
        if (data['status'] == 'fault') return null;
        if (data['status'] != 'ok') throw Failure.relay;
        return data['body'] as String?;
      };
    }
    final scan = CapabilityProbe(read);
    probe = scan;
    return scan.run();
  }

  try {
    return await Future.any([check(), cancelled.future]);
  } catch (_) {
    // Never display a raw transport error or treat it as proof of absence.
    return probe?.observed ?? const DeviceCapabilities();
  } finally {
    stop();
  }
});
