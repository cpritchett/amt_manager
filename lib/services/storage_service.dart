import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:sqflite/sqflite.dart';
import 'package:path_provider/path_provider.dart';
import 'package:encrypt/encrypt.dart' as encrypt;
import '../models/credential.dart';

/// Service for managing encrypted credential storage
class StorageService {
  static final StorageService _instance = StorageService._internal();
  factory StorageService() => _instance;
  StorageService._internal();

  FlutterSecureStorage? _secureStorage;
  Database? _db;

  /// Initialize secure storage and database (idempotent)
  Future<void> init() async {
    if (_db != null) return;
    _secureStorage = const FlutterSecureStorage();
    final dbPath = await _getDbPath();
    _db = await openDatabase(dbPath, version: 1, onCreate: _createDatabase);
  }

  /// Ensure the database is initialized before use.
  Future<Database> get database async {
    if (_db == null) await init();
    return _db!;
  }

  Future<String> _getDbPath() async {
    final directory = await getApplicationDocumentsDirectory();
    return '${directory.path}/amt_credentials.db';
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

  /// Get or create the master encryption key from OS keychain
  Future<encrypt.Key> _getMasterKey() async {
    try {
      String? keyString = await _secureStorage?.read(key: 'master_key');
      if (keyString != null) {
        return encrypt.Key.fromBase64(keyString);
      }

      final key = encrypt.Key.fromSecureRandom(32);
      await _secureStorage?.write(
        key: 'master_key',
        value: key.base64,
      );
      return key;
    } catch (_) {
      // Some unsigned/debug macOS builds do not grant Keychain access.
      // Keep the app usable and persist the key in app config as a fallback.
      final existing = await getConfig('master_key_fallback');
      if (existing != null && existing.isNotEmpty) {
        return encrypt.Key.fromBase64(existing);
      }
      final key = encrypt.Key.fromSecureRandom(32);
      await setConfig('master_key_fallback', key.base64);
      return key;
    }
  }

  /// Encrypt plaintext with AES-256-GCM
  Future<String> _encrypt(String plaintext) async {
    final key = await _getMasterKey();
    final iv = encrypt.IV.fromSecureRandom(16);
    final encrypter =
        encrypt.Encrypter(encrypt.AES(key, mode: encrypt.AESMode.gcm));
    final encrypted = encrypter.encrypt(plaintext, iv: iv);
    // Store IV + ciphertext as base64
    return '${iv.base64}:${encrypted.base64}';
  }

  /// Decrypt ciphertext with AES-256-GCM
  Future<String> _decrypt(String ciphertextWithIv) async {
    final key = await _getMasterKey();
    final parts = ciphertextWithIv.split(':');
    if (parts.length != 2) throw Exception('Invalid encrypted format');

    final iv = encrypt.IV.fromBase64(parts[0]);
    final encrypted = encrypt.Encrypted.fromBase64(parts[1]);
    final encrypter =
        encrypt.Encrypter(encrypt.AES(key, mode: encrypt.AESMode.gcm));
    return encrypter.decrypt(encrypted, iv: iv);
  }

  /// Save a credential for an AMT device
  Future<void> saveCredential(AmtCredential credential) async {
    final encryptedPassword = await _encrypt(credential.passwordEncrypted);
    String? encryptedCert;
    if (credential.certPemEncrypted != null) {
      encryptedCert = await _encrypt(credential.certPemEncrypted!);
    }

    await (await database).insert(
        'credentials',
        {
          'id': credential.deviceId,
          'device_id': credential.deviceId,
          'username': credential.username,
          'password_encrypted': encryptedPassword,
          'cert_pem_encrypted': encryptedCert,
          'created_at': credential.createdAt.toIso8601String(),
          'updated_at': credential.updatedAt.toIso8601String(),
        },
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  /// Get a decrypted password for a device
  Future<String?> getPassword(String deviceId) async {
    final result = await (await database).query(
      'credentials',
      where: 'device_id = ?',
      whereArgs: [deviceId],
    );

    if (result.isEmpty) return null;

    final encryptedPassword = result.first['password_encrypted'] as String;
    return _decrypt(encryptedPassword);
  }

  /// Get full credential object for a device
  Future<AmtCredential?> getCredential(String deviceId) async {
    final result = await (await database).query(
      'credentials',
      where: 'device_id = ?',
      whereArgs: [deviceId],
    );

    if (result.isEmpty) return null;

    final row = result.first;
    final encryptedPassword = row['password_encrypted'] as String;
    final password = await _decrypt(encryptedPassword);

    // Decrypt the certificate too — it is stored encrypted like the password.
    String? certPem;
    final encryptedCert = row['cert_pem_encrypted'] as String?;
    if (encryptedCert != null) {
      try {
        certPem = await _decrypt(encryptedCert);
      } catch (_) {
        // Legacy rows may hold plaintext PEM; pass through unchanged.
        certPem = encryptedCert;
      }
    }

    return AmtCredential(
      deviceId: row['device_id'] as String,
      username: row['username'] as String,
      passwordEncrypted: password,
      certPemEncrypted: certPem,
      createdAt: DateTime.parse(row['created_at'] as String),
      updatedAt: DateTime.parse(row['updated_at'] as String),
    );
  }

  /// List all stored device IDs
  Future<List<String>> listDeviceIds() async {
    final result =
        await (await database).query('credentials', columns: ['device_id']);
    return result.map((row) => row['device_id'] as String).toList();
  }

  /// Delete a credential
  Future<void> deleteCredential(String deviceId) async {
    await (await database).delete(
      'credentials',
      where: 'device_id = ?',
      whereArgs: [deviceId],
    );
  }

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
  Future<String?> getRelayToken() async {
    await init();
    final secureToken = await _secureStorage?.read(key: 'relay_auth_token');
    if (secureToken != null) {
      return secureToken;
    }

    final legacyToken = await getConfig('relay_token');
    if (legacyToken != null) {
      await _secureStorage?.write(key: 'relay_auth_token', value: legacyToken);
      await (await database).delete(
        'app_config',
        where: 'key = ?',
        whereArgs: ['relay_token'],
      );
    }
    return legacyToken;
  }

  /// Set relay auth token
  Future<void> setRelayToken(String token) async {
    await init();
    if (token.isEmpty) {
      await _secureStorage?.delete(key: 'relay_auth_token');
    } else {
      await _secureStorage?.write(key: 'relay_auth_token', value: token);
    }
    await (await database).delete(
      'app_config',
      where: 'key = ?',
      whereArgs: ['relay_token'],
    );
  }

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
