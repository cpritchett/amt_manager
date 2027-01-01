import 'package:amt_manager/demo.dart';
import 'package:amt_manager/main.dart';
import 'package:amt_manager/models/device.dart';
import 'package:amt_manager/providers/device_provider.dart';
import 'package:amt_manager/providers/kvm_provider.dart';
import 'package:amt_manager/screens/desktop_tabs.dart';
import 'package:amt_manager/screens/kvm_screen.dart';
import 'package:amt_manager/widgets/device_card.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Devices extends DevicesNotifier {
  @override
  DevicesState build() => DevicesState(devices: [
        for (final (id, name) in [
          ('1', 'Atlas'),
          ('2', 'Beacon'),
          ('3', 'Atlas')
        ])
          AmtDevice(
              id: id,
              name: name,
              ipAddress: '192.0.2.$id',
              lastSeen: DateTime(2026)),
      ]);
}

class _Console implements KvmConnection {
  late VoidCallback drop;
  final sent = <List<int>>[];
  int closes = 0;
  @override
  Future<void> open(AmtDevice target, VoidCallback disconnected) async =>
      drop = disconnected;
  @override
  Future<void> close() async => closes++;
  @override
  void send(List<int> bytes) => sent.add(bytes);
  @override
  Widget display(DesktopBuilder desktop) => desktop(const Size(640, 360),
      const ColoredBox(key: ValueKey('screen'), color: Colors.blue));
}

