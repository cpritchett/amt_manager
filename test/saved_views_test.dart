import 'package:amt_manager/demo.dart';
import 'package:amt_manager/main.dart';
import 'package:amt_manager/models/capabilities.dart';
import 'package:amt_manager/models/device.dart';
import 'package:amt_manager/models/inventory_view.dart';
import 'package:amt_manager/providers/capability_provider.dart';
import 'package:amt_manager/providers/device_provider.dart';
import 'package:amt_manager/providers/storage_provider.dart';
import 'package:amt_manager/services/storage_service.dart';
import 'package:amt_manager/widgets/device_card.dart';
import 'package:amt_manager/widgets/saved_views.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Store extends Fake implements StorageService {
  String? raw;
  bool fail = false;
  int reads = 0;

  @override
  Future<String?> getConfig(String key) async {
    reads++;
    return raw;
  }

  @override
  Future<void> setConfig(String key, String value) async {
    if (fail) throw StateError('private data');
    raw = value;
  }
}

class _Devices extends DevicesNotifier {
  _Devices(this.generation);
  final int generation;

  @override
  DevicesState build() => DevicesState(devices: [
        for (final name in ['Lab $generation', 'Lab offline', 'Other'])
          AmtDevice(
              id: name,
              name: name,
              ipAddress: 'example.invalid',
              isOnline: name != 'Lab offline',
              lastSeen: DateTime(2026)),
      ]);
}

Future<void> _boot(WidgetTester t, _Store store, {int generation = 1}) async {
  await t.pumpWidget(const SizedBox());
  await t.pumpWidget(ProviderScope(overrides: [
    devicesProvider.overrideWith(() => _Devices(generation)),
    storageProvider.overrideWithValue(store),
    capabilitiesProvider.overrideWith((ref, target) async =>
        const DeviceCapabilities(
            profile: ManagementProfile.amt, kvmState: Availability.enabled)),
  ], child: const AmtManagerApp()));
  await t.pumpAndSettle();
}

Future<void> tap(WidgetTester t, Finder finder) async {
  if (finder.hitTestable().evaluate().isEmpty) {
    await t.ensureVisible(finder);
    await t.pumpAndSettle();
  }
  await t.tap(finder);
  await t.pumpAndSettle();
}

Future<void> menu(WidgetTester t, String action) async {
  await tap(t, find.byType(SavedViewsButton));
  await tap(t, find.widgetWithText(MenuItemButton, action));
}

Future<void> submit(WidgetTester t, String name) async {
  await t.enterText(find.byType(TextFormField), name);
  await tap(t, find.text('Save'));
}

