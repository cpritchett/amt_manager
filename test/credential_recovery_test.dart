import 'dart:io';
import 'package:amt_manager/models/credential.dart';
import 'package:amt_manager/services/storage_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = StorageService();
  final secure = <String, String>{};
  late Directory dir;
  late Database db;
  bool locked = false;
  bool dropWrite = false;
  const fixture = 'synthetic-password-fixture';
  final cert = File('test/fixtures/legacy-cert.pem').readAsStringSync();
  Future<void> save(String id) => store.saveCredential(AmtCredential(
      deviceId: id,
      username: 'fixture',
      passwordEncrypted: fixture,
      certPemEncrypted: cert,
      createdAt: DateTime(2025),
      updatedAt: DateTime(2026)));
  Future<List<Map<String, Object?>>> rows() =>
      db.query('credentials', orderBy: 'id');
  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('amt-recovery-');
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final mock =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    mock.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async => dir.path);
    mock.setMockMethodCallHandler(
        const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
        (call) async {
      if (locked) throw PlatformException(code: 'locked');
      final key = call.arguments['key'] as String;
      switch (call.method) {
        case 'read':
          return secure[key];
        case 'write':
          if (!dropWrite) secure[key] = call.arguments['value'] as String;
          return null;
        case 'delete':
          secure.remove(key);
          return null;
        default:
          throw UnsupportedError(call.method);
      }
    });
    db = await store.database;
  });
  setUp(() async {
    locked = false;
    dropWrite = false;
    secure.clear();
    await db.delete('credentials');
    await db.delete('app_config');
  });
  tearDownAll(() async {
    await db.close();
    await dir.delete(recursive: true);
  });
  test('relay migration checks readback, retries and preserves the secure copy',
      () async {
    await store.setConfig('relay_token', 'legacy-token-fixture');
    dropWrite = true;
    await expectLater(store.getRelayToken(), throwsStateError);
    expect(await store.getConfig('relay_token'), isNotNull);
    dropWrite = false;
    locked = true;
    await expectLater(store.getRelayToken(), throwsA(isA<PlatformException>()));
    locked = false;
    expect(await Future.wait([store.getRelayToken(), store.getRelayToken()]),
        everyElement('legacy-token-fixture'));
    expect(await store.getConfig('relay_token'), isNull);
    await store.setConfig('relay_token', 'obsolete');
    expect(await store.getRelayToken(), 'legacy-token-fixture');
    expect(await store.getConfig('relay_token'), isNull);
    await store.setRelayToken('');
    expect(await store.getRelayToken(), isNull);
  });
  test('interrupted cleanup keeps the verified token for the next launch',
      () async {
    await store.setConfig('relay_token', 'legacy-token-fixture');
    await db.execute(
        "CREATE TRIGGER stop_cleanup BEFORE DELETE ON app_config BEGIN SELECT RAISE(ABORT, 'interrupted'); END");
    await expectLater(store.getRelayToken(), throwsA(isA<DatabaseException>()));
    await db.execute('DROP TRIGGER stop_cleanup');
    expect(secure['relay_auth_token'], 'legacy-token-fixture');
    expect(await store.getConfig('relay_token'), isNotNull);
    dropWrite = true;
    expect(await store.getRelayToken(), 'legacy-token-fixture');
    expect(await store.getConfig('relay_token'), isNull);
  });
  test('missing, locked or malformed keys never replace existing keys or rows',
      () async {
    locked = true;
    await expectLater(save('a'), throwsA(isA<PlatformException>()));
    expect(await store.getConfig('master_key_fallback'), isNull);
    locked = false;
    await Future.wait([save('a'), save('b')]);
    final before = await rows();
    expect(before.toString(), isNot(contains(fixture)));
    expect(secure, hasLength(1));
    final saved = secure.remove('master_key')!;
    await expectLater(save('a'), throwsStateError);
    expect(secure, isEmpty);
    secure['master_key'] = 'malformed';
    await expectLater(store.getPassword('a'), throwsStateError);
    expect(secure['master_key'], 'malformed');
    expect(await rows(), before);
    secure.clear();
    await store.setConfig(
        'master_key_fallback', 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=');
    await expectLater(store.getPassword('b'), throwsStateError);
    expect(secure, isEmpty);
    await store.deleteConfig('master_key_fallback');
    secure['master_key'] = saved;
    expect(await store.getPassword('b'), fixture);
  });
  test(
      'only valid plaintext certificates migrate, once, beside encrypted records',
      () async {
    await save('a');
    await save('b');
    await db.update('credentials', {'cert_pem_encrypted': cert},
        where: "id='a'");
    expect((await store.getCredential('a'))!.certPemEncrypted, cert);
    final migrated = await rows();
    expect(migrated.toString(), isNot(contains('BEGIN CERTIFICATE')));
    for (final id in ['a', 'b']) {
      expect((await store.getCredential(id))!.certPemEncrypted, cert);
    }
    expect(await rows(), migrated);
    for (final invalid in [
      'bad:data',
      'plain',
      '-----BEGIN CERTIFICATE-----\nAQID\n-----END CERTIFICATE-----'
    ]) {
      await db.update('credentials', {'cert_pem_encrypted': invalid},
          where: "id='b'");
      await expectLater(store.getCredential('b'), throwsStateError);
      expect((await rows()).last['cert_pem_encrypted'], invalid);
    }
  });
  test(
      'first read migrates a legacy-only store and a reopen does not rotate it again',
      () async {
    await save('a');
    final oldKey = secure.remove('master_key')!;
    await store.setConfig('master_key_fallback', oldKey);
    await db.update('credentials', {'cert_pem_encrypted': cert});
    final before = await rows();
    locked = true;
    await expectLater(
        store.getPassword('a'), throwsA(isA<PlatformException>()));
    locked = false;
    dropWrite = true;
    await expectLater(store.getPassword('a'), throwsStateError);
    expect(await rows(), before);
    expect(await store.getConfig('master_key_fallback'), oldKey);
    expect(await store.getConfig('credential_key_slot'), isNull);
    dropWrite = false;
    expect(await store.getPassword('a'), fixture);
    final slot = await store.getConfig('credential_key_slot');
    expect(secure[slot], isNotNull);
    expect(secure[slot], isNot(oldKey));
    expect(await store.getConfig('master_key_fallback'), isNull);
    final migrated = await rows();
    expect(migrated.toString(), isNot(contains('BEGIN CERTIFICATE')));
    await db.close();
    await store.init();
    db = await store.database;
    expect((await store.getCredential('a'))!.certPemEncrypted, cert);
    expect(await store.getPassword('a'), fixture);
    expect(await store.getConfig('credential_key_slot'), slot);
    expect(await rows(), migrated);
  });

  test('an unreadable certificate in a different row prevents legacy cleanup',
      () async {
    await save('a');
    await save('b');
    final fallback = secure.remove('master_key')!;
    await store.setConfig('master_key_fallback', fallback);
    await db.update('credentials', {'cert_pem_encrypted': 'unreadable'},
        where: "id='b'");
    final before = await rows();
    await expectLater(store.getPassword('a'), throwsStateError);
    expect(await rows(), before);
    expect(await store.getConfig('master_key_fallback'), fallback);
    expect(secure, isEmpty);
  });

  test('mixed legacy keys rotate atomically and retain a rollback point',
      () async {
    await save('a');
    final oldKey = secure.remove('master_key')!;

    // A second old installation has a different secure key.
    secure['master_key'] = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=';
    await save('b');
    await store.setConfig('master_key_fallback', oldKey);
    final before = await rows();
    await db.execute(
        "CREATE TRIGGER interrupt BEFORE UPDATE ON credentials WHEN OLD.id = 'b' BEGIN SELECT RAISE(ABORT, 'interrupted'); END");
    await expectLater(
        store.getPassword('a'), throwsA(isA<DatabaseException>()));
    await db.execute('DROP TRIGGER interrupt');
    expect(await rows(), before);
    expect(await store.getConfig('credential_key_slot'), isNull);
    expect(await store.getConfig('master_key_fallback'), oldKey);
    expect((await store.getCredential('a'))!.certPemEncrypted, cert);
    final slot = await store.getConfig('credential_key_slot');
    expect(secure[slot], isNotNull);
    await store.setConfig('credential_key_slot', 'relay_auth_token');
    await expectLater(store.getPassword('a'), throwsStateError);
    await store.setConfig('credential_key_slot', slot!);
    expect(await store.getConfig('master_key_fallback'), isNull);
    expect(await rows(), isNot(before));
    for (final id in ['a', 'b']) {
      final credential = await store.getCredential(id);
      expect(credential!.passwordEncrypted, fixture);
      expect(credential.certPemEncrypted, cert);
    }
    // Independent SQLite connection sees the committed slot and ciphertext.
    final reopened = await openDatabase(db.path, singleInstance: false);
    expect(
        (await reopened.query('app_config', where: "key='credential_key_slot'"))
            .single['value'],
        slot);
    expect(await reopened.query('credentials', orderBy: 'id'), await rows());
    await reopened.close();
  });
}
