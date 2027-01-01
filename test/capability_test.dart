import 'dart:async';
import 'dart:convert';

import 'package:amt_manager/demo.dart';
import 'package:amt_manager/widgets/device_card.dart';
import 'package:amt_manager/models/capabilities.dart';
import 'package:amt_manager/models/device.dart';
import 'package:amt_manager/providers/capability_provider.dart';
import 'package:amt_manager/providers/storage_provider.dart';
import 'package:amt_manager/screens/device_detail_screen.dart';
import 'package:amt_manager/screens/kvm_screen.dart';
import 'package:amt_manager/services/amt_service.dart';
import 'package:amt_manager/services/capability_probe.dart';
import 'package:amt_manager/services/device_reads.dart';
import 'package:amt_manager/services/relay_trust.dart';
import 'package:amt_manager/services/storage_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

String envelope(String body) =>
    '<s:Envelope xmlns:s="http://www.w3.org/2003/05/soap-envelope" xmlns:p="urn:fixture"><s:Body>$body</s:Body></s:Envelope>';
const standard =
    '<p:CIM_RegisteredProfile><p:RegisteredName>Intel(R) Standard Manageability</p:RegisteredName>'
    '<p:InstanceID>Intel(r) Standard Manageability</p:InstanceID></p:CIM_RegisteredProfile>';
const full =
    '<p:CIM_RegisteredProfile><p:RegisteredName>Intel(r) AMT</p:RegisteredName>'
    '<p:InstanceID>Intel(r) ME:Intel(r) AMT</p:InstanceID></p:CIM_RegisteredProfile>';
String redirect(int state, {bool listener = true}) =>
    '<p:AMT_RedirectionService><p:EnabledState>$state</p:EnabledState>'
    '<p:ListenerEnabled>$listener</p:ListenerEnabled></p:AMT_RedirectionService>';

Future<DeviceCapabilities> probe(Map<String, String> resources) =>
    CapabilityProbe((action, uri, body) async {
      final value = resources[uri.split('/').last];
      return value == null ? null : envelope(value);
    }).run();

final device = AmtDevice(
    id: 'node',
    name: 'Lab',
    ipAddress: 'example.invalid',
    amtVersion: '16.1',
    lastSeen: DateTime(2026));

class _Storage extends Fake implements StorageService {
  @override
  Future<String?> getRelayServerUrl() async => url;
  String? url = 'https://relay.example';
  @override
  Future<String?> getRelayPin(String key) async =>
      key == 'relay.example:443' ? 'trusted' : null;
  @override
  Future<Map<String, String>> relayHeaders() async =>
      {'X-Relay-Token': 'fixture'};
}

class _CertMismatchReads extends DeviceReads {
  _CertMismatchReads(super.target, super.store, super.trust,
      {required this.shouldFail});
  final bool Function() shouldFail;
  int calls = 0;

  @override
  Future<ReadResource?> open({bool distinguishFaults = false}) async {
    calls++;
    if (shouldFail()) {
      throw CertificatePinRequiredException(target, 'A' * 64);
    }
    return (action, uri, body) async =>
        uri.endsWith('/CIM_RegisteredProfile') ? envelope(full) : null;
  }
}

class _Relay extends Fake implements RelayTrust {
  _Relay(this.handle);
  final Future<String> Function(String) handle;
  final actions = <String>[];
  @override
  Future<http.Client> clientFor(String url) async =>
      MockClient((request) async {
        expect(request.url.toString(), 'https://relay.example/api/wsman/proxy');
        expect(request.headers['X-Relay-Token'], 'fixture');
        final data = jsonDecode(request.body);
        expect(data['deviceId'], 'node');
        final action = data['action'] as String;
        actions.add(action);
        final value = await handle(action);
        return http.Response(
            jsonEncode({'status': 'ok', 'body': envelope(value)}), 200);
      });
}

Widget _details(_Relay relay) => ProviderScope(overrides: [
      capabilityRelayProvider.overrideWithValue(relay),
      storageProvider.overrideWithValue(_Storage()),
    ], child: MaterialApp(home: DeviceDetailScreen(device: device)));

bool enabled(WidgetTester t, String title) => t
    .widget<ListTile>(
        find.ancestor(of: find.text(title), matching: find.byType(ListTile)))
    .enabled;

