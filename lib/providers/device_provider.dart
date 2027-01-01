import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'inventory_cache.dart';
import '../models/device.dart';
import '../services/amt_service.dart';
import '../services/discovery_service.dart';
import '../services/discovery_run.dart';
import '../services/manual_device_service.dart';
import '../services/recovery.dart';
import '../services/storage_service.dart';

/// Only the standalone demo entry point overrides this flag.
final demoModeProvider = Provider<bool>((ref) => false);

final discoveryProvider = Provider((ref) => DiscoveryService());

/// Provider for the list of discovered AMT devices
final devicesProvider = NotifierProvider<DevicesNotifier, DevicesState>(
  DevicesNotifier.new,
);

class DevicesState {
  final List<AmtDevice> devices;
  final bool isLoading;
  final DiscoveryStage stage;
  final String? error;
  final String? failedScan;

  const DevicesState({
    this.devices = const [],
    this.isLoading = false,
    this.stage = DiscoveryStage.preparing,
    this.error,
    this.failedScan,
  });

  DevicesState copyWith({
    List<AmtDevice>? devices,
    bool? isLoading,
    DiscoveryStage? stage,
    String? error,
    bool clearError = false,
    String? failedScan,
  }) {
    return DevicesState(
      devices: devices ?? this.devices,
      isLoading: isLoading ?? this.isLoading,
      stage: stage ?? this.stage,
      failedScan: clearError
          ? null
          : error == null
              ? this.failedScan
              : failedScan,
      error: clearError ? null : error ?? this.error,
    );
  }
}

class DevicesNotifier extends Notifier<DevicesState> {
  DevicesNotifier(
      {AmtService? service,
      ManualDeviceService? manual,
      StorageService? storage})
      : _amtService = service ?? AmtService(),
        _manualDevices = manual ?? ManualDeviceService(),
        _storage = storage ?? StorageService();

  final AmtService _amtService;
  final ManualDeviceService _manualDevices;
  final StorageService _storage;
  Set<String>? _removedDuringLoad;
  static const _orderKey = 'device_order';
  static const _deletedKey = 'deleted_discovered_devices';

  DiscoveryRun? _active;

  @override
  DevicesState build() {
    final removed = _removedDuringLoad = <String>{};
    Future.microtask(() async {
      if (!ref.mounted) return;
      try {
        final manual = await _manualDevices.loadDevices();
        final ordered = await _applySavedOrder(manual);
        if (!ref.mounted ||
            !identical(removed, _removedDuringLoad) ||
            state.isLoading) {
          return;
        }
        final current = {for (final d in state.devices) d.id: d};
        state = state.copyWith(devices: [
          for (final saved in ordered)
            if (!removed.contains(saved.id)) current.remove(saved.id) ?? saved,
          ...current.values,
        ]);
      } catch (_) {
        if (ref.mounted) {
          state = state.copyWith(error: 'Could not load saved devices.');
        }
      } finally {
        if (identical(removed, _removedDuringLoad)) _removedDuringLoad = null;
      }
    });
    return const DevicesState();
  }

  // Keep the slot until cancellation finishes, including late relay responses.
  void discardScan() {
    final run = _active;
    if (run == null || run.cancelled) return;
    run.cancel();
    state = state.copyWith(isLoading: false);
  }

  Future<void> refresh({String? range, String? relay}) async {
    if (_active != null) {
      if (_active!.cancelled) {
        state = state.copyWith(
            error: 'Previous scan is finishing. Try again shortly.');
      }
      return;
    }
    final run = DiscoveryRun((stage) {
      if (ref.mounted) state = state.copyWith(stage: stage);
    });
    _active = run;
    final removeListener = ref.onDispose(run.cancel);
    state = state.copyWith(
        isLoading: true, stage: DiscoveryStage.preparing, clearError: true);
    try {
      final devices = await ref
          .read(discoveryProvider)
          .discover(range: range, relay: relay, run: run);
      if (!ref.mounted || run.cancelled) return;
      run.stage(DiscoveryStage.saving);
      final manual = await _manualDevices.loadDevices();
      final deleted = (await _loadDeletedIds()).toSet();
      final ordered = await _applySavedOrder(mergeDevices(
          discovered: devices.where((d) => !deleted.contains(d.id)),
          manual: manual));
      if (!ref.mounted || run.cancelled) return;
      state = state.copyWith(devices: ordered, isLoading: false);
    } catch (e) {
      if (!ref.mounted || run.cancelled) return;
      state = state.copyWith(
          isLoading: false,
          error: Failure.from(e).message,
          failedScan: range ?? '');
    } finally {
      removeListener();
      if (identical(_active, run)) _active = null;
    }
  }

