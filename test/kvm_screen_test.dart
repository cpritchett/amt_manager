import 'package:amt_manager/services/amt_service.dart';
import 'dart:async';

import 'package:amt_manager/models/device.dart';
import 'package:amt_manager/providers/kvm_provider.dart';
import 'package:amt_manager/screens/kvm_screen.dart';
import 'package:amt_manager/widgets/kvm_input.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const displayKey = ValueKey('pixels');

class _Session implements KvmConnection {
  final sent = <List<int>>[];
  final opened = Completer<void>();
  Completer<void>? closing;
  int closes = 0;
  bool video = true;
  late VoidCallback lost;
  late AmtDevice target;

  @override
  Future<void> open(AmtDevice target, VoidCallback disconnected) {
    this.target = target;
    lost = disconnected;
    return opened.future;
  }

  @override
  Future<void> close() async {
    closes++;
    await closing?.future;
  }

  @override
  void send(List<int> bytes) => sent.add(bytes);

  @override
  Widget display(DesktopBuilder desktop) => !video
      ? const SizedBox()
      : desktop(const Size(640, 360),
          const ColoredBox(key: displayKey, color: Colors.blue));
}

void main() {
  final device = AmtDevice(
      id: 'test',
      name: 'Atlas',
      ipAddress: '192.0.2.10',
      lastSeen: DateTime(2026));
  late List<_Session> sessions;
  late List<(AmtDevice, String)> requests;
  setUp(() {
    sessions = [];
    requests = [];
  });

  Future<void> tap(WidgetTester tester, String label) async {
    final text = find.text(label);
    await tester
        .tap(text.evaluate().isEmpty ? find.byTooltip(label) : text.first);
    await tester.pumpAndSettle();
  }

  Future<_Session> start(WidgetTester tester,
      {bool pending = false, bool video = true}) async {
    await tester.pumpWidget(ProviderScope(overrides: [
      kvmFactoryProvider.overrideWithValue(() {
        final session = _Session()..video = video;
        sessions.add(session);
        return session;
      }),
      kvmPowerProvider.overrideWithValue((device, command, retryOf) async {
        requests.add((device, command));
        return const PowerResult('accepted');
      }),
    ], child: MaterialApp(home: KvmScreen(device: device))));
    await tester.tap(find.text('Start KVM'));
    await tester.pump();
    final first = sessions.single;
    if (!pending) {
      first.opened.complete();
      await tester.pumpAndSettle();
    }
    return first;
  }

  testWidgets('capture is opt-in, independent and releases the original keysym',
      (tester) async {
    final session = await start(tester);
    final desktop = find.byKey(displayKey);
    await tester.tap(desktop);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    expect(session.sent, isEmpty);
    await tap(tester, 'Keyboard');
    await tester.tap(desktop);
    expect(session.sent, isEmpty);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyA, character: 'A');
    await tap(tester, 'Keyboard');
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyA);
    expect(session.sent, [
      [4, 1, 0, 0, 0, 0, 0, 65],
      [4, 0, 0, 0, 0, 0, 0, 65],
    ]);
    await tap(tester, 'Mouse');
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await tester.tap(desktop);
    expect(session.sent.skip(2), [
      [5, 1, 1, 64, 0, 180],
      [5, 0, 1, 64, 0, 180],
    ]);
    await tap(tester, 'Stop');
    expect(session.closes, 1);
    expect(find.text('Start KVM'), findsOneWidget);
  });

  testWidgets('capture stays disabled while waiting for video', (tester) async {
    final session = await start(tester, video: false);
    await tap(tester, 'Keyboard');
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    expect(session.sent, isEmpty);
    expect(find.text('View only'), findsOneWidget);
  });

  testWidgets('letterboxing, drag, cancel and fullscreen share one transform',
      (tester) async {
    final session = await start(tester);
    await tap(tester, 'Mouse');
    await tap(tester, 'Fullscreen');
    expect(find.byType(AppBar), findsNothing);
    await tester.tapAt(const Offset(20, 15));
    expect(session.sent, isEmpty);
    final gesture = await tester.startGesture(const Offset(400, 300));
    await gesture.moveTo(const Offset(600, 600));
    await gesture.cancel();
    expect(session.sent, [
      [5, 1, 1, 64, 0, 180],
      [5, 1, 1, 224, 1, 103],
      [5, 0, 1, 224, 1, 103],
    ]);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(AppBar), findsOneWidget);
    await tap(tester, 'Fullscreen');
    await tap(tester, 'Exit fullscreen');
    expect(find.byType(AppBar), findsOneWidget);
  });

  test('wheel preserves the drag mask and a toggle releases held buttons', () {
    final bytes = <List<int>>[];
    final input = KvmInput(bytes.add)..mouse = true;
    const size = Size(640, 360);
    input.pointer(const PointerDownEvent(buttons: kSecondaryMouseButton), size);
    input.pointer(const PointerScrollEvent(scrollDelta: Offset(0, -1)), size);
    input.reset();
    expect(bytes.map((packet) => packet[1]), [4, 12, 4, 0]);
  });

  testWidgets('power requires confirmation for the active target only',
      (tester) async {
    final session = await start(tester);
    await tap(tester, 'Power');
    await tap(tester, 'Force restart');
    expect(find.text('Force restart Atlas?'), findsOneWidget);
    expect(find.textContaining('192.0.2.10:16993'), findsOneWidget);
    await tap(tester, 'Cancel');
    expect(requests, isEmpty);
    expect(session.closes, 0);
    await tap(tester, 'Power');
    await tap(tester, 'Force restart');
    await tap(tester, 'Force restart');
    expect(requests, [(device, 'ForceRestart')]);
    await tap(tester, 'Power');
    await tap(tester, 'Force off');
    session.lost();
    await tester.pumpAndSettle();
    await tap(tester, 'Force off');
    expect(requests, hasLength(1));
    expect(find.text('Connection lost'), findsOneWidget);
  });

  testWidgets(
      'reconnect waits for close and retry opens a fresh view-only session',
      (tester) async {
    final first = await start(tester);
    await tap(tester, 'Keyboard');
    await tap(tester, 'Mouse');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    first.closing = Completer<void>();
    await tester.tap(find.text('Reconnect'));
    await tester.pump();
    expect(first.sent.last, [4, 0, 0, 0, 0, 0, 255, 225]);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(first.closes, 1);
    expect(sessions, hasLength(1));
    first.closing!.complete();
    await tester.pump();
    final second = sessions[1];
    expect(second.target, same(device));
    second.opened.completeError(StateError('simulated failure'));
    await tester.pumpAndSettle();
    expect(second.closes, 1);
    await tester.tap(find.text('Try again'));
    sessions.last.opened.complete();
    await tester.pumpAndSettle();
    first.lost();
    expect(find.text('View only'), findsOneWidget);
    expect(sessions, hasLength(3));
    await tester.pumpWidget(const SizedBox());
    expect(sessions.last.closes, 1);
  });

  testWidgets('timeout releases a late connection without disturbing the retry',
      (tester) async {
    final first = await start(tester, pending: true);
    await tester.pump(const Duration(seconds: 31));
    await tester.pumpAndSettle();
    expect(find.textContaining('timed out'), findsOneWidget);
    await tester.tap(find.text('Try again'));
    sessions.last.opened.complete();
    first.opened.complete();
    await tester.pumpAndSettle();
    expect(first.closes, 1);
    expect(sessions.last.closes, 0);
    expect(find.text('View only'), findsOneWidget);
  });

  testWidgets('leaving while opening closes the late connection once',
      (tester) async {
    final session = await start(tester, pending: true);
    await tester.pumpWidget(const SizedBox());
    session.opened.complete();
    await tester.pumpAndSettle();
    expect(session.closes, 1);
  });

  testWidgets('a phone can leave fullscreen and backgrounding drops control',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    addTearDown(tester.view.reset);
    final session = await start(tester);
    await tap(tester, 'Keyboard');
    await tap(tester, 'Mouse');
    await tap(tester, 'Fullscreen');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyA);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyA);
    await tester.pumpAndSettle();
    await tap(tester, 'Exit fullscreen');
    expect(find.text('View only'), findsOneWidget);
    expect(session.sent.map((packet) => packet[1]), [1, 0]);
  });
}
