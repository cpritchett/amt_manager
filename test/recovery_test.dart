import 'dart:async';
import 'dart:io';
import 'package:amt_manager/main.dart';
import 'package:amt_manager/providers/storage_provider.dart';
import 'package:amt_manager/services/storage_service.dart';
import 'package:amt_manager/services/amt_service.dart';
import 'package:amt_manager/widgets/certificate_dialog.dart';
import 'package:amt_manager/models/device.dart';
import 'package:amt_manager/providers/device_provider.dart';
import 'package:amt_manager/screens/device_detail_screen.dart';
import 'package:amt_manager/screens/kvm_screen.dart';
import 'package:amt_manager/services/recovery.dart';
import 'package:amt_manager/widgets/credential_dialog.dart';
import 'package:amt_manager/widgets/device_card.dart';
import 'package:amt_manager/widgets/power_dialog.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Pins extends Fake implements StorageService {
  @override
  Future<String?> getRelayServerUrl() async => null;
  String? pin, observed;
  @override
  Future<String?> getDevicePin(String deviceId) async => pin;
  @override
  Future<void> setDevicePin(String deviceId, String value) async {
    pin = value;
  }

  @override
  Future<void> setDeviceCertFingerprint(String deviceId, String value) async {
    observed = value;
  }
}

class _Inventory extends DevicesNotifier {
  _Inventory(this.initial);
  final DevicesState initial;
  String? retry;
  @override
  DevicesState build() => initial;
  void replace(List<AmtDevice> devices) =>
      state = DevicesState(devices: devices);
  @override
  Future<void> refresh({String? range}) async {
    retry = range;
    replace(initial.devices);
  }
}

AmtDevice host(int i) => AmtDevice(
    id: 'device-$i',
    name: 'Node $i',
    ipAddress: '10.0.${i ~/ 256}.${i % 256}',
    isOnline: i.isEven,
    isManual: i.isOdd,
    amtVersion: '16.1',
    lastSeen: DateTime(2026));

Future<void> _inventory(WidgetTester t, _Inventory seed) async {
  await t.pumpWidget(const SizedBox());
  await t.pumpWidget(ProviderScope(overrides: [
    storageProvider.overrideWithValue(_Pins()),
    devicesProvider.overrideWith(() => seed)
  ], child: const AmtManagerApp()));
  await t.pumpAndSettle();
}

Future<void> press(WidgetTester t, LogicalKeyboardKey key) async {
  await t.sendKeyEvent(key);
  await t.pumpAndSettle();
}

Future<void> tabTo(WidgetTester t, Finder finder) async {
  for (var i = 0; i < 28; i++) {
    final node = FocusManager.instance.primaryFocus;
    final focus = node?.context;
    if (node is! FocusScopeNode &&
        focus != null &&
        finder.evaluate().any(
            (e) => e == focus || _contains(e, focus) || _contains(focus, e))) {
      return;
    }
    await press(t, LogicalKeyboardKey.tab);
  }
  fail('Could not focus $finder');
}

bool _contains(BuildContext ancestor, BuildContext child) {
  var found = false;
  child.visitAncestorElements((e) {
    if (e == ancestor) found = true;
    return !found;
  });
  return found;
}