  static List<AmtDevice> mergeDevices({
    required Iterable<AmtDevice> discovered,
    required List<AmtDevice> manual,
  }) {
    final byId = {for (final d in discovered) d.id: d};
    final merged = <AmtDevice>[];
    for (final saved in manual) {
      final observed = byId.remove(saved.id);
      merged.add(saved.copyWith(
          isOnline: observed?.isOnline == true &&
              observed?.ipAddress == saved.ipAddress &&
              observed?.managementPort == saved.managementPort &&
              observed?.useTls == saved.useTls));
    }
    merged.addAll(byId.values);
    merged.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return merged;
  }

  Future<List<String>> _loadDeletedIds() async {
    final value = await _storage.getConfig(_deletedKey);
    if (value == null || value.isEmpty) return [];
    return value.split(',').where((id) => id.isNotEmpty).toList();
  }

  Future<List<AmtDevice>> _applySavedOrder(List<AmtDevice> devices) async {
    final value = await _storage.getConfig(_orderKey);
    if (value == null || value.isEmpty) return devices;
    final order = value.split(',');
    final byId = {for (final device in devices) device.id: device};
    final ordered = <AmtDevice>[];
    for (final id in order) {
      final device = byId.remove(id);
      if (device != null) ordered.add(device);
    }
    ordered.addAll(byId.values);
    return ordered;
  }

  Future<void> _saveOrder() async {
    if (!ref.mounted || (_removedDuringLoad != null && state.devices.isEmpty)) {
      return;
    }
    await _storage.setConfig(
      _orderKey,
      state.devices.map((d) => d.id).join(','),
    );
  }

  Future<void> reorderDevice(int oldIndex, int newIndex) async {
    final devices = [...state.devices];
    if (oldIndex < 0 ||
        oldIndex >= devices.length ||
        newIndex < 0 ||
        newIndex >= devices.length) {
      return;
    }
    final device = devices.removeAt(oldIndex);
    devices.insert(newIndex, device);
    state = state.copyWith(devices: devices);
    await _saveOrder();
  }

  Future<AmtDevice> updateDevice(AmtDevice device) async {
    discardScan();
    // Preserve the 'manual' tag: callers may build a fresh AmtDevice without
    // it, and the card UI renders tags from this list.
    final tags = device.tags.contains('manual')
        ? device.tags
        : [...device.tags, 'manual'];
    final editable = device.copyWith(isManual: true, tags: tags);
    await _manualDevices.updateDevice(editable);
    if (!ref.mounted) return editable;
    ref.read(inventoryCacheProvider).forget(device.id);
    final devices = state.devices
        .map((existing) => existing.id == device.id ? editable : existing)
        .toList();
    state = state.copyWith(devices: devices);
    await _saveOrder();
    return editable;
  }

  /// Add a device manually by IP address or hostname (MeshCommander-style).
  /// Returns the added device, or throws when the input is invalid.
  Future<AmtDevice> addManualDevice({
    required String host,
    String? registeredId,
    String amtVersion = '',
    String manufacturer = 'Intel',
    String model = 'AMT Device',
    String serialNumber = '',
    String managementMode = 'out-of-band',
    String uuid = '',
    String macAddress = '',
    String? name,
    int httpsPort = 16993,
    bool useTls = true,
  }) async {
    discardScan();
    final error = ManualDeviceService.validateHost(host);
    if (error != null) throw Exception(error);
    final device = await _manualDevices.addDevice(
      registeredId: registeredId,
      amtVersion: amtVersion,
      manufacturer: manufacturer,
      model: model,
      serialNumber: serialNumber,
      managementMode: managementMode,
      uuid: uuid,
      macAddress: macAddress,
      host: host,
      name: name,
      httpsPort: httpsPort,
      useTls: useTls,
    );
    if (!ref.mounted) return device;
    final existing = state.devices.where((d) => d.id != device.id).toList()
      ..add(device);
    existing
        .sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    state = state.copyWith(devices: existing);
    return device;
  }