void main() {
  Future<void> tap(WidgetTester t, Finder f) async {
    await t.ensureVisible(f);
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Future<void> chord(WidgetTester t, LogicalKeyboardKey key,
      {bool reverse = false, bool mac = false}) async {
    final modifier =
        mac ? LogicalKeyboardKey.metaLeft : LogicalKeyboardKey.controlLeft;
    await t.sendKeyDownEvent(modifier);
    if (reverse) await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(key);
    if (reverse) await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyUpEvent(modifier);
    await t.pumpAndSettle();
  }

  Future<void> start(WidgetTester t,
      {Widget child = const OfflineDemo()}) async {
    t.view.physicalSize = const Size(1200, 850);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(child);
    await t.pumpAndSettle();
  }

  Future<void> console(WidgetTester t) async {
    await tap(t, find.text('KVM'));
    await tap(t, find.text('Start KVM'));
  }

  final desktop = TargetPlatformVariant.desktop();
  testWidgets(
      'Devices keeps the filter and reopening a row focuses its console',
      (t) async {
    await start(t);
    await t.enterText(find.byType(TextField).first, 'Atlas');
    await t.pumpAndSettle();
    await tap(t, find.text('Atlas').last);
    await console(t);
    await tap(t, find.text('Keyboard'));
    await tap(t, find.text('Mouse'));
    await tap(t, find.text('Devices'));
    expect(find.byType(DeviceCard), findsOneWidget);
    await tap(
        t,
        find.descendant(
            of: find.byType(DeviceCard), matching: find.text('Atlas')));
    expect(find.text('View only'), findsOneWidget);
    expect(find.byTooltip('Close Atlas'), findsOneWidget);
    await tap(t, find.byTooltip('Open device'));
    await tap(t, find.text('Beacon'));
    expect(find.text('Unavailable on Standard Manageability'), findsOneWidget);
    await chord(t, LogicalKeyboardKey.tab, reverse: true);
    expect(find.text('View only'), findsOneWidget);
    await chord(t, LogicalKeyboardKey.tab);
    expect(find.text('Overview'), findsOneWidget);
    await chord(t, LogicalKeyboardKey.keyW,
        mac: defaultTargetPlatform == TargetPlatform.macOS);
    expect(find.text('View only'), findsOneWidget);
    await chord(t, LogicalKeyboardKey.keyW);
    expect(find.text('Disconnect Atlas?'), findsOneWidget);
    await tap(t, find.text('Cancel'));
    expect(find.text('View only'), findsOneWidget);
    await tap(t, find.byTooltip('Close Atlas'));
    await tap(t, find.text('Disconnect and close'));
    expect(find.byType(DeviceCard), findsOneWidget);
    expect(find.byType(KvmScreen, skipOffstage: false), findsNothing);
  }, variant: desktop);

  testWidgets(
      'a background disconnect, held input and close affect only the named device',
      (t) async {
    final sessions = <_Console>[];
    await start(t,
        child: ProviderScope(overrides: [
          devicesProvider.overrideWith(_Devices.new),
          demoModeProvider.overrideWithValue(true),
          kvmFactoryProvider.overrideWithValue(() {
            final c = _Console();
            sessions.add(c);
            return c;
          }),
        ], child: const AmtManagerApp()));
    await tap(t, find.text('Atlas').first);
    await console(t);
    final atlas = sessions.single;
    await tap(t, find.text('Keyboard'));
    await tap(t, find.text('Mouse'));
    await t.sendKeyDownEvent(LogicalKeyboardKey.keyA, character: 'a');
    final drag =
        await t.startGesture(t.getCenter(find.byKey(const ValueKey('screen'))));
    await chord(t, LogicalKeyboardKey.tab);
    expect(atlas.sent, contains(equals([4, 0, 0, 0, 0, 0, 0, 97])));
    expect(atlas.sent.last.take(2), [5, 0]);
    final count = atlas.sent.length;
    await t.sendKeyUpEvent(LogicalKeyboardKey.keyA);
    await drag.up();
    await tap(t, find.text('Beacon'));
    await console(t);
    expect(find.text('KVM connected'), findsNWidgets(2));
    await tap(t, find.text('Keyboard'));
    await t.sendKeyEvent(LogicalKeyboardKey.keyB);
    expect(atlas.sent, hasLength(count));
    expect(sessions.last.sent, isNotEmpty);
    await tap(t, find.byTooltip('Close Atlas'));
    await tap(t, find.text('Disconnect and close'));
    expect(atlas.closes, 1);
    expect(sessions.last.closes, 0);
    expect(find.text('View only'), findsOneWidget);
    await tap(t, find.byTooltip('Open device'));
    await tap(t, find.text('Atlas').first);
    sessions.last.drop();
    await t.pumpAndSettle();
    expect(find.text('Disconnected'), findsOneWidget);
    expect(sessions.last.closes, 1);
    await tap(t, find.byTooltip('Close Beacon'));
    expect(find.text('Overview'), findsOneWidget);
    expect(sessions.last.closes, 1);
    await tap(t, find.byTooltip('Open device'));
    await tap(t, find.text('Atlas').last);
    for (final id in [1, 3]) {
      expect(find.byTooltip('Close Atlas (192.0.2.$id:16993)'), findsOneWidget);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('power and back confirmations stay with the visible device',
      (t) async {
    await start(t);
    await tap(t, find.text('Atlas'));
    await console(t);
    final label = find.byTooltip('Atlas · 192.0.2.10:16993');
    expect(find.descendant(of: label, matching: find.text('KVM connected')),
        findsOneWidget);
    await tap(t, find.text('Power'));
    await tap(t, find.text('Force off'));
    await chord(t, LogicalKeyboardKey.tab);
    expect(find.text('Force off Atlas?'), findsOneWidget);
    await tap(t, find.text('Cancel'));
    expect(find.text('View only'), findsOneWidget);
    await tap(t, find.byType(BackButton));
    expect(find.text('Disconnect Atlas?'), findsOneWidget);
    await tap(t, find.text('Disconnect'));
    expect(find.text('Overview'), findsOneWidget);
    expect(find.descendant(of: label, matching: find.text('192.0.2.10:16993')),
        findsOneWidget);
    await tap(t, find.byTooltip('Close Atlas'));
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(DeviceCard), findsWidgets);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets(
      'narrow windows keep the active tab visible and preserve the event filter',
      (t) async {
    await start(t);
    await tap(t, find.text('Atlas'));
    await tap(t, find.text('Severity 8'));
    for (final name in ['Beacon', 'Juniper', 'Orion']) {
      await tap(t, find.byTooltip('Open device'));
      await tap(t, find.text(name));
    }
    await chord(t, LogicalKeyboardKey.tab);
    await chord(t, LogicalKeyboardKey.tab);
    final severity = find.widgetWithText(ChoiceChip, 'Severity 8');
    expect(severity.hitTestable(), findsOneWidget);
    await chord(t, LogicalKeyboardKey.tab, reverse: true);
    await chord(t, LogicalKeyboardKey.tab, reverse: true);
    t.view.physicalSize = const Size(540, 780);
    await t.pumpAndSettle();
    expect(find.byTooltip('Close Orion').hitTestable(), findsOneWidget);
    await chord(t, LogicalKeyboardKey.tab);
    await chord(t, LogicalKeyboardKey.tab);
    expect(find.byTooltip('Close Atlas').hitTestable(), findsOneWidget);
    expect(t.widget<ChoiceChip>(severity).selected, isTrue);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('phones keep the single route and back button even at wide sizes',
      (t) async {
    await start(t);
    await tap(t, find.text('Atlas'));
    expect(find.byType(DesktopTabs), findsNothing);
    await t.pageBack();
    await t.pumpAndSettle();
    expect(find.byType(DeviceCard), findsWidgets);
  }, variant: TargetPlatformVariant.mobile());
}
