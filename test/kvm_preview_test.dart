import 'package:amt_manager/models/device.dart';
import 'package:amt_manager/services/kvm_input.dart';
import 'package:amt_manager/widgets/kvm_preview.dart';
import 'package:amt_manager/widgets/power_dialog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  late KvmPreview preview;

  Future<void> mount(WidgetTester tester) async {
    preview = KvmPreview();
    await preview.open(
        AmtDevice(
            id: 'sample',
            name: 'Orion',
            ipAddress: '192.0.2.1',
            lastSeen: DateTime(2026)),
        () => fail('Unexpected disconnect'));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: preview.display((size, content) => FittedBox(
                child: SizedBox.fromSize(size: size, child: content))))));
    addTearDown(preview.close);
  }

  void key(String label) {
    for (final down in [true, false]) {
      preview.send(KvmInputEncoder.encodeKey(label, isDown: down)!);
    }
  }

  void type(String value) => value.split('').forEach(key);

  void pointer(double x, double y, int mask) =>
      preview.send(KvmInputEncoder.encodePointer(x, y, buttonMask: mask));

  void click(double x, double y) {
    pointer(x, y, 1);
    pointer(x, y, 0);
  }

  String content(WidgetTester tester, String label) => tester
      .widget<Semantics>(find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.label == label))
      .properties
      .value!;

  testWidgets(
      'notes support editing and the simulated shell reads the same workspace',
      (tester) async {
    await mount(tester);
    type('labx');
    key('backspace');
    key('left');
    key('a');
    key('home');
    key('delete');
    await tester.pump();
    expect(content(tester, 'Notes content'), 'aab');
    click(558, 482);
    type('cat notes.txt');
    key('enter');
    type('hostname');
    key('enter');
    type('unknown');
    key('enter');
    await tester.pump();
    final log = content(tester, 'Terminal content');
    expect(log, contains('cat notes.txt\naab\n'));
    expect(log, contains('hostname\nOrion\n'));
    expect(log, contains('Unknown command'));
    type('clear');
    key('enter');
    await tester.pump();
    expect(content(tester, 'Terminal content'), isEmpty);
  });

  testWidgets('drag, maximize, restore, close and reopen retain the note',
      (tester) async {
    await mount(tester);
    type('hello');
    final title = find.byIcon(Icons.crop_square_rounded);
    final start = tester.getCenter(title);
    pointer(200, 113, 1);
    pointer(300, 153, 1);
    pointer(300, 153, 0);
    await tester.pump();
    expect(tester.getCenter(title).dx, greaterThan(start.dx));
    click(507, 155);
    await tester.pump();
    expect(find.byIcon(Icons.filter_none_rounded), findsOneWidget);
    click(889, 60);
    await tester.pump();
    expect(tester.getCenter(title).dx, greaterThan(start.dx));
    click(550, 155);
    await tester.pump();
    expect(title, findsNothing);
    click(402, 480);
    await tester.pump();
    expect(content(tester, 'Notes content'), 'hello');
  });

  testWidgets('Tab changes apps and Sketch supports pointer strokes and undo',
      (tester) async {
    await mount(tester);
    key('tab');
    await tester.pump();
    click(426, 132);
    pointer(400, 200, 1);
    pointer(460, 265, 1);
    pointer(488, 245, 0);
    click(450, 280);
    await tester.pump();
    expect(content(tester, 'Sketch canvas'), '2 strokes');
    click(810, 132);
    key('backspace');
    await tester.pump();
    expect(content(tester, 'Sketch canvas'), '0 strokes');
    key('tab');
    type('help');
    key('enter');
    await tester.pump();
    expect(content(tester, 'Terminal content'), contains('cat notes.txt'));
  });

  testWidgets('power changes stay local and ignore input during startup',
      (tester) async {
    await mount(tester);
    preview.simulatePower(PowerChoice.shutdown);
    await tester.pump();
    expect(find.text('Orion is off'), findsOneWidget);
    type('off');
    preview.simulatePower(PowerChoice.on);
    await tester.pump();
    expect(find.text('Starting Orion…'), findsOneWidget);
    type('boot');
    await tester.pump(const Duration(seconds: 1));
    expect(content(tester, 'Notes content'), isEmpty);
    type('ready');
    await tester.pump();
    expect(content(tester, 'Notes content'), 'ready');
  });
}
