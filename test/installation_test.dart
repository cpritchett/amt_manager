import 'dart:async';
import 'dart:io';

import 'package:amt_manager/bridge/frb_generated.dart';
import 'package:amt_manager/main.dart';
import 'package:amt_manager/models/credential.dart';
import 'package:amt_manager/services/storage_service.dart';
import 'package:amt_manager/widgets/startup_gate.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('storage failure is private, retryable and blocks device access',
      (t) async {
    t.view.physicalSize = const Size(320, 560);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    var attempts = 0;
    final pending = Completer<void>();
    await t.pumpWidget(StartupGate(
      initialize: () {
        attempts++;
        if (attempts == 1) throw StateError('sensitive/path/sqlite3.dll');
        if (attempts == 2) return Future.error(Exception('private database'));
        return pending.future;
      },
      child: const MaterialApp(home: Text('Device list')),
    ));
    await t.pumpAndSettle();
    for (var i = 1; i <= 2; i++) {
      expect(attempts, i);
      expect(find.text('Can’t open local storage'), findsOneWidget);
      expect(find.textContaining('sensitive'), findsNothing);
      expect(find.textContaining('private database'), findsNothing);
      expect(find.text('Device list'), findsNothing);
      await t.ensureVisible(find.text('Try again'));
      await t.tap(find.text('Try again'));
      await t.pump();
      if (i == 1) await t.pumpAndSettle();
    }
    expect(find.text('Try again'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    pending.complete();
    await t.pumpAndSettle();
    expect(find.text('Device list'), findsOneWidget);
    expect(attempts, 3);
  });

  test('a missing or incompatible core leaves the app in relay mode', () async {
    final root = await Directory.systemTemp.createTemp('amt-core-');
    addTearDown(() => root.delete(recursive: true));
    final file = File('${root.path}/missing-library');
    for (final missing in [true, false]) {
      if (!missing) await file.writeAsString('not a shared library');
      final loaded = await initializeNativeCore(
          load: () =>
              RustLib.init(externalLibrary: ExternalLibrary.open(file.path)));
      expect(loaded, isFalse);
      expect(RustLib.instance.initialized, isFalse);
    }
  });

  test('Linux profiles without XDG Documents keep their original database',
      () async {
    final dir = await Directory.systemTemp.createTemp('amt-xdg-');
    final documents = await Directory('${dir.path}/documents').create();
    final mock =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const path = MethodChannel('plugins.flutter.io/path_provider');
    var configured = false;
    mock.setMockMethodCallHandler(path, (call) async {
      if (call.method == 'getApplicationSupportDirectory') return dir.path;
      if (call.method == 'getApplicationDocumentsDirectory' && configured) {
        return documents.path;
      }
      return null;
    });
    addTearDown(() async {
      mock.setMockMethodCallHandler(path, null);
      await dir.delete(recursive: true);
    });
    final first = StorageService.forPlatform('linux');
    await first.setConfig('theme', 'dark');
    await (await first.database).close();
    configured = true;
    final next = StorageService.forPlatform('linux');
    expect(await next.getConfig('theme'), 'dark');
    expect(await documents.list().isEmpty, isTrue);
    await (await next.database).close();
  });

  for (final platform in ['windows', 'linux']) {
    test('$platform FFI opens a clean database and restores a closed copy',
        () async {
      final root = await Directory.systemTemp.createTemp('amt-install-');
      final original = await Directory('${root.path}/first').create();
      final restored = await Directory('${root.path}/restore').create();
      var documents = original;
      const path = MethodChannel('plugins.flutter.io/path_provider');
      const secure =
          MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
      final mock =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final items = <String, String>{};
      var locked = false;
      mock.setMockMethodCallHandler(path, (_) async => documents.path);
      mock.setMockMethodCallHandler(secure, (call) async {
        if (locked) throw PlatformException(code: 'locked');
        final key = call.arguments['key'] as String;
        if (call.method == 'read') return items[key];
        if (call.method != 'write') throw UnsupportedError(call.method);
        items[key] = call.arguments['value'] as String;
        return null;
      });
      addTearDown(() async {
        mock.setMockMethodCallHandler(path, null);
        mock.setMockMethodCallHandler(secure, null);
        await root.delete(recursive: true);
      });

      final first = StorageService.forPlatform(platform);
      await first.init();
      expect(await first.listDeviceIds(), isEmpty);
      await first.saveCredential(AmtCredential(
        deviceId: 'fixture',
        username: 'test',
        passwordEncrypted: 'synthetic',
        createdAt: DateTime.utc(2026),
        updatedAt: DateTime.utc(2026),
      ));
      await first.setDevicePin('fixture', 'original-pin');
      await first.setRelayPin('relay.invalid:443', 'relay-pin');
      await first.setRelayToken('separate-token');
      await first.setConfig('theme', 'dark');
      final backup = Map.of(items);
      await (await first.database).close();

      // Restore only the closed database into empty application documents.
      await File('${original.path}/amt_credentials.db')
          .copy('${restored.path}/amt_credentials.db');
      documents = restored;
      items.clear();
      final copy = StorageService.forPlatform(platform);
      expect(await copy.getConfig('theme'), 'dark');
      expect(await copy.getDevicePin('fixture'), 'original-pin');
      expect(await copy.getRelayPin('relay.invalid:443'), 'relay-pin');
      expect(await copy.getRelayToken(), isNull);
      await expectLater(copy.getCredential('fixture'), throwsStateError);
      expect(items, isEmpty);
      items.addAll(backup);
      locked = true;
      await expectLater(
          copy.getCredential('fixture'), throwsA(isA<PlatformException>()));
      expect(items, backup);
      locked = false;
      expect((await copy.getCredential('fixture'))!.passwordEncrypted,
          'synthetic');
      await (await copy.database).close();

      final reopened = StorageService.forPlatform(platform);
      expect((await reopened.getCredential('fixture'))!.passwordEncrypted,
          'synthetic');
      expect(await reopened.getRelayToken(), 'separate-token');
      await (await reopened.database).close();
    });
  }
}
