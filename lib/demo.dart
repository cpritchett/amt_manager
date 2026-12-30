/// A separate entry point keeps sample hosts out of live discovery, the
/// credential store and the native core. Run with flutter run -t lib/demo.dart.
library;

import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'demo/change_lab.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'demo/boot_plan.dart';
import 'demo/admin_screen.dart';
import 'providers/admin_preview.dart';
import 'main.dart' show AmtManagerApp;
import 'models/capabilities.dart';
import 'models/device.dart';
import 'providers/capability_provider.dart';
import 'providers/device_provider.dart';
import 'providers/kvm_provider.dart';
import 'widgets/kvm_preview.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  var history = LabHistory();
  if (const bool.fromEnvironment('DEMO_HISTORY')) {
    try {
      final dir = await getApplicationSupportDirectory();
      history = LabHistory(File('${dir.path}/amt-demo-history.json'));
      await history.load();
    } catch (_) {
      history.failed = true;
    }
  }
  runApp(OfflineDemo(history: history));
}

class OfflineDemo extends StatelessWidget {
  const OfflineDemo({super.key, this.history});
  final LabHistory? history;

  @override
  Widget build(BuildContext context) => ProviderScope(
        overrides: [
          demoModeProvider.overrideWithValue(true),
          capabilitiesProvider
              .overrideWith((ref, target) async => _capabilities(target.id)),
          adminPreviewProvider.overrideWithValue(
              (devices) => AdminScreen(history: history, hosts: [
                    for (final d in devices)
                      SampleHost(d, _capabilities(d.id).profile),
                  ])),
          kvmFactoryProvider.overrideWithValue(KvmPreview.new),
          devicesProvider.overrideWith(_SampleDevices.new),
        ],
        child: const AmtManagerApp(),
      );
}

class _SampleDevices extends DevicesNotifier {
  @override
  DevicesState build() {
    const fixtures = [
      ('Atlas', '192.0.2.10', 'Compute', 'Rack server', '16.1.30', true, false),
      (
        'Nightingale',
        'media.lab.example',
        'Media',
        'NUC 12 Pro',
        '16.1.25',
        true,
        true
      ),
      (
        'Orion',
        '192.0.2.34',
        'Backup',
        'OptiPlex Micro',
        '14.0.45',
        false,
        false
      ),
      (
        'Juniper',
        '192.0.2.37',
        'Workstation',
        'Precision Tower',
        '15.0.42',
        true,
        false
      ),
      (
        'Beacon',
        '192.0.2.102',
        'Network',
        'ProDesk Mini',
        '16.1.30',
        true,
        false
      ),
      (
        'Workshop',
        'bench.lab.example',
        'Test bench',
        'Latitude Notebook',
        '',
        false,
        true
      ),
    ];
    return DevicesState(devices: [
      for (final (name, host, tag, model, firmware, online, manual) in fixtures)
        AmtDevice(
            id: name,
            name: name,
            ipAddress: host,
            model: model,
            amtVersion: firmware,
            isOnline: online,
            isManual: manual,
            tags: [tag, if (manual) 'manual'],
            lastSeen: DateTime.now()),
    ]);
  }
}

DeviceCapabilities _capabilities(String id) => switch (id) {
      'Beacon' => const DeviceCapabilities(profile: ManagementProfile.standard),
      'Juniper' => const DeviceCapabilities(
          profile: ManagementProfile.amt, kvmState: Availability.disabled),
      'Workshop' => const DeviceCapabilities(),
      _ => const DeviceCapabilities(
          profile: ManagementProfile.amt, kvmState: Availability.enabled),
    };
