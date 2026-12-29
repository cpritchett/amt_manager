import 'dart:io';
import 'package:amt_manager/bridge/frb_generated.dart';
import 'package:amt_manager/models/capabilities.dart';
import 'package:amt_manager/models/credential.dart';
import 'package:amt_manager/models/device.dart';
import 'package:amt_manager/providers/capability_provider.dart';
import 'package:amt_manager/providers/storage_provider.dart';
import 'package:amt_manager/services/storage_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';

class _Fixture extends Fake implements StorageService {
  @override
  Future<AmtCredential?> getCredential(String deviceId) async => AmtCredential(
      deviceId: deviceId,
      username: 'admin',
      passwordEncrypted: 'password',
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026));
}

// Optional loopback test. Start the documented amtsim revision and supply
// the full path to the matching native core built from this checkout.
void main() {
  final libraryPath = Platform.environment['AMT_TEST_CORE'];
  test('direct Rust bridge reads amtsim without inventing a SKU', () async {
    await RustLib.init(externalLibrary: ExternalLibrary.open(libraryPath!));
    final container = ProviderContainer(
        overrides: [storageProvider.overrideWithValue(_Fixture())]);
    addTearDown(container.dispose);
    final target = AmtDevice(
        id: 'fixture',
        name: 'Loopback',
        ipAddress: '127.0.0.1',
        httpPort: 26992,
        useTls: false,
        lastSeen: DateTime(2026));
    final subscription =
        container.listen(capabilitiesProvider(target), (previous, next) {});
    addTearDown(subscription.close);
    final caps = await container.read(capabilitiesProvider(target).future);
    expect(caps.profile, ManagementProfile.unknown);
    expect(caps.kvm, Availability.enabled);
    expect(caps.media, Availability.unknown);
    expect(caps.serial, Availability.unknown);
  }, skip: libraryPath == null ? 'Requires amtsim and AMT_TEST_CORE' : false);
}
