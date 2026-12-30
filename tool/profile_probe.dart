// Separate test entrypoint. Never shipped by lib/main.dart.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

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
