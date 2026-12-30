import 'dart:io';
import 'package:amt_manager/providers/storage_provider.dart';
import 'package:amt_manager/screens/settings_screen.dart';
import 'package:amt_manager/services/storage_service.dart';
import 'package:amt_manager/widgets/support_report.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Fixture extends Fake implements StorageService {
  _Fixture(this.locked);
  final bool locked;

  @override
  Future<String?> getRelayServerUrl() async => 'https://private.invalid:443';
  @override
  Future<String?> getRelayToken() async {
    if (locked) throw StateError('private keychain error');
    return 'sensitive-token';
  }

  @override
  Future<Map<String, String>> getRelayPins() async =>
      {'private.invalid': 'fingerprint'};
  @override
  Future<Map<String, String>> getDevicePins() async => {
        'serial-secret':
            'password, HID key event, screen pixels and <SOAP-ENV:Envelope>',
      };
}

void main() {
  test('report version matches the app', () {
    final version = File('pubspec.yaml')
        .readAsLinesSync()
        .firstWhere((line) => line.startsWith('version: '))
        .substring(9)
        .split('+')
        .first;
    expect(appVersionLabel, 'AMT Manager $version');
  });
  for (final locked in [false, true]) {
    testWidgets(
        'preview is allowlisted and copy requires a tap, locked=$locked',
        (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(350, 680);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final copies = <String>[];
      var fail = false;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          if (fail) {
            throw PlatformException(code: 'clipboard', message: 'private data');
          }
          copies.add(call.arguments['text'] as String);
        }
        return null;
      });
      addTearDown(() =>
          messenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await tester.pumpWidget(ProviderScope(
        overrides: [storageProvider.overrideWithValue(_Fixture(locked))],
        child: const MaterialApp(home: SettingsScreen()),
      ));
      await tester.pumpAndSettle();
      if (locked) expect(find.text('Retry loading settings'), findsOneWidget);
      await tester.tap(find.text('Support'));
      await tester.pumpAndSettle();
      final preview =
          tester.widget<SelectableText>(find.byType(SelectableText)).data!;
      expect(preview.split('\n'), [
        appVersionLabel,
        'Platform: android',
        'Native core: unavailable',
        locked ? 'Settings: unavailable' : 'Settings: ready',
        if (!locked) ...[
          'Relay configured: yes',
          'Relay pins saved: yes',
          'Device pins saved: yes'
        ],
      ]);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('Support report'), findsNothing);
      expect(copies, isEmpty);
      await tester.tap(find.text('Support'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Copy report'));
      await tester.pumpAndSettle();
      expect(copies, [preview]);
      expect(find.text('Copied to clipboard'), findsOneWidget);
      fail = true;
      await tester.tap(find.text('Copy report'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Could not copy'), findsOneWidget);
      expect(find.textContaining('private data'), findsNothing);
      expect(copies, [preview]);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
    });
  }
}