  /// Connection status is local to this session, never saved as a live check.
  void markOnline(String id) {
    state = state.copyWith(
      devices: [
        for (final d in state.devices)
          d.id == id ? d.copyWith(isOnline: true) : d
      ],
      clearError: true,
    );
  }

  /// Connect to a device and verify credentials.
  ///
  /// [overrideUsername]/[overridePassword] pass credentials directly, for
  /// callers (like the add-device dialog) that have them before anything is
  /// persisted to storage.
  ///
  /// Returns `true` on success. On failure the error message is stored in
  /// `state.error`; a [CertificatePinRequiredException] is rethrown so the
  /// caller can navigate to the certificate confirmation page.
  Future<bool> connectToDevice(
    AmtDevice device, {
    String? overrideUsername,
    String? overridePassword,
  }) async {
    try {
      final result = await _amtService.connect(
        device,
        overrideUsername: overrideUsername,
        overridePassword: overridePassword,
      );
      if (ref.mounted && result) {
        markOnline(device.id);
      }
      return result;
    } on CertificatePinRequiredException {
      // Let the UI route to the certificate details page instead of
      // swallowing this into a generic connection error.
      rethrow;
    } catch (e) {
      if (ref.mounted) state = state.copyWith(error: Failure.from(e).message);
      return false;
    }
  }

  /// Remove a device from the list. Manual devices are also removed from
  /// persistent storage. Discovered IDs stay hidden across later scans.
  Future<void> removeDevice(String deviceId) async {
    discardScan();
    ref.read(inventoryCacheProvider).forget(deviceId);
    _removedDuringLoad?.add(deviceId);
    final known = state.devices.where((d) => d.id == deviceId).firstOrNull;
    final updated = state.devices.where((d) => d.id != deviceId).toList();
    state = state.copyWith(devices: updated);
    // A pending load can still hold a saved row the UI hasn't seen yet.
    if (known == null || known.isManual) {
      await _manualDevices.removeDevice(deviceId);
    } else {
      final deleted = await _loadDeletedIds();
      if (!deleted.contains(deviceId)) deleted.add(deviceId);
      await _storage.setConfig(_deletedKey, deleted.join(','));
    }
    await _saveOrder();
  }
}

/// Provider for the currently selected device
final selectedDeviceProvider =
    NotifierProvider<SelectedDeviceNotifier, AmtDevice?>(
  SelectedDeviceNotifier.new,
);

/// Provider for filtering devices by search text
final searchQueryProvider = NotifierProvider<SearchQueryNotifier, String>(
  SearchQueryNotifier.new,
);

/// Filtered device list based on search query
final filteredDevicesProvider = Provider<List<AmtDevice>>((ref) {
  final devices = ref.watch(devicesProvider).devices;
  final query = ref.watch(searchQueryProvider).trim().toLowerCase();

  if (query.isEmpty) return devices;
  return devices.where((d) {
    return d.name.toLowerCase().contains(query) ||
        d.ipAddress.toLowerCase().contains(query) ||
        d.model.toLowerCase().contains(query) ||
        d.amtVersion.toLowerCase().contains(query) ||
        d.tags.any((t) => t.toLowerCase().contains(query));
  }).toList();
});

class SelectedDeviceNotifier extends Notifier<AmtDevice?> {
  @override
  AmtDevice? build() => null;

  void select(AmtDevice? device) {
    state = device;
  }
}

class SearchQueryNotifier extends Notifier<String> {
  @override
  String build() => '';

  void setQuery(String value) {
    state = value;
  }
}
