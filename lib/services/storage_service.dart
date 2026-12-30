import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:pool/pool.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart'
    show databaseFactoryFfi, sqfliteFfiInit;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:sqflite/sqflite.dart';
import 'package:path_provider/path_provider.dart';
import 'package:encrypt/encrypt.dart' as encrypt;
import '../models/credential.dart';

/// Service for managing encrypted credential storage
class StorageService {
  static final StorageService _instance = StorageService._internal();
  factory StorageService() => _instance;
  StorageService._internal() : _platform = Platform.operatingSystem;

  @visibleForTesting
  StorageService.forPlatform(this._platform);

  final String _platform;

  DatabaseFactory get _factory {
    if (_platform == 'windows' || _platform == 'linux') {
      sqfliteFfiInit();
      return databaseFactoryFfi;
    }
    return databaseFactory;
  }

  FlutterSecureStorage? _secureStorage;
  Database? _db;

  /// Initialize secure storage and database (idempotent)
  Future<void> init() async {
    if (_db?.isOpen == true) return;
    _secureStorage = const FlutterSecureStorage();
    final dbPath = await _getDbPath();
    _db = await _factory.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(version: 1, onCreate: _createDatabase),
    );
  }

  /// Ensure the database is initialized before use.
  Future<Database> get database async {
    if (_db?.isOpen != true) await init();
    return _db!;
  }

  Future<String> _getDbPath() async {
    String path(Directory directory) => '${directory.path}/amt_credentials.db';
    if (_platform != 'linux') {
      return path(await getApplicationDocumentsDirectory());
    }

    // Minimal Linux profiles often have no XDG Documents directory. Keep
    // using a fallback database even if Documents is configured later.
    final support = path(await getApplicationSupportDirectory());
    if (await File(support).exists()) return support;
    try {
      return path(await getApplicationDocumentsDirectory());
    } on MissingPlatformDirectoryException {
      return support;
    }
  }

  Future<void> _createDatabase(Database db, int version) async {
    await db.execute('''
      CREATE TABLE credentials (
        id TEXT PRIMARY KEY,
        device_id TEXT NOT NULL UNIQUE,
        username TEXT NOT NULL,
        password_encrypted TEXT NOT NULL,
        cert_pem_encrypted TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE app_config (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');
  }

  // Credential reads can migrate a certificate. Serialize them with writers
  // and rotation so a stale row cannot be written back after a key switch.
  final _credentials = Pool(1);
  final _tokens = Pool(1);
  static const _active = 'credential_key_slot';

  Future<void> _writeVerified(String name, String value) async {
    await _secureStorage!.write(key: name, value: value);
    if (await _secureStorage!.read(key: name) != value) {
      throw StateError('Secure storage did not confirm the write.');
    }
  }

  Future<List<encrypt.Key>> _keys({bool rotate = false}) async {
    final slot = await getConfig(_active);
    if (slot != null &&
        !RegExp(r'^master_key_[0-9a-fA-F]{32}$').hasMatch(slot)) {
      throw StateError('Invalid credential key slot. Restore the database.');
    }
    final secure = await _secureStorage!.read(key: slot ?? 'master_key');
    final fallback =
        slot == null ? await getConfig('master_key_fallback') : null;
    final keys = <encrypt.Key>[];
    for (final encoded in {secure, fallback}.whereType<String>()) {
      try {
        final key = encrypt.Key.fromBase64(encoded);
        if (key.bytes.length != 32) throw const FormatException();
        keys.add(key);
      } catch (_) {
        throw StateError('Invalid credential key. Restore the matching key.');
      }
    }
    if (keys.isNotEmpty) {
      if (fallback != null || rotate) {
        // A read may already hold a snapshot of a pre-migration row. Keep
        // both source keys for this call only. All new writes use the new key.
        final next = await _replaceKey(keys);
        return [next, ...keys];
      }
      return keys;
    }
    if (slot != null || (await listDeviceIds()).isNotEmpty) {
      throw StateError('Credential key unavailable. Restore the original key.');
    }
    final key = encrypt.Key.fromSecureRandom(32);
    await _writeVerified('master_key', key.base64);
    return [key];
  }

  String _encrypt(String plaintext, encrypt.Key key) {
    final iv = encrypt.IV.fromSecureRandom(16);
    final cipher =
        encrypt.Encrypter(encrypt.AES(key, mode: encrypt.AESMode.gcm));
    return '${iv.base64}:${cipher.encrypt(plaintext, iv: iv).base64}';
  }

  String _decrypt(String sealed, List<encrypt.Key> keys) {
    final parts = sealed.split(':');
    if (parts.length == 2) {
      for (final key in keys) {
        try {
          final cipher =
              encrypt.Encrypter(encrypt.AES(key, mode: encrypt.AESMode.gcm));
          return cipher.decrypt(encrypt.Encrypted.fromBase64(parts.last),
              iv: encrypt.IV.fromBase64(parts.first));
        } catch (_) {
          // Some pre-migration databases used two different keys.
        }
      }
    }
    throw StateError(
        'Unreadable credential. Check the database and its matching key.');
  }

  /// Accept a single parseable X.509 PEM, never arbitrary failed ciphertext.
  bool _legacyCertificate(String value) {
    final pem = value.trim();
    const start = '-----BEGIN CERTIFICATE-----';
    const end = '-----END CERTIFICATE-----';
    if (!pem.startsWith(start) || !pem.endsWith(end)) return false;
    try {
      final der = base64Decode(pem
          .substring(start.length, pem.length - end.length)
          .replaceAll(RegExp(r'\s'), ''));
      SecurityContext()
          .setTrustedCertificatesBytes(Platform.isIOS ? der : utf8.encode(pem));
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> saveCredential(AmtCredential credential) =>
      _credentials.withResource(() async {
        final key = (await _keys()).first;
        final cert = credential.certPemEncrypted;
        await (await database).insert(
            'credentials',
            {
              'id': credential.deviceId,
              'device_id': credential.deviceId,
              'username': credential.username,
              'password_encrypted': _encrypt(credential.passwordEncrypted, key),
              'cert_pem_encrypted': cert == null ? null : _encrypt(cert, key),
              'created_at': credential.createdAt.toIso8601String(),
              'updated_at': credential.updatedAt.toIso8601String(),
            },
            conflictAlgorithm: ConflictAlgorithm.replace);
      });

  Future<String?> getPassword(String deviceId) =>
      _credentials.withResource(() async {
        final rows = await (await database).query('credentials',
            columns: ['password_encrypted'],
            where: 'device_id = ?',
            whereArgs: [deviceId]);
        if (rows.isEmpty) return null;
        return _decrypt(
            rows.first['password_encrypted'] as String, await _keys());
      });

  Future<AmtCredential?> getCredential(String deviceId) =>
      _credentials.withResource(() async {
        final db = await database;
        final rows = await db.query('credentials',
            where: 'device_id = ?', whereArgs: [deviceId]);
        if (rows.isEmpty) return null;
        final row = rows.first;
        final keys = await _keys();
        final password = _decrypt(row['password_encrypted'] as String, keys);
        final cert = row['cert_pem_encrypted'] as String?;
        String? pem;
        if (cert != null) {
          if (_legacyCertificate(cert)) {
            pem = cert;
            await db.update('credentials',
                {'cert_pem_encrypted': _encrypt(cert, keys.first)},
                where: 'device_id = ? AND cert_pem_encrypted = ?',
                whereArgs: [deviceId, cert]);
          } else {
            pem = _decrypt(cert, keys);
          }
        }
        return AmtCredential(
          deviceId: row['device_id'] as String,
          username: row['username'] as String,
          passwordEncrypted: password,
          certPemEncrypted: pem,
          createdAt: DateTime.parse(row['created_at'] as String),
          updatedAt: DateTime.parse(row['updated_at'] as String),
        );
      });

  /// Stage and verify a new OS key before atomically switching rows and the
  /// active slot. The previous OS key remains available for backup recovery.
  Future<void> rotateCredentialKey() => _credentials.withResource(() async {
        await _keys(rotate: true);
      });

  // Called only under _credentials. Fail the transaction on any unreadable
  // password or certificate, including those belonging to another device.
  Future<encrypt.Key> _replaceKey(List<encrypt.Key> old) async {
    final db = await database;
    final next = encrypt.Key.fromSecureRandom(32);
    final slot = 'master_key_${encrypt.IV.fromSecureRandom(16).base16}';
    await db.transaction((txn) async {
      for (final row in await txn.query('credentials')) {
        final password = _decrypt(row['password_encrypted'] as String, old);
        final cert = row['cert_pem_encrypted'] as String?;
        await txn.update(
            'credentials',
            {
              'password_encrypted': _encrypt(password, next),
              if (cert != null)
                'cert_pem_encrypted': _encrypt(
                    _legacyCertificate(cert) ? cert : _decrypt(cert, old),
                    next),
            },
            where: 'id = ?',
            whereArgs: [row['id']]);
      }
      // Don't leave a new OS entry for an unreadable store. A failure
      // to confirm this write rolls back every staged SQLite update.
      await _writeVerified(slot, next.base64);
      await txn.insert('app_config', {'key': _active, 'value': slot},
          conflictAlgorithm: ConflictAlgorithm.replace);
      await txn.delete('app_config',
          where: 'key = ?', whereArgs: ['master_key_fallback']);
    });
    return next;
  }

  /// List all stored device IDs
  Future<List<String>> listDeviceIds() async {
    final result =
        await (await database).query('credentials', columns: ['device_id']);
    return result.map((row) => row['device_id'] as String).toList();
  }

  /// Delete a credential
  Future<void> deleteCredential(String deviceId) =>
      _credentials.withResource(() async {
        await (await database).delete(
          'credentials',
          where: 'device_id = ?',
          whereArgs: [deviceId],
        );
      });

  /// Save app configuration (non-secret)
  Future<void> setConfig(String key, String value) async {
    await (await database).insert(
      'app_config',
      {'key': key, 'value': value},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Get app configuration
  Future<String?> getConfig(String key) async {
    final result = await (await database).query(
      'app_config',
      where: 'key = ?',
      whereArgs: [key],
    );
    if (result.isEmpty) return null;
    return result.first['value'] as String;
  }

  /// Get all app configuration entries whose key starts with [prefix],
  /// returned as `key -> value` pairs (prefix stripped from keys).
  Future<Map<String, String>> getConfigEntriesWithPrefix(String prefix) async {
    final result = await (await database).query('app_config');
    final entries = <String, String>{};
    for (final row in result) {
      final key = row['key'] as String;
      if (key.startsWith(prefix)) {
        entries[key.substring(prefix.length)] = row['value'] as String;
      }
    }
    return entries;
  }

  /// Delete an app configuration entry.
  Future<void> deleteConfig(String key) async {
    await (await database)
        .delete('app_config', where: 'key = ?', whereArgs: [key]);
  }

  /// Get relay server URL from config
  Future<String?> getRelayServerUrl() async {
    return getConfig('relay_server_url');
  }

  /// Set relay server URL
  Future<void> setRelayServerUrl(String url) async {
    await setConfig('relay_server_url', url);
  }

  /// Get relay auth token from config (sent as X-Relay-Token header).
  Future<String?> getRelayToken() => _tokens.withResource(() async {
        await init();
        final secure = await _secureStorage!.read(key: 'relay_auth_token');
        final legacy = await getConfig('relay_token');
        if (legacy == null) return secure;
        if (secure == null) await _writeVerified('relay_auth_token', legacy);
        // A secure token always wins, including after an interrupted migration.
        await deleteConfig('relay_token');
        return secure ?? legacy;
      });

  Future<void> setRelayToken(String token) => _tokens.withResource(() async {
        await init();
        if (token.isEmpty) {
          // Remove legacy first so a failed clear cannot resurrect it.
          await deleteConfig('relay_token');
          await _secureStorage!.delete(key: 'relay_auth_token');
        } else {
          await _writeVerified('relay_auth_token', token);
          await deleteConfig('relay_token');
        }
      });

  /// Get the pinned TLS certificate fingerprint (SHA-256, colon-separated hex)
  /// for a relay host (`host:port`), or null if not yet trusted.
  Future<String?> getRelayPin(String hostKey) async {
    return getConfig('relay_pin_$hostKey');
  }

  /// Persist a trust-on-first-use pin for a relay host.
  Future<void> setRelayPin(String hostKey, String fingerprint) async {
    await setConfig('relay_pin_$hostKey', fingerprint);
  }

  /// List all stored relay pins as `host:port -> fingerprint` pairs.
  Future<Map<String, String>> getRelayPins() async {
    final result = await (await database).query('app_config');
    final pins = <String, String>{};
    for (final row in result) {
      final key = row['key'] as String;
      if (key.startsWith('relay_pin_')) {
        pins[key.substring('relay_pin_'.length)] = row['value'] as String;
      }
    }
    return pins;
  }

  /// Remove the stored pin for a relay host (forces re-pinning on next contact).
  Future<void> deleteRelayPin(String hostKey) async {
    await (await database).delete('app_config',
        where: 'key = ?', whereArgs: ['relay_pin_$hostKey']);
  }

  /// Get the pinned TLS certificate fingerprint for an AMT device, or null.
  Future<String?> getDevicePin(String deviceId) async {
    return getConfig('device_pin_$deviceId');
  }

  /// Persist a trust-on-first-use pin for an AMT device's TLS certificate.
  Future<void> setDevicePin(String deviceId, String fingerprint) async {
    await setConfig('device_pin_$deviceId', fingerprint);
  }

  /// List all stored device pins as `deviceId -> fingerprint` pairs.
  Future<Map<String, String>> getDevicePins() async {
    final result = await (await database).query('app_config');
    final pins = <String, String>{};
    for (final row in result) {
      final key = row['key'] as String;
      if (key.startsWith('device_pin_')) {
        pins[key.substring('device_pin_'.length)] = row['value'] as String;
      }
    }
    return pins;
  }

  /// Remove the stored pin for an AMT device (forces re-pinning on next contact).
  Future<void> deleteDevicePin(String deviceId) async {
    await (await database).delete('app_config',
        where: 'key = ?', whereArgs: ['device_pin_$deviceId']);
  }

  /// Get the last-observed TLS certificate fingerprint for a device, or null.
  Future<String?> getDeviceCertFingerprint(String deviceId) async {
    return getConfig('device_cert_$deviceId');
  }

  /// Record the TLS certificate fingerprint observed for a device.
  Future<void> setDeviceCertFingerprint(
      String deviceId, String fingerprint) async {
    await setConfig('device_cert_$deviceId', fingerprint);
  }

  /// Headers for relay HTTP requests, including the auth token when set.
  Future<Map<String, String>> relayHeaders() async {
    final headers = <String, String>{'Content-Type': 'application/json'};
    final token = await getRelayToken();
    if (token != null && token.isNotEmpty) {
      headers['X-Relay-Token'] = token;
    }
    return headers;
  }
}
