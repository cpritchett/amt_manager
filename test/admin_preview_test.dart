import 'dart:async';

import 'package:amt_manager/demo.dart';
import 'package:amt_manager/demo/boot_plan.dart';
import 'package:amt_manager/models/capabilities.dart';
import 'package:amt_manager/models/device.dart';
import 'package:amt_manager/providers/admin_preview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

SampleHost sample(String id,
        {bool online = true,
        ManagementProfile profile = ManagementProfile.amt}) =>
    SampleHost(
        AmtDevice(
            id: id,
            name: id,
            ipAddress: '192.0.2.1',
            isOnline: online,
            lastSeen: DateTime.utc(2026)),
        profile);

void main() {
  test('the production provider offers no administration page', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    expect(container.read(adminPreviewProvider), isNull);
  });

  test(
      'deny duplicate, unqualified, unsupported, offline and consent-pending targets',
      () {
    final atlas = sample('Atlas');
    expect(() => BootPlan([atlas, sample('Atlas')], NextBoot.network),
        throwsArgumentError);
    final plan = BootPlan([
      atlas,
      sample('Orion', online: false),
      sample('Juniper'),
      sample('Workshop', profile: ManagementProfile.unknown),
      sample('Beacon', profile: ManagementProfile.standard),
      sample('Other')
    ], NextBoot.setup);
    expect(plan.hosts, [atlas]);
  });

  test(
      'cancel during the second device preserves the first and releases the wait',
      () async {
    final atlas = sample('Atlas'), night = sample('Nightingale');
    final run = BootPlan([atlas, night], NextBoot.network);
    final gate = Completer<void>();
    final second = Completer<void>();
    final running = run.run(() {}, wait: () async {
      if (run.result(night) == Outcome.staging) {
        second.complete();
        await gate.future;
      }
    });
    await second.future;
    run.cancel();
    gate.complete();
    await running;
    expect(run.result(atlas), Outcome.verified);
    expect(run.result(night), Outcome.cancelled);
    expect(run.attempts(night), 0);
    expect(run.retry, [night]);
    await run.run(() {}, wait: () async {});
    expect(run.result(night), Outcome.unknown);
    expect(run.retry, isEmpty);
    await run.run(() {}, wait: () async {});
    expect(run.attempts(night), 1);
    run.checkState();
    expect(run.retry, [night]);
    await run.run(() {}, wait: () async {});
    expect(run.attempts(atlas), 1);
    expect(run.attempts(night), 2);
    expect(run.overrideFor(night), NextBoot.network);
    run.restart();
    expect(run.overrideFor(night), isNull);
    expect(run.result(atlas), Outcome.consumed);
    expect(run.retry, isEmpty);
  });

  test('lost reply after staging is verified without sending twice', () async {
    final host = sample('Nightingale');
    final run = BootPlan([host], NextBoot.setup);
    await run.run(() {}, wait: () async {});
    expect(run.result(host), Outcome.unknown);
    expect(run.retry, isEmpty);
    run.checkState();
    expect(run.result(host), Outcome.verified);
    await run.run(() {}, wait: () async {});
    expect(run.attempts(host), 1);
    run.restart();
    expect(run.overrideFor(host), isNull);
  });

  testWidgets('large text keeps filters and boot options reachable', (t) async {
    t.view.physicalSize = const Size(340, 760);
    t.view.devicePixelRatio = 1;
    t.platformDispatcher.textScaleFactorTestValue = 1.8;
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await t.pumpWidget(const OfflineDemo());
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Boot options'));
    await t.pumpAndSettle();
    expect(find.text('One-time override'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('phone reviews only selected targets and requires confirmation',
      (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(390, 844);
    addTearDown(t.view.reset);
    await t.pumpWidget(const OfflineDemo());
    await t.pumpAndSettle();
    Future<void> press(String label) async {
      final found = find.text(label).first;
      await t.ensureVisible(found);
      await t.pumpAndSettle();
      await t.tap(found);
      await t.pumpAndSettle();
    }

    await press('Boot options');
    expect(find.text('Consent required'), findsOneWidget);
    await press('Beacon');
    expect(find.text('Standard Manageability'), findsOneWidget);
    expect(find.text('192.0.2.53 · lab.example'), findsOneWidget);
    await press('Done');
    await press('Network (PXE)');
    await press('Review (2)');
    expect(find.text('Atlas · 192.0.2.10'), findsOneWidget);
    expect(find.text('Nightingale · media.lab.example'), findsOneWidget);
    expect(find.textContaining('Beacon ·'), findsNothing);
    await press('Cancel');
    expect(find.text('Review (2)'), findsOneWidget);
    await press('Review (2)');
    await press('Apply in demo');
    expect(find.text('No reply'), findsOneWidget);
    expect(find.text('Network (PXE) · 1 of 2 confirmed'), findsOneWidget);
    await press('Check boot settings');
    expect(find.text('No reply'), findsNothing);
    await press('Retry (1)');
    expect(find.text('Atlas · 192.0.2.10'), findsNothing);
    await press('Apply in demo');
    await press('Simulate restart');
    expect(find.text('Booted'), findsNWidgets(2));
    expect(find.text('Network (PXE) · 2 of 2 confirmed'), findsOneWidget);
    expect(find.textContaining('normal boot order next time'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
