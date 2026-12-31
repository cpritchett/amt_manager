import 'dart:convert';
import 'dart:io';

import 'package:amt_manager/demo.dart';
import 'package:amt_manager/demo/boot_plan.dart';
import 'package:amt_manager/demo/change_lab.dart';
import 'package:amt_manager/models/capabilities.dart';
import 'package:amt_manager/models/device.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

LabDevice lab(
        [String id = 'Atlas',
        ManagementProfile profile = ManagementProfile.amt]) =>
    LabDevice(SampleHost(
        AmtDevice(
            id: id,
            name: id,
            ipAddress: '192.0.2.10',
            isOnline: true,
            lastSeen: DateTime.utc(2026)),
        profile));

void main() {
  test('requires read-back or recovery after moving a route', () {
    final d = lab();
    d.apply(Change.move);
    expect(d.dns, '198.51.100.53');
    expect(d.pending, isTrue);
    expect(() => d.apply(Change.backup), throwsStateError);
    d.apply(Change.reconnect);
    expect(d.address, '198.51.100.10');
    d.apply(Change.restore);
    expect(d.address, '192.0.2.10');
    d.apply(Change.move);
    d.apply(Change.restore);
    expect(d.pending, isFalse);
  });
  test('recovery login and device trust must precede retirement and renewal',
      () {
    final d = lab();
    expect(() => d.apply(Change.retire), throwsStateError);
    d.apply(Change.backup);
    expect(() => d.apply(Change.retire), throwsStateError);
    d.apply(Change.verify);
    d.apply(Change.retire);
    expect(d.admins, 'Only the recovery admin is active');
    d.apply(Change.reinstate);
    expect(() => d.apply(Change.renew), throwsStateError);
    d.apply(Change.trust);
    d.apply(Change.renew);
    expect(d.chain, 'New certificate verified');
    d.apply(Change.revert);
    expect(d.chain, 'Original chain');
  });
  test('consent cannot override unsupported capabilities', () {
    final d = lab('Juniper');
    expect(() => d.apply(Change.provision), throwsStateError);
    d.apply(Change.consent);
    d.apply(Change.provision);
    expect(d.policy, 'Audit policy applied');
    d.apply(Change.undo);
    final limited = lab('Beacon', ManagementProfile.standard);
    for (final change in Change.values) {
      expect(() => limited.apply(change), throwsStateError);
    }
  });
  test(
      'large fleet excludes unavailable devices and retries only unfinished work',
      () async {
    final fleet = trainingFleet();
    expect(fleet, hasLength(24));
    final run = BootPlan(fleet, NextBoot.network);
    expect(run.hosts, hasLength(17));
    await run.run(() {}, wait: () async {
      if (run.result(fleet[1]) == Outcome.staging) run.cancel();
    });
    expect(run.retry, hasLength(16));
    await run.run(() {}, wait: () async {});
    expect(run.hosts.every((h) => run.attempts(h) == 1), isTrue);
  });
  test(
      'reports survive restart, are bounded, can be cleared and preserve damaged files',
      () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/report.json');
    final h = LabHistory(file);
    await Future.wait(
        [for (var i = 0; i < 102; i++) h.record('Pod $i', 'Boot', 'Verified')]);
    final other = LabHistory(file);
    await other.load();
    expect(other.rows, hasLength(100));
    expect(other.rows.first['device'], 'Pod 101');
    expect(jsonDecode(other.export())['simulated'], isTrue);
    await other.clear();
    expect(jsonDecode(await file.readAsString())['events'], isEmpty);
    await file.writeAsString('invalid');
    final damaged = LabHistory(file);
    await damaged.load();
    await damaged.record('Pod 1', 'Boot', 'Verified');
    expect(damaged.failed, isTrue);
    expect(await file.readAsString(), 'invalid');
  });
  test('policy and consent gate one-shot alarms and safe removal', () {
    final d = lab('Juniper');
    expect(() => d.apply(Change.schedule), throwsStateError);
    d.apply(Change.consent);
    expect(() => d.apply(Change.schedule), throwsStateError);
    d.apply(Change.provision);
    d.apply(Change.schedule);
    expect(d.alarm, 'Wake set for 07:00');
    expect(() => d.apply(Change.undo), throwsStateError);
    d.apply(Change.cancelAlarm);
    expect(() => d.apply(Change.advance), throwsStateError);
    d.apply(Change.schedule);
    d.apply(Change.advance);
    expect(d.alarm, 'Woke at 07:00');
    expect(() => d.apply(Change.advance), throwsStateError);
    d.apply(Change.undo);
    expect(d.alarm, 'No wake scheduled');
  });

  for (final change in [
    Change.move,
    Change.backup,
    Change.trust,
    Change.provision,
    Change.schedule,
    Change.consent
  ]) {
    test(
        'denied and interrupted changes require a check before retrying ${change.name}',
        () {
      final d = change == Change.consent ? lab('Juniper') : lab();
      if (change == Change.schedule) d.apply(Change.provision);
      d.next = Scenario.denied;
      expect(d.apply(change), 'Access denied');
      expect(d.next, Scenario.normal);
      expect(d.reason(change), isNull);
      d.next = Scenario.before;
      expect(d.apply(change), 'Result unknown');
      expect(d.unconfirmed, change);
      for (final other in Change.values) {
        expect(() => d.apply(other), throwsStateError);
      }
      expect(d.checkSettings(), 'Settings unchanged');
      expect(d.reason(change), isNull);
      d.next = Scenario.after;
      expect(d.apply(change), 'Result unknown');
      expect(() => d.apply(change), throwsStateError);
      expect(d.checkSettings(), 'Change confirmed');
      expect(d.reason(change), isNotNull);
      expect(() => d.checkSettings(), throwsStateError);
      if (change == Change.move) expect(d.reason(Change.restore), isNull);
    });
  }

  testWidgets(
      'cancel preserves the scenario and checking a lost reply never repeats a change',
      (t) async {
    final history = LabHistory();
    await t.pumpWidget(OfflineDemo(history: history));
    await t.pumpAndSettle();
    Future<void> press(String label) async {
      final f = find.text(label).first;
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
    }

    if (find.text('Boot options').evaluate().isEmpty) {
      await t.tap(find.byTooltip('Boot options'));
      await t.pumpAndSettle();
    } else {
      await press('Boot options');
    }
    await press('Device lab');
    await press('Normal');
    await press('Disconnect after change');
    await press('Apply lab policy');
    await press('Cancel');
    expect(history.rows, isEmpty);
    await press('Apply lab policy');
    await press('Apply in demo');
    expect(find.text('Schedule wake'), findsNothing);
    expect(history.rows.single['result'], 'Result unknown');
    await press('Juniper');
    expect(find.text('Check settings'), findsNothing);
    await press('Atlas');
    await press('Check settings');
    expect(find.text('Schedule wake'), findsOneWidget);
    expect(history.rows.first['result'], 'Change confirmed');
    expect(history.rows, hasLength(2));
    expect(find.text('Normal'), findsOneWidget);
  });
  for (final width in [340, 1160]) {
    testWidgets('lab review, cancel, recovery and report at $width', (t) async {
      t.view.physicalSize = Size(width.toDouble(), 850);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      if (width == 340) {
        t.platformDispatcher.textScaleFactorTestValue = 1.6;
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      }
      final h = LabHistory();
      await t.pumpWidget(OfflineDemo(history: h));
      await t.pumpAndSettle();
      Future<void> press(String label) async {
        final f = find.text(label).first;
        await t.ensureVisible(f);
        await t.pumpAndSettle();
        await t.tap(f);
        await t.pumpAndSettle();
      }

      if (width == 340) {
        await t.tap(find.byTooltip('Boot options'));
        await t.pumpAndSettle();
      } else {
        await press('Boot options');
      }
      await press('Device lab');
      await press('Beacon');
      expect(
          find.textContaining('Choose another sample device'), findsOneWidget);
      expect(find.textContaining('Boot change unsupported'), findsNothing);
      await press('Atlas');
      expect(find.text('Online · Intel AMT'), findsOneWidget);
      await press('Switch subnet');
      await press('Cancel');
      expect(h.rows, isEmpty);
      await press('Switch subnet');
      await press('Apply in demo');
      expect(find.text('Add recovery admin'), findsNothing);
      expect(find.text('Online · Intel AMT'), findsNothing);
      expect(find.text('Disconnected'), findsOneWidget);
      expect(find.text('Reconnect'), findsOneWidget);
      await press('Restore network settings');
      await press('Apply in demo');
      expect(h.rows, hasLength(2));
      expect(find.text('Online · Intel AMT'), findsOneWidget);
      await press('Activity');
      expect(find.text('Copy JSON'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }
}