void main() {
  testWidgets('restart restores all four filters against the latest inventory',
      (t) async {
    final store = _Store();
    t.view.physicalSize = const Size(1140, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await _boot(t, store);
    await tap(t, find.text('Online  2'));
    await tap(t, find.byTooltip('Filter by management profile'));
    await tap(t, find.widgetWithText(MenuItemButton, 'Intel AMT'));
    await tap(t, find.byTooltip('Filter by KVM availability'));
    await tap(t, find.widgetWithText(MenuItemButton, 'KVM enabled'));
    await t.enterText(find.byType(TextField), ' Lab ');
    await t.pumpAndSettle();
    await tap(t, find.text('Save view'));
    await submit(t, '  Console lab  ');
    expect(store.reads, 1);
    expect(decodeViews(store.raw), {
      'Console lab': (
        scope: DeviceScope.online,
        profile: ManagementProfile.amt,
        kvm: Availability.enabled,
        query: ' Lab '
      ),
    });
    expect(store.raw, isNot(contains('example.invalid')));
    await _boot(t, store, generation: 2);
    expect(find.byType(DeviceCard), findsNWidgets(3));
    await menu(t, 'Console lab');
    expect(find.text('Lab 2'), findsOneWidget);
    expect(find.byType(DeviceCard), findsOneWidget);
    expect(
        t.widget<TextField>(find.byType(TextField)).controller!.text, ' Lab ');
    await menu(t, 'All devices');
    expect(find.byType(DeviceCard), findsNWidgets(3));
    expect(find.text('Saved views'), findsOneWidget);
  });

  testWidgets(
      'demo switches views, updates only explicitly, renames and confirms deletion',
      (t) async {
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(const OfflineDemo());
    await t.pumpAndSettle();
    await tap(t, find.text('Manual  2'));
    await tap(t, find.text('Save view'));
    expect(find.text('Available until you close the demo.'), findsOneWidget);
    await submit(t, 'Manual hosts');
    await tap(t, find.text('Online  4'));
    await menu(t, 'Save as new view…');
    await submit(t, '   ');
    expect(find.text('Enter a name.'), findsOneWidget);
    await submit(t, ' manual HOSTS ');
    expect(find.text('This name is already in use.'), findsOneWidget);
    await submit(t, 'Online hosts');
    await menu(t, 'Manual hosts');
    expect(find.text('Workshop'), findsOneWidget);
    await t.enterText(find.byType(TextField), 'nuc');
    await t.pumpAndSettle();
    await menu(t, 'Online hosts');
    expect(find.text('Atlas'), findsOneWidget);
    await menu(t, 'Manual hosts');
    expect(find.text('Workshop'), findsOneWidget);
    await t.enterText(find.byType(TextField), 'nuc');
    await t.pumpAndSettle();
    await menu(t, 'Update view…');
    await tap(t, find.text('Save'));
    await menu(t, 'Rename view…');
    await submit(t, 'Media');
    await menu(t, 'Online hosts');
    await menu(t, 'Media');
    expect(find.byType(DeviceCard), findsOneWidget);
    expect(find.text('Nightingale'), findsOneWidget);
    await menu(t, 'Delete view…');
    await tap(t, find.text('Cancel'));
    await menu(t, 'Delete view…');
    await tap(t, find.text('Delete'));
    expect(find.text('Nightingale'), findsOneWidget);
    await tap(t, find.byType(SavedViewsButton));
    expect(find.widgetWithText(MenuItemButton, 'Media'), findsNothing);
    expect(find.widgetWithText(MenuItemButton, 'Online hosts'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await t.pumpWidget(const OfflineDemo());
    await t.pumpAndSettle();
    expect(find.text('Save view'), findsOneWidget);
  });

  testWidgets('long view names remain selectable on small screens', (t) async {
    t.view.physicalSize = const Size(340, 760);
    t.view.devicePixelRatio = 1;
    t.platformDispatcher.textScaleFactorTestValue = 1.8;
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await t.pumpWidget(const OfflineDemo());
    await t.pumpAndSettle();
    await tap(t, find.text('Save view'));
    const name = 'Server room machines with remote consoles';
    await submit(t, name);
    await menu(t, 'All devices');
    await menu(t, name);
    expect(find.text(name), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('unreadable or unwritable config cannot overwrite saved views',
      (t) async {
    final store = _Store()..raw = 'bad data';
    await _boot(t, store);
    expect(find.text('Retry loading views'), findsOneWidget);
    expect(find.text('Save view'), findsNothing);
    const filters =
        (scope: DeviceScope.all, query: 'Other', profile: null, kvm: null);
    store.raw = encodeViews({'Saved': filters});
    await tap(t, find.text('Retry loading views'));
    await menu(t, 'Saved');
    store.fail = true;
    await menu(t, 'Rename view…');
    await submit(t, 'New name');
    expect(find.textContaining('Could not save views'), findsOneWidget);
    expect(find.textContaining('private data'), findsNothing);
    expect(find.text('Saved'), findsOneWidget);
    expect(find.text('Other'), findsWidgets);
    expect(decodeViews(store.raw), {'Saved': filters});
  });
}
