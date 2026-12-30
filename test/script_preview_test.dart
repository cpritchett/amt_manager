import 'dart:async';
import 'package:amt_manager/demo.dart';
import 'package:amt_manager/services/script_preview.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const atlas = (online: true, hasKvm: true, events: 3);
Future<void> instant(Duration delay) async {}

void main() {
  final check = PreviewPlan.parse(PreviewPlan.examples.values.first);
  test('read permissions include conditional reads and export round-trips',
      () async {
    expect(check.reads, {SampleRead.status, SampleRead.hardware});
    expect(
        PreviewPlan.parse(check.source.toUpperCase().replaceAll('\n', '\r\n'))
            .source,
        check.source);
    final output = <String>[];
    final run = PreviewRun(atlas);
    final record = await run.run(check, output.add, pause: instant);
    expect(output, ['Controller online', 'KVM enabled']);
    expect(record, (outcome: PreviewOutcome.completed, steps: 8, reads: 2));
    await expectLater(
        run.run(check, output.add, pause: instant), throwsStateError);
    final other = PreviewPlan.parse(PreviewPlan.examples.values.last);
    expect(other.reads, {SampleRead.status, SampleRead.events});
    await PreviewRun(atlas).run(other, output.add, pause: instant);
    expect(output.last, 'Device events · 3');
  });
  test('offline branch skips the wait and never reads hardware', () async {
    final output = <String>[];
    final run = PreviewRun((online: false, hasKvm: null, events: 0));
    final record = await run.run(check, output.add,
        pause: (_) => throw StateError('unexpected wait'));
    expect(output, ['Controller offline']);
    expect(record, (outcome: PreviewOutcome.completed, steps: 4, reads: 1));
  });
  test(
      'rejects unsupported actions, arbitrary strings, backward jumps and excessive resources',
      () {
    for (final source in [
      'wsput device setting',
      'wsexec',
      'wsbatchenum all',
      'jump :start',
      'set password "fixture-secret"',
      'print online',
      'set expected 11',
      'wait 9999999',
      'print address',
      'pullhardware 192.0.2.10',
      'pullsystemstatus\njump :done online "=" 0\nwsdelete\n:done',
      'wait 1000\n' * 16,
      'pullhardware\n${' ' * 1024}',
      'print online\u200B',
      ':done\npullhardware',
      'pullsystemstatus\njump :done online "=" expected\n:done',
    ]) {
      expect(
          () => PreviewPlan.parse('pullhardware\n$source'),
          throwsA(isA<FormatException>()
              .having((e) => e.source, 'source', isNull)));
    }
  });
  test('cancellation during wait stops all subsequent reads and output',
      () async {
    final output = <String>[];
    final gate = Completer<void>();
    final run = PreviewRun(atlas);
    final result = run.run(check, output.add, pause: (_) => gate.future);
    run.cancel();
    gate.complete();
    expect(
        await result, (outcome: PreviewOutcome.cancelled, steps: 5, reads: 1));
    expect(output, ['Controller online']);
  });
  test('wait budget and unavailable readings stop later steps', () async {
    final plan =
        PreviewPlan.parse('wait 1000\nwait 1000\nwait 250\npullhardware');
    final result = await PreviewRun(atlas)
        .run(plan, (_) => fail('output'), pause: instant);
    expect(result, (outcome: PreviewOutcome.timeout, steps: 3, reads: 0));
    final unavailable = PreviewRun((online: true, hasKvm: null, events: 0));
    final failed = await unavailable.run(check, (_) {}, pause: instant);
    expect(failed.outcome, PreviewOutcome.unavailable);
    expect(failed.steps, 6);
  });
  testWidgets(
      'paste only reviews, copy contains source alone and rejection disables run',
      (t) async {
    t.view.physicalSize = const Size(1000, 1050);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    var input = 'pullsystemstatus\nprint online';
    String? copied;
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return {'text': input};
      if (call.method == 'Clipboard.setData') {
        copied = call.arguments['text'] as String;
      }
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    Future<void> tap(String text) async {
      await t.ensureVisible(find.text(text));
      await t.pumpAndSettle();
      await t.tap(find.text(text));
      await t.pumpAndSettle();
    }

    await t.pumpWidget(const OfflineDemo());
    await t.pumpAndSettle();
    await tap('Atlas');
    expect(find.text('Try a script on sample data'), findsOneWidget);
    await tap('Script preview');
    expect(find.text('Check KVM availability'), findsOneWidget);
    expect(find.text('What the script can read'), findsOneWidget);
    await tap('Paste script');
    expect(find.text('Controller online'), findsNothing);
    expect(find.text('Session history'), findsNothing);
    await tap('Run preview');
    expect(find.text('Controller online'), findsOneWidget);
    expect(find.text('Completed · 2 steps · 1 read'), findsOneWidget);
    await tap('Copy steps');
    expect(copied, input);
    input = 'set password "fixture-secret"';
    await tap('Paste script');
    expect(find.textContaining('fixture-secret'), findsNothing);
    expect(find.textContaining('Can’t use this script'), findsOneWidget);
    expect(find.text('Run preview'), findsNothing);
    expect(find.text('Copy steps'), findsNothing);
  });
}
