import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../bridge/frb_generated.dart';
import '../models/device.dart';
import '../models/kvm_session.dart';
import '../providers/device_provider.dart';
import '../services/kvm_service.dart';
import '../services/storage_service.dart';

/// Provider for KVM session management
final kvmServiceProvider = Provider<KvmService>((ref) => KvmService());

final kvmSessionProvider = NotifierProvider<KvmSessionNotifier, KvmSession>(
  KvmSessionNotifier.new,
);

class KvmSessionNotifier extends Notifier<KvmSession> {
  KvmService? _kvmService;

  @override
  KvmSession build() => const KvmSession(
        sessionId: '',
        deviceId: '',
        state: KvmState.disconnected,
      );

  /// Start a KVM session for the given device.
  ///
  /// Uses a direct CIRA connection to the device when the Rust core is
  /// available (desktop mode); falls back to the relay server otherwise
  /// (mobile mode).
  Future<void> start(String deviceId) async {
    state = state.copyWith(state: KvmState.connecting);

    try {
      // Reuse the provider-managed KvmService instance: the KVM screen reads
      // decodedFrames from kvmServiceProvider, so creating a second service
      // here would leave the UI subscribed to a stream that never receives
      // frames (black screen).
      _kvmService = ref.read(kvmServiceProvider);
      final KvmSession session;
      if (RustLib.instance.initialized) {
        session = await _startDirect(deviceId, _kvmService!);
      } else {
        final relayUrl = await _getRelayServerUrl() ?? 'https://localhost:3001';
        session = await _kvmService!.startSession(deviceId, relayUrl);
      }
      state = session;
    } catch (e) {
      state = state.copyWith(state: KvmState.error);
      rethrow;
    }
  }

  /// Resolve device credentials and open a direct CIRA KVM stream.
  Future<KvmSession> _startDirect(String deviceId, KvmService service) async {
    final devices = ref.read(devicesProvider).devices;
    final AmtDevice? device =
        devices.where((d) => d.id == deviceId).firstOrNull;
    if (device == null) {
      throw Exception('Device $deviceId not found');
    }
    final storage = StorageService();
    await storage.init();
    final credential = await storage.getCredential(deviceId);
    final password = await storage.getPassword(deviceId);
    if (password == null) {
      throw Exception('No credentials found for device ${device.name}');
    }
    return service.startDirectSession(
      deviceId,
      host: device.ipAddress,
      username: credential?.username,
      password: password,
      useTls: device.useTls,
      certFingerprint: device.certFingerprint.isNotEmpty
          ? device.certFingerprint
          : await storage.getDeviceCertFingerprint(deviceId),
    );
  }

  /// Stop the current KVM session
  Future<void> stop() async {
    if (_kvmService != null && state.sessionId.isNotEmpty) {
      await _kvmService!.stopSession();
    }
    state = const KvmSession(
      sessionId: '',
      deviceId: '',
      state: KvmState.disconnected,
    );
  }

  /// Pause/resume the stream
  Future<void> togglePause() async {
    if (state.state == KvmState.connected) {
      state = state.copyWith(state: KvmState.paused);
    } else if (state.state == KvmState.paused) {
      state = state.copyWith(state: KvmState.connected);
    }
  }

  /// Get relay server URL from storage service
  Future<String?> _getRelayServerUrl() async {
    final storage = StorageService();
    await storage.init();
    return await storage.getRelayServerUrl();
  }
}