void main() {
  testWidgets(
      'certificate mismatch surfaces inline warning without caching and clears after recovery',
      (t) async {
    t.view.physicalSize = const Size(1240, 950);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    var mismatch = true;
    var calls = 0;
    final tlsDevice = device.copyWith(useTls: true);
    final relay = _Relay((_) async => '');
    final store = _Storage();
    await t.pumpWidget(ProviderScope(
      overrides: [
        capabilityRelayProvider.overrideWithValue(relay),
        storageProvider.overrideWithValue(store),
        capabilityReadsProvider.overrideWithValue((target, s, trust) {
          final reads =
              _CertMismatchReads(target, s, trust, shouldFail: () => mismatch);
          calls++;
          return reads;
        }),
      ],
      child: MaterialApp(home: DeviceDetailScreen(device: tlsDevice)),
    ));
    await t.pumpAndSettle();
    expect(
        find.text(
            'Certificate changed or needs approval. Review the TLS fingerprint to check capabilities.'),
        findsOneWidget);
    expect(find.text('Review certificate'), findsOneWidget);
    expect(enabled(t, 'Power'), isTrue);
    expect(calls, 1);

    mismatch = false;
    await t.tap(find.byTooltip('Refresh capabilities'));
    await t.pumpAndSettle();
    expect(find.text('Review certificate'), findsNothing);
    expect(find.text('Intel AMT'), findsOneWidget);
    expect(calls, 2);
  });

  testWidgets('a recycled row probes again after setup and recovery',
      (t) async {
    final storage = _Storage()..url = null;
    var online = false;
    final relay = _Relay((action) async {
      if (!online) throw StateError('unavailable');
      return action.contains('CIM_RegisteredProfile') ? full : '';
    });
    final container = ProviderContainer(overrides: [
      capabilityRelayProvider.overrideWithValue(relay),
      storageProvider.overrideWithValue(storage),
    ]);
    addTearDown(container.dispose);
    Future<DeviceCapabilities> visit() async {
      final provider = capabilitiesProvider(device);
      final subscription = container.listen(provider, (_, __) {});
      final value = await container.read(provider.future);
      subscription.close();
      await t.pump(const Duration(milliseconds: 10));
      await t.pump(const Duration(milliseconds: 10));
      return value;
    }

    expect((await visit()).profile, ManagementProfile.unknown);
    expect(relay.actions, isEmpty);
    storage.url = 'https://relay.example';
    expect((await visit()).profile, ManagementProfile.unknown);
    expect(relay.actions, isNotEmpty);
    online = true;
    expect((await visit()).profile, ManagementProfile.amt);
    final calls = relay.actions.length;
    expect((await visit()).profile, ManagementProfile.amt);
    expect(relay.actions.length, calls);
  });
  for (final width in [390.0, 900.0, 1180.0]) {
    testWidgets(
        'inventory shows profiles and KVM without opening a device at $width',
        (t) async {
      t.view.physicalSize = Size(width, 1240);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(const OfflineDemo());
      await t.pumpAndSettle();
      expect(find.text('Management profile'),
          width >= 900 ? findsOneWidget : findsNothing);
      void check(String name, String profile, String? kvm) {
        final row = find.ancestor(
            of: find.text(name), matching: find.byType(DeviceCard));
        expect(find.descendant(of: row, matching: find.text(profile)),
            findsOneWidget);
        if (kvm != null) {
          expect(find.descendant(of: row, matching: find.text(kvm)),
              findsOneWidget);
        }
      }

      check('Atlas', 'Intel AMT', 'KVM enabled');
      check('Juniper', 'Intel AMT', 'KVM disabled');
      check('Beacon', 'Standard Manageability', 'No KVM');
      await t.scrollUntilVisible(find.text('Workshop'), 120,
          scrollable: find.byType(Scrollable).first);
      await t.pumpAndSettle();
      check('Workshop', 'Profile unknown', null);
      expect(
          find.semantics
              .byLabel(RegExp('Beacon.*Standard Manageability, No KVM')),
          findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets(
      'row shares a check with details and picks up refresh after recycling',
      (t) async {
    var standardProfile = true;
    final relay = _Relay((action) async {
      if (action.endsWith('CIM_RegisteredProfile')) {
        return standardProfile ? standard : full;
      }
      if (action.endsWith('AMT_RedirectionService')) return redirect(32771);
      return '';
    });
    final store = _Storage();
    Widget wrap(Widget child) => ProviderScope(overrides: [
          capabilityRelayProvider.overrideWithValue(relay),
          storageProvider.overrideWithValue(store),
        ], child: MaterialApp(home: Scaffold(body: child)));
    final row = DeviceCard(device: device);
    await t.pumpWidget(wrap(row));
    await t.pumpAndSettle();
    expect(find.text('Standard Manageability'), findsOneWidget);
    expect(relay.actions, hasLength(2));
    await t.pumpWidget(wrap(const SizedBox()));
    await t.pumpAndSettle();
    await t.pumpWidget(wrap(row));
    await t.pumpAndSettle();
    expect(find.text('Standard Manageability'), findsOneWidget);
    expect(relay.actions, hasLength(2));
    await t.pumpWidget(wrap(DeviceDetailScreen(device: device)));
    await t.pumpAndSettle();
    // Opening details adds only the six inventory reads. The row's two
    // capability requests are still shared with the detail page.
    expect(
        relay.actions.skip(2).map((a) => a.split('/').last),
        unorderedEquals([
          'CIM_SoftwareIdentity',
          'CIM_BIOSElement',
          'CIM_Processor',
          'CIM_PhysicalMemory',
          'AMT_BootSettingData',
          'AMT_MessageLog',
        ]));
    standardProfile = false;
    await t.tap(find.byTooltip('Refresh capabilities'));
    await t.pumpAndSettle();
    await t.pumpWidget(wrap(row));
    await t.pumpAndSettle();
    expect(find.text('Intel AMT'), findsOneWidget);
    standardProfile = true;
    await t.pumpWidget(
        wrap(DeviceCard(device: device.copyWith(ipAddress: 'other.invalid'))));
    await t.pumpAndSettle();
    expect(find.text('Standard Manageability'), findsOneWidget);
  });

  testWidgets(
      'large inventory limits simultaneous reads and drops queued rows on disposal',
      (t) async {
    final pending = Completer<String>();
    final relay = _Relay((_) => pending.future);
    await t.pumpWidget(ProviderScope(
        overrides: [
          capabilityRelayProvider.overrideWithValue(relay),
          storageProvider.overrideWithValue(_Storage()),
        ],
        child: MaterialApp(
            home: Scaffold(
                body: SingleChildScrollView(
                    child: Column(children: [
          for (var i = 0; i < 15; i++)
            DeviceCard(device: device.copyWith(name: 'Lab $i')),
        ]))))));
    await t.pump();
    expect(relay.actions, hasLength(3));
    await t.pumpWidget(const SizedBox());
    pending.complete(full);
    await t.pumpAndSettle();
    expect(relay.actions, hasLength(3));
    expect(t.takeException(), isNull);
  });

  test('Standard Manageability on a later page prevents all KVM requests',
      () async {
    final requests = <String>[];
    final caps = await CapabilityProbe((action, uri, body) async {
      requests.add(action);
      if (uri.endsWith('/CIM_RegisteredProfile')) {
        if (action == 'Enumerate') {
          return envelope(
              '<p:EnumerationContext>X&amp;Y</p:EnumerationContext>');
        }
        expect(body, contains('>X&amp;Y</e:EnumerationContext>'));
        return envelope('<p:Items>$standard</p:Items><p:EndOfSequence/>');
      }
      expect(uri, endsWith('/AMT_RedirectionService'));
      return envelope(redirect(32771));
    }).run();
    expect(requests, ['Enumerate', 'Pull', 'Get']);
    expect(caps.profile, ManagementProfile.standard);
    expect(caps.kvm, Availability.unsupported);
    expect(caps.serial.blocked || caps.media.blocked, isFalse);
  });

  test('AMT alone does not establish KVM status and firmware can disable it',
      () async {
    for (final (state, mebx, expected) in [
      (2, 'true', Availability.enabled),
      (3, 'true', Availability.disabled),
      (2, 'false', Availability.disabled),
      (0, 'true', Availability.unknown)
    ]) {
      final caps = await probe({
        'CIM_RegisteredProfile': full,
        'CIM_KVMRedirectionSAP':
            '<CIM_KVMRedirectionSAP><EnabledState>$state</EnabledState></CIM_KVMRedirectionSAP>',
        'IPS_KVMRedirectionSettingData':
            '<IPS_KVMRedirectionSettingData><EnabledByMEBx>$mebx</EnabledByMEBx></IPS_KVMRedirectionSettingData>',
      });
      expect(caps.profile, ManagementProfile.amt);
      expect(caps.kvm, expected);
    }
  });

  test('recognizes the exact subsystem even when the profile is missing',
      () async {
    for (final (label, expected) in [
      ('AMT', ManagementProfile.amt),
      ('Standard Manageability', ManagementProfile.standard)
    ]) {
      final caps = await probe({
        'CIM_ComputerSystem':
            '<p:CIM_ComputerSystem><p:ElementName>Intel® $label Subsystem</p:ElementName></p:CIM_ComputerSystem>'
      });
      expect(caps.profile, expected);
    }
  });

  test('faults, malformed XML, ambiguous names and conflicts remain unknown',
      () async {
    for (final value in [
      '<s:Fault>$standard</s:Fault>',
      '<Broken>',
      full + standard,
      standard.replaceFirst('Standard Manageability', 'AMT'),
      '<RegisteredName>Intel(r) AMT</RegisteredName>'
    ]) {
      final caps = await probe({
        'CIM_RegisteredProfile': value,
        'CIM_ComputerSystem':
            '<CIM_ComputerSystem><ElementName>My AMT Subsystem</ElementName></CIM_ComputerSystem>'
      });
      expect(caps.profile, ManagementProfile.unknown);
      expect(caps.kvm.blocked || caps.serial.blocked || caps.media.blocked,
          isFalse);
    }
  });

  test('limits an endless enumeration without accepting a partial answer',
      () async {
    var pages = 0;
    final caps = await CapabilityProbe((action, uri, body) async {
      if (!uri.endsWith('CIM_RegisteredProfile')) return null;
      pages++;
      return envelope('$standard<EnumerationContext>next</EnumerationContext>');
    }).run();
    expect(pages, 8);
    expect(caps.profile, ManagementProfile.unknown);
  });

  test('SOL and IDER have independent enablement and a common listener',
      () async {
    for (final (state, serial, media) in [
      (32768, false, false),
      (32769, false, true),
      (32770, true, false),
      (32771, true, true)
    ]) {
      final caps = await probe({'AMT_RedirectionService': redirect(state)});
      expect(caps.serial.blocked, !serial);
      expect(caps.media.blocked, !media);
    }
    final off = await probe(
        {'AMT_RedirectionService': redirect(32771, listener: false)});
    expect(off.serial.blocked && off.media.blocked && off.kvm.blocked, isTrue);
  });

  testWidgets(
      'relay capabilities gate individual actions and refresh without changing power',
      (t) async {
    t.view.physicalSize = const Size(1240, 950);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    var before = true;
    final relay = _Relay((action) async {
      if (action.endsWith('CIM_RegisteredProfile')) {
        return before ? standard : full;
      }
      if (action.endsWith('AMT_RedirectionService')) {
        return redirect(before ? 32769 : 32770);
      }
      return '';
    });
    await t.pumpWidget(_details(relay));
    await t.pumpAndSettle();
    expect(find.text('Standard Manageability'), findsOneWidget);
    expect(enabled(t, 'KVM'), isFalse);
    expect(enabled(t, 'Terminal'), isFalse);
    expect(enabled(t, 'IDER'), isTrue);
    expect(enabled(t, 'Power'), isTrue);
    before = false;
    await t.tap(find.byTooltip('Refresh capabilities'));
    await t.pumpAndSettle();
    expect(find.text('Intel AMT'), findsOneWidget);
    expect(enabled(t, 'KVM'), isTrue);
    expect(enabled(t, 'Terminal'), isTrue);
    expect(enabled(t, 'IDER'), isFalse);
    expect(relay.actions, everyElement(matches(r'^(Get|Enumerate|Pull)@')));
  });

  testWidgets(
      'timeout keeps the known profile and a late reply cannot change it',
      (t) async {
    final pending = Completer<String>();
    final relay = _Relay((action) async =>
        action.endsWith('CIM_RegisteredProfile') ? standard : pending.future);
    await t.pumpWidget(_details(relay));
    await t.pump();
    await t.pump(const Duration(seconds: 13));
    await t.pumpAndSettle();
    expect(enabled(t, 'KVM'), isFalse);
    expect(enabled(t, 'Terminal'), isTrue);
    pending.complete(redirect(32768));
    await t.pumpAndSettle();
    expect(enabled(t, 'Terminal'), isTrue);
    expect(
        relay.actions.map((a) => a.split('/').last),
        unorderedEquals([
          'CIM_SoftwareIdentity',
          'CIM_RegisteredProfile',
          'AMT_RedirectionService',
        ]));
    expect(find.textContaining('Could not refresh inventory'), findsOneWidget);
  });

  testWidgets('leaving during a probe stops subsequent reads', (t) async {
    final pending = Completer<String>();
    final relay = _Relay((_) => pending.future);
    await t.pumpWidget(_details(relay));
    await t.pump();
    await t.pumpWidget(const SizedBox());
    pending.complete(full);
    await t.pumpAndSettle();
    expect(relay.actions.map((a) => a.split('/').last),
        unorderedEquals(['CIM_RegisteredProfile', 'CIM_SoftwareIdentity']));
    expect(t.takeException(), isNull);
  });

  testWidgets(
      'offline Beacon explains the missing KVM and guards a named route',
      (t) async {
    t.view.physicalSize = const Size(1240, 950);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(const OfflineDemo());
    await t.pumpAndSettle();
    await t.tap(find.text('Beacon'));
    await t.pumpAndSettle();
    expect(find.text('Unavailable on Standard Manageability'), findsOneWidget);
    expect(enabled(t, 'KVM'), isFalse);
    expect(enabled(t, 'Power'), isTrue);
    Navigator.of(t.element(find.text('KVM'))).pushNamed('/device/Beacon/kvm');
    await t.pumpAndSettle();
    expect(find.byType(KvmScreen), findsNothing);
    expect(find.text('Standard Manageability'), findsOneWidget);
  });
}