void main() {
  testWidgets(
      'a fresh observation never replaces the approved pin without operator action',
      (t) async {
    final store = _Pins();
    final target = host(42);
    final previous = '11' * 32;
    final replacement = 'AA' * 32;
    Future<String?> check() =>
        verifiedDevicePin(store, target, observe: (_) async => replacement);
    await expectLater(check(), throwsA(isA<CertificatePinRequiredException>()));
    expect(store.pin, isNull);
    store.pin = previous;
    await expectLater(check(), throwsA(isA<CertificatePinRequiredException>()));
    expect(store.pin, previous);
    expect(store.observed, replacement);
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Builder(
                builder: (ctx) => TextButton(
                    onPressed: () => showCertificateDialog(ctx,
                        device: target,
                        observedFingerprint: store.observed,
                        service: store),
                    child: const Text('Review'))))));
    await t.tap(find.text('Review'));
    await t.pumpAndSettle();
    expect(find.text(previous), findsOneWidget);
    expect(find.text(replacement), findsOneWidget);
    await t.tap(find.text('Close'));
    await t.pumpAndSettle();
    expect(store.pin, previous);
    await t.tap(find.text('Review'));
    await t.pumpAndSettle();
    await t.tap(find.text('Replace verified pin'));
    await t.pumpAndSettle();
    expect(await check(), replacement.toLowerCase());
  });
  test('network errors are actionable without reproducing secret responses',
      () {
    expect(Failure.from(const SocketException('password')), Failure.offline);
    expect(Failure.from(TimeoutException('ticket')), Failure.timeout);
    expect(Failure.from(StateError('No relay configured')), Failure.relay);
    expect(Failure.from(StateError('cancelled')), Failure.cancelled);
    expect(Failure.from(StateError('certificate changed')), Failure.trust);
    for (final code in [401, 403]) {
      expect(() => Failure.checkRelay(code), throwsA(Failure.denied));
    }
    expect(() => Failure.checkRelay(503), throwsA(Failure.relay));
  });

  testWidgets(
      'search and select among 5000 nodes, refresh, then clear both filters',
      (t) async {
    final devices = List.generate(5000, host);
    final seed = _Inventory(DevicesState(devices: devices));
    await _inventory(t, seed);
    expect(find.byType(DeviceCard).evaluate().length, lessThan(50));
    await t.enterText(find.byType(TextField), 'NODE 4998');
    await t.pumpAndSettle();
    await t.tap(find.text('Online  2500'));
    await t.pumpAndSettle();
    expect(find.byType(DeviceCard), findsOneWidget);
    await t.tap(find.text('Node 4998'));
    await t.pumpAndSettle();
    seed.replace(devices.reversed.toList());
    await t.pumpAndSettle();
    expect(
        t.widget<DeviceDetailScreen>(find.byType(DeviceDetailScreen)).device.id,
        'device-4998');
    await t.pageBack();
    await t.pumpAndSettle();
    await t.tap(find.text('Manual  2500'));
    await t.pumpAndSettle();
    expect(find.text('No matching devices'), findsOneWidget);
    await t.ensureVisible(find.text('Clear filters'));
    await t.tap(find.text('Clear filters'));
    await t.pumpAndSettle();
    expect(find.text('Node 4999'), findsOneWidget);
    expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text, isEmpty);
  });

  testWidgets('safe retry keeps the failed scan scope and previous inventory',
      (t) async {
    final seed = _Inventory(DevicesState(
        devices: [host(2)],
        error: Failure.denied.message,
        failedScan: '192.0.2.0/24'));
    await _inventory(t, seed);
    expect(find.textContaining('192.0.2.0/24'), findsOneWidget);
    expect(find.text('Node 2'), findsOneWidget);
    await t.tap(find.text('Retry scan'));
    await t.pumpAndSettle();
    expect(seed.retry, '192.0.2.0/24');
    expect(find.text('Retry scan'), findsNothing);
  });

  testWidgets(
      'keyboard opens a named row and returns to removal trigger on Escape',
      (t) async {
    await _inventory(t, _Inventory(DevicesState(devices: [host(2)])));
    expect(find.bySemanticsLabel(RegExp('Node 2, 10.0.0.2:16993, Online, TLS')),
        findsOneWidget);
    await expectLater(t, meetsGuideline(labeledTapTargetGuideline));
    await expectLater(t, meetsGuideline(textContrastGuideline));
    await tabTo(t, find.text('Node 2'));
    await press(t, LogicalKeyboardKey.enter);
    final remove = find.byTooltip('Remove device');
    await tabTo(t, remove);
    final trigger = FocusManager.instance.primaryFocus;
    await press(t, LogicalKeyboardKey.enter);
    expect(find.textContaining('Node 2 (10.0.0.2:16993)'), findsOneWidget);
    await press(t, LogicalKeyboardKey.escape);
    expect(FocusManager.instance.primaryFocus, same(trigger));
    expect(find.byType(DeviceDetailScreen), findsOneWidget);
  });

  testWidgets(
      'credential retry retains obscured input, cancellation ignores a late check',
      (t) async {
    final pending = Completer<void>();
    var calls = 0;
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Builder(
                builder: (context) => TextButton(
                    onPressed: () => showDialog<void>(
                        context: context,
                        builder: (_) => CredentialDialog(
                            target: host(4),
                            validate: (d, user, password) async {
                              expect(d.id, 'device-4');
                              expect(password, 'sample');
                              if (++calls == 1) throw Failure.denied;
                              await pending.future;
                            })),
                    child: const Text('Open'))))));
    await t.tap(find.text('Open'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).last, 'sample');
    await t.tap(find.text('Save'));
    await t.pumpAndSettle();
    expect(find.textContaining('Access denied'), findsOneWidget);
    final field = t.widget<TextField>(find.byType(TextField).last);
    expect(field.obscureText, isTrue);
    expect(field.controller!.text, 'sample');
    await t.tap(find.text('Save'));
    await t.pumpAndSettle();
    expect(find.text('Checking credentials…'), findsOneWidget);
    await t.tap(find.text('Cancel'));
    pending.complete();
    await t.pumpAndSettle();
    expect(calls, 2);
    expect(find.byType(AlertDialog), findsNothing);
    expect(t.takeException(), isNull);
  });

  test('a response must match its request', () {
    expect(
        () => PowerResult.decode(
            '{"requestId":"other","outcome":"accepted"}', 'mine'),
        throwsA(Failure.unknown));
  });

  for (final decision in ['cancel', 'unavailable', 'retry']) {
    testWidgets('lost power reply and $decision', (t) async {
      await t.pumpWidget(const MaterialApp(home: Scaffold()));
      final calls = <(String, String?)>[];
      final pending = Completer<PowerResult>();
      final result = sendPower(
          t.element(find.byType(Scaffold)), host(2), PowerChoice.restart,
          (device, cmd, retryOf) async {
        calls.add((cmd, retryOf));
        if (calls.length == 1) return pending.future;
        if (cmd == 'Status') {
          return decision == 'unavailable'
              ? const PowerResult('unavailable')
              : const PowerResult('observed', state: 2, retryOf: 'original');
        }
        return const PowerResult('accepted');
      }, () => true);
      await t.pump(const Duration(seconds: 41));
      await t.pumpAndSettle();
      pending.complete(const PowerResult('accepted'));
      expect(calls, [('ForceRestart', null)]);
      await t.tap(find.text('Check power state'));
      await t.pumpAndSettle();
      expect(calls.last, ('Status', null));
      if (decision != 'unavailable') {
        expect(find.text('Node 2 · On'), findsOneWidget);
        await t.tap(find
            .text(decision == 'retry' ? 'Retry · Force restart' : 'Cancel'));
        await t.pumpAndSettle();
      }
      expect(await result,
          contains(decision == 'retry' ? 'Request sent' : 'No retry sent'));
      expect(calls.length, decision == 'retry' ? 3 : 2);
      if (decision == 'retry') expect(calls.last, ('ForceRestart', 'original'));
    });
  }

  testWidgets(
      'navigate inventory, credentials, confirmation and console through the semantics tree',
      (t) async {
    t.view.physicalSize = const Size(1440, 1080);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await _inventory(t, _Inventory(DevicesState(devices: [host(42)])));
    Future<void> activate(String pattern) async {
      final match = RegExp(pattern);
      t.semantics.tap(find.semantics.byPredicate((node) =>
          match.hasMatch(node.label) || match.hasMatch(node.tooltip)));
      await t.pumpAndSettle();
    }

    await activate('^Node 42,');
    await activate('^Set credentials');
    expect(find.semantics.byLabel(RegExp('Password')), findsOneWidget);
    await activate('^Cancel');
    await activate('^Power\\b');
    await activate('^Force off');
    expect(find.semantics.byLabel(RegExp('10.0.0.42:16993')), findsOneWidget);
    await activate('^Cancel');
    await activate('^KVM');
    expect(find.semantics.byLabel('Start KVM'), findsOneWidget);
  });

  testWidgets('expanded locale on a narrow phone with large text', (t) async {
    t.view.physicalSize = const Size(340, 760);
    t.view.devicePixelRatio = 1;
    t.platformDispatcher.textScaleFactorTestValue = 1.8;
    t.platformDispatcher.localesTestValue = const [Locale('en', 'XA')];
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
      t.platformDispatcher.clearTextScaleFactorTestValue();
      t.platformDispatcher.clearLocalesTestValue();
    });
    await _inventory(t, _Inventory(DevicesState(devices: [host(42)])));
    expect(find.textContaining('⟦Search devices'), findsOneWidget);
    await t.ensureVisible(find.text('Node 42'));
    await t.pumpAndSettle();
    await t.tap(find.text('Node 42'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Set credentials'));
    await t.pumpAndSettle();
    expect(find.textContaining('⟦AMT Credentials'), findsOneWidget);
    await press(t, LogicalKeyboardKey.escape);
    await t.scrollUntilVisible(find.text('Power'), 200,
        scrollable: find.byType(Scrollable).first);
    await t.ensureVisible(find.text('Power'));
    await t.pumpAndSettle();
    await t.tap(find.text('Power'));
    await t.pumpAndSettle();
    expect(find.textContaining('⟦Power controls'), findsOneWidget);
    await press(t, LogicalKeyboardKey.escape);
    await t.pumpWidget(const SizedBox());
    await t.pumpWidget(ProviderScope(
        child: MaterialApp(
            supportedLocales: const [Locale('en', 'XA')],
            home: KvmScreen(device: host(42)))));
    await t.pumpAndSettle();
    expect(find.textContaining('⟦Start KVM'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
