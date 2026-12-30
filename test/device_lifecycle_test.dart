import 'dart:async';

import 'package:amt_manager/models/device.dart';
import 'package:amt_manager/providers/device_provider.dart';
import 'package:amt_manager/screens/terminal_screen.dart';
import 'package:amt_manager/services/amt_service.dart';
import 'package:amt_manager/services/manual_device_service.dart';
import 'package:amt_manager/services/recovery.dart';
import 'package:amt_manager/services/storage_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Manual extends Fake implements ManualDeviceService {
  final initial = Completer<List<AmtDevice>>();
  final removed = <String>[];
  final write = Completer<void>();
  @override
  Future<List<AmtDevice>> loadDevices() => initial.future;
  @override
  Future<void> removeDevice(String id) async {
    removed.add(id);
  }

  @override
  Future<void> updateDevice(AmtDevice device) => write.future;
}

class _Store extends Fake implements StorageService {
  @override
  Future<String?> getConfig(String key) async => 'b,a';
  @override
  Future<void> setConfig(String key, String value) async {}
}

class _Connection extends Fake implements AmtService {
  final reply = Completer<bool>();
  @override
  Future<bool> connect(AmtDevice device,
          {String? overrideUsername, String? overridePassword}) =>
      reply.future;
}

void main() {
  final a = AmtDevice(
      id: 'a',
      name: 'A',
      ipAddress: 'a.invalid',
      isManual: true,
      lastSeen: DateTime.utc(2026));
  final b = a.copyWith(id: 'b', name: 'B', ipAddress: 'b.invalid');
  late _Manual manual;
  late _Connection service;
  late ProviderContainer container;
  void setup() {
    manual = _Manual();
    service = _Connection();
    container = ProviderContainer(overrides: [
      devicesProvider.overrideWith(() =>
          DevicesNotifier(manual: manual, storage: _Store(), service: service)),
    ]);
  }

  testWidgets(
      'deleting a pending saved row preserves the rest of startup inventory',
      (tester) async {
    setup();
    addTearDown(container.dispose);
    final notifier = container.read(devicesProvider.notifier);
    await tester.pump();
    await notifier.removeDevice('a');
    manual.initial.complete([a, b]);
    await tester.pump();
    expect(manual.removed, ['a']);
    expect(container.read(devicesProvider).devices.map((d) => d.id), ['b']);
  });
  for (final success in [true, false]) {
    testWidgets(
        'dispose while loading, updating and connecting (success $success)',
        (tester) async {
      setup();
      final notifier = container.read(devicesProvider.notifier);
      await tester.pump();
      final result = notifier.connectToDevice(a);
      final updated = notifier.updateDevice(a);
      container.dispose();
      manual.initial.complete([a]);
      manual.write.complete();
      if (success) {
        service.reply.complete(true);
      } else {
        service.reply.completeError(StateError('offline'));
      }
      expect(await result, success);
      expect((await updated).id, 'a');
      await tester.pump();
    });
  }
  test('serial tickets cannot change the approved HTTPS authority or route',
      () {
    final uri = serialSocketUri('HtTpS://[2001:db8::2]:8443/base?old=1#here',
        'wss://other.invalid/elsewhere?ticket=a%2Bb');
    expect(uri.toString(), 'wss://[2001:db8::2]:8443/ws/serial?ticket=a%2Bb');
    expect(() => serialSocketUri('http://example.invalid', '?ticket=test'),
        throwsA(Failure.relay));
  });
}
