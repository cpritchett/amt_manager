import 'dart:convert';

import 'capabilities.dart';
import 'device.dart';

enum DeviceScope {
  all('All'),
  online('Online'),
  manual('Manual');

  const DeviceScope(this.label);
  final String label;
  bool matches(AmtDevice device) => switch (this) {
        DeviceScope.all => true,
        DeviceScope.online => device.isOnline,
        DeviceScope.manual => device.isManual,
      };
}

/// A saved view is a query, independent of the current devices and their state.
typedef InventoryFilters = ({
  DeviceScope scope,
  String query,
  ManagementProfile? profile,
  Availability? kvm,
});

const InventoryFilters allDevices =
    (scope: DeviceScope.all, query: '', profile: null, kvm: null);

extension InventoryView on InventoryFilters {
  String get summary => [
        if (scope != DeviceScope.all) scope.label,
        if (profile != null) profile!.label,
        if (kvm != null) kvm!.kvmLabel,
        if (query.trim().isNotEmpty) '“${query.trim()}”',
        if (scope == DeviceScope.all &&
            profile == null &&
            kvm == null &&
            query.trim().isEmpty)
          'All devices',
      ].join(' · ');

  Map<String, Object?> toJson() => {
        'scope': scope.name,
        'query': query,
        'profile': profile?.name,
        'kvm': kvm?.name,
      };
}

typedef SavedViews = Map<String, InventoryFilters>;

// Store the launch preference with its view in the same SQLite write.
// Older records have no marker and still open on All devices.
String encodeViews(SavedViews views, {String? defaultName}) =>
    jsonEncode(views.map((name, filters) => MapEntry(name, {
          ...filters.toJson(),
          if (name == defaultName) 'default': true,
        })));

({SavedViews views, String? defaultName}) decodeViews(String? raw) {
  if (raw == null) {
    return (views: <String, InventoryFilters>{}, defaultName: null);
  }
  final data = jsonDecode(raw) as Map<String, dynamic>;
  String? defaultName;
  final views = data.map((name, value) {
    final fields = value as Map<String, dynamic>;
    if (fields['default'] == true) defaultName ??= name;
    return MapEntry(name, (
      scope: DeviceScope.values.byName(fields['scope'] as String),
      query: fields['query'] as String,
      profile: fields['profile'] == null
          ? null
          : ManagementProfile.values.byName(fields['profile'] as String),
      kvm: fields['kvm'] == null
          ? null
          : Availability.values.byName(fields['kvm'] as String),
    ));
  });
  return (views: views, defaultName: defaultName);
}
