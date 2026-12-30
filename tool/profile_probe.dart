// Separate test entrypoint. Never shipped by lib/main.dart.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:amt_manager/models/credential.dart';
import 'package:amt_manager/main.dart' show initializeNativeCore;
import 'package:amt_manager/services/storage_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

const _profileSlot = 'amt_disposable_probe_v1';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!const bool.fromEnvironment('DISPOSABLE_PROFILE')) {
    throw StateError('Requires a disposable simulator or test account');
  }
  final dir = await getApplicationDocumentsDirectory();
  final report = File('${dir.path}/amt-probe-result');
  String status = 'core';
  try {
    if (!await initializeNativeCore()) throw StateError('Missing core');
    status = 'database';
    final store = StorageService();
    const secure = FlutterSecureStorage();
    await store.init();
    final marker = await store.getConfig(_profileSlot);
    status = 'keyring-read';
    if (marker == null) {
      if (await secure.read(key: _profileSlot) != null) {
        throw StateError('Used profile');
      }
      final random = Random.secure();
      final sample =
          base64Encode(List.generate(24, (_) => random.nextInt(256)));
      status = 'keyring-write';
      await secure.write(key: _profileSlot, value: sample);
      if (await secure.read(key: _profileSlot) != sample) {
        throw StateError('Write failed');
      }
      status = 'save';
      await store.setConfig(_profileSlot, sample);
      status = 'created';
    } else {
      try {
        final saved = await secure.read(key: _profileSlot);
        status = saved == marker ? 'retained' : 'mismatch';
      } on PlatformException catch (error) {
        if (error.code != 'SessionBusUnavailable') rethrow;
        // A failed read must never turn into an empty store or permit writes.
        try {
          await secure.write(key: _profileSlot, value: 'unexpected');
          status = 'failed-write-accepted';
        } on PlatformException catch (writeError) {
          if (writeError.code != 'SessionBusUnavailable') rethrow;
          status = 'unavailable';
        }
      }
    }
    if ((Platform.isAndroid || Platform.isIOS) &&
        const bool.fromEnvironment('PROFILE_UPGRADE')) {
      status = await checkUpgrade(store, status, marker);
    }
    await (await store.database).close();
  } catch (_) {
    // Keep plugin diagnostics and paths out of reports.
    status = 'failed-$status';
  }
  final tmp = File('${report.path}.tmp');
  await tmp.writeAsString(status, flush: true);
  await tmp.rename(report.path);
  if (Platform.isLinux) exit(status.startsWith('failed') ? 1 : 0);
}

// Only the disposable two-build test seeds a synthetic credential. Never
// rotate a profile containing other rows, even when the marker is present.
Future<String> checkUpgrade(
    StorageService store, String status, String? marker) async {
  const id = 'profile-probe.invalid';
  const upgrade = bool.fromEnvironment('ROTATE_PROFILE');
  final ids = await store.listDeviceIds();
  if (status == 'created' && !upgrade && ids.isEmpty) {
    final now = DateTime.now().toUtc();
    final sample = (await store.getConfig(_profileSlot))!;
    await store.saveCredential(AmtCredential(
        deviceId: id,
        username: 'fixture',
        passwordEncrypted: sample,
        createdAt: now,
        updatedAt: now));
    return await store.getPassword(id) == sample ? 'created' : 'failed-seed';
  }
  if (status != 'retained' ||
      marker == null ||
      ids.length != 1 ||
      ids.single != id ||
      await store.getPassword(id) != marker) {
    return 'failed-restore';
  }
  final slot = await store.getConfig('credential_key_slot');
  if (!upgrade) return slot == null ? 'retained' : 'failed-version';
  if (slot != null) return 'reopened';
  await store.rotateCredentialKey();
  if (await store.getConfig('credential_key_slot') == null ||
      await store.getPassword(id) != marker) {
    return 'failed-rotation';
  }
  return 'upgraded';
}
