import 'dart:io';

import 'package:amt_manager/bridge/frb_generated.dart';
import 'package:amt_manager/main.dart';
import 'package:amt_manager/models/credential.dart';
import 'package:amt_manager/services/storage_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
