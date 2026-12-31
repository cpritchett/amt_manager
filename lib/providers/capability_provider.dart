import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pool/pool.dart';

import '../models/capabilities.dart';
import '../models/device.dart';
import '../services/amt_service.dart';
import '../services/capability_probe.dart';
import '../services/device_reads.dart';
import '../services/relay_trust.dart';
import '../services/storage_service.dart';
import 'device_provider.dart';
import 'storage_provider.dart';

final capabilityRelayProvider = Provider((ref) => RelayTrust.instance);
final capabilityReadsProvider =
    Provider<DeviceReads Function(AmtDevice, StorageService, RelayTrust)>(
  (ref) => DeviceReads.new,
);

// Cards and details share a request. Keep the result across row recycling
// without retaining removed records or reusing it for a new scan or edit.
final _observations = Provider((ref) => Expando<DeviceCapabilities>());
// Clear both the recycled-row observation and any live read before a
// user-requested check. Subscribing first would start two reads on cold rows.
void invalidateCapabilities(WidgetRef ref, AmtDevice device) {
  ref.read(_observations)[device] = null;
  ref.invalidate(capabilitiesProvider(device));
}

const maxCapabilityChecks = 3;
final _checks = Provider((ref) => Pool(maxCapabilityChecks));

final capabilitiesProvider = FutureProvider.autoDispose
    .family<DeviceCapabilities, AmtDevice>((ref, target) async {
  if (ref.watch(demoModeProvider)) return const DeviceCapabilities();

  final store = ref.watch(storageProvider);
  final trust = ref.watch(capabilityRelayProvider);
  final observations = ref.watch(_observations);
  final previous = observations[target];
  if (ref.isFirstBuild && previous != null) return previous;

  // Start the timeout only after admission. A fast scroll may have already
  // disposed the row by the time its slot becomes available.
  final slot = await ref.watch(_checks).request();
  if (!ref.mounted) {
    slot.release();
    return const DeviceCapabilities();
  }
  CapabilityProbe? probe;
  final cancelled = Completer<DeviceCapabilities>();
  final timer = Timer(const Duration(seconds: 12), () {
    cancelled.complete(probe?.observed ?? const DeviceCapabilities());
  });
  var active = true;
  final session = ref.watch(capabilityReadsProvider)(target, store, trust);
  void stop() {
    if (!active) return;
    active = false;
    timer.cancel();
    slot.release();
    if (!cancelled.isCompleted) cancelled.complete(const DeviceCapabilities());
    session.close();
  }

  ref.onDispose(stop);

  Future<DeviceCapabilities> check() async {
    final read = await session.open();
    if (read == null || !active) return const DeviceCapabilities();
    final scan = CapabilityProbe(read);
    probe = scan;
    final result = await scan.run();
    // Only a completed read with positive evidence survives row recycling.
    // A timeout may still display partial data to this one subscriber.
    if (active &&
        !cancelled.isCompleted &&
        ref.mounted &&
        (result.profile != ManagementProfile.unknown ||
            result.kvmState != Availability.unknown ||
            result.serial != Availability.unknown ||
            result.media != Availability.unknown)) {
      observations[target] = result;
    }
    return result;
  }

  DeviceCapabilities result;
  try {
    result = await Future.any([check(), cancelled.future]);
  } on CertificatePinRequiredException {
    // Never cache a certificate mismatch so refreshing after re-pinning re-probes.
    result = const DeviceCapabilities(certificateReviewRequired: true);
  } catch (_) {
    // Never display a raw transport error or treat it as proof of absence.
    result = probe?.observed ?? const DeviceCapabilities();
  } finally {
    stop();
  }
  return result;
});
