import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/device.dart';
import '../services/discovery_service.dart';
import '../services/manual_device_service.dart';
import '../services/amt_service.dart';
import '../services/storage_service.dart';

/// Only the standalone demo entry point overrides this flag.
final demoModeProvider = Provider<bool>((ref) => false);

/// Provider for the list of discovered AMT devices
final devicesProvider = NotifierProvider<DevicesNotifier, DevicesState>(
  DevicesNotifier.new,
);

class DevicesState {
  final List<AmtDevice> devices;
  final bool isLoading;
  final String? error;

  const DevicesState({
    this.devices = const [],
    this.isLoading = false,
    this.error,
  });

  DevicesState copyWith({
    List<AmtDevice>? devices,
    bool? isLoading,
    String? error,
    bool clearError = false,
  }) {
    return DevicesState(
      devices: devices ?? this.devices,
      isLoading: isLoading ?? this.isLoading,
      error: clearError ? null : error ?? this.error,
    );
  }
}

class DevicesNotifier extends Notifier<DevicesState> {
  final _discovery = DiscoveryService();
  final _amtService = AmtService();
  final _manualDevices = ManualDeviceService();
  final _storage = StorageService();
  static const _orderKey = 'device_order';
  static const _deletedKey = 'deleted_discovered_devices';

  @override
  DevicesState build() {
    // Auto-discover on init. Riverpod notifiers must not touch state in the
    // constructor, so kick off discovery from build() instead. Manually added
    // devices are shown right away so the list stays populated during the
    // initial scan, just like it does during a refresh.
    Future.microtask(() async {
      final manual = await _manualDevices.loadDevices();
      if (!ref.mounted) return;
      if (manual.isNotEmpty) {
        state = state.copyWith(
          devices: await _applySavedOrder(manual),
        );
      }
      await _discover();
    });
    return const DevicesState();
  }

  /// Trigger device discovery
  Future<void> _discover({String? range}) async {
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      final devices = await _discovery.discover(range: range);
      if (!ref.mounted) return; // provider disposed while discovering
      // Manually added devices survive scans and take precedence over a
      // discovered entry for the same host (same stable id).
      final manual = await _manualDevices.loadDevices();
      if (!ref.mounted) return;
      final deletedIds = await _loadDeletedIds();
      final discovered =
          devices.where((d) => !deletedIds.contains(d.id)).toList();
      state = state.copyWith(
        devices: await _applySavedOrder(
          _mergeDevices(discovered: discovered, manual: manual),
        ),
        isLoading: false,
      );
    } catch (e) {
      if (!ref.mounted) return;
      // Keep the current list visible on failure (like refresh does via the
      // cache fallback) and surface the error alongside it.
      if (state.devices.isEmpty) {
        // Return cached devices if available
        final cached = _discovery.cachedDevices;
        if (cached.isNotEmpty) {
          state = state.copyWith(devices: cached, isLoading: false);
        } else {
          state = state.copyWith(
            isLoading: false,
            error: e.toString(),
          );
        }
      } else {
        state = state.copyWith(isLoading: false, error: e.toString());
      }
    }
  }

  /// Merge discovered and manually added devices, de-duplicating by id with
  /// manual entries winning so user edits (name, port) are preserved.
  List<AmtDevice> _mergeDevices({
    required List<AmtDevice> discovered,
    required List<AmtDevice> manual,
  }) {
    final manualIds = manual.map((d) => d.id).toSet();
    final byId = {for (final d in discovered) d.id: d};
    final merged = <AmtDevice>[
      ...discovered.where((d) => !manualIds.contains(d.id)),
      for (final d in manual)
        d.copyWith(
            isOnline: byId[d.id]?.isOnline == true &&
                byId[d.id]?.ipAddress == d.ipAddress &&
                byId[d.id]?.managementPort == d.managementPort),
    ];
    merged.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return merged;
  }

  /// Refresh device list
  Future<void> refresh({String? range}) async {
    _discovery.clearCache();
    await _discover(range: range);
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
    // Preserve the 'manual' tag: callers may build a fresh AmtDevice without
    // it, and the card UI renders tags from this list.
    final tags = device.tags.contains('manual')
        ? device.tags
        : [...device.tags, 'manual'];
    final editable = device.copyWith(isManual: true, tags: tags);
    await _manualDevices.updateDevice(editable);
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
    String? name,
    int httpsPort = 16993,
    bool useTls = true,
  }) async {
    final error = ManualDeviceService.validateHost(host);
    if (error != null) throw Exception(error);
    final device = await _manualDevices.addDevice(
      host: host,
      name: name,
      httpsPort: httpsPort,
      useTls: useTls,
    );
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
      if (result) {
        markOnline(device.id);
      }
      return result;
    } on CertificatePinRequiredException {
      // Let the UI route to the certificate details page instead of
      // swallowing this into a generic connection error.
      rethrow;
    } catch (e) {
      state = state.copyWith(error: 'Connection failed: $e');
      return false;
    }
  }

  /// Remove a device from the list. Manual devices are also removed from
  /// persistent storage; discovered devices reappear on the next scan.
  Future<void> removeDevice(String deviceId) async {
    final isManual = state.devices.any((d) => d.id == deviceId && d.isManual);
    final updated = state.devices.where((d) => d.id != deviceId).toList();
    state = state.copyWith(devices: updated);
    if (isManual) {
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
