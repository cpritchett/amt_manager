import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'bridge/frb_generated.dart';
import 'models/capabilities.dart';
import 'models/device.dart';
import 'models/tab_session.dart';
import 'screens/desktop_tabs.dart';
import 'providers/capability_provider.dart';
import 'providers/device_provider.dart';
import 'screens/device_detail_screen.dart';
import 'screens/device_list_screen.dart';
import 'screens/kvm_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/terminal_screen.dart';
import 'services/relay_trust.dart';
import 'services/storage_service.dart';
import 'utils/theme.dart';
import 'widgets/startup_gate.dart';

/// A broken or missing native library must not block access to relay settings.
Future<bool> initializeNativeCore({Future<void> Function()? load}) async {
  try {
    await (load ?? RustLib.init)();
    return true;
  } catch (_) {
    // Dynamic loader errors can contain local paths and user names.
    debugPrint('Native core unavailable. Configure a relay in Settings.');
    return false;
  }
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(StartupGate(
    initialize: () async {
      await StorageService().init();
      await initializeNativeCore();
      RelayTrust.instance.onUnknownCertificate = _promptForRelayTrust;
    },
    child: const ProviderScope(child: AmtManagerApp()),
  ));
}

/// Show a blocking dialog asking the user to trust a relay's certificate
/// fingerprint (trust-on-first-use). Returns true when the user confirms.
Future<bool> _promptForRelayTrust(String host, String fingerprint) async {
  final confirmed = await showDialog<bool>(
    context: navigatorKey.currentState!.overlay!.context,
    barrierDismissible: false,
    builder: (context) => AlertDialog(
      title: const Text('Trust relay server?'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Verify the TLS certificate for $host.'),
          const SizedBox(height: 12),
          const Text(
            'Compare this fingerprint with the one the relay shows at startup. '
            'Only continue if they match.',
          ),
          const SizedBox(height: 8),
          SelectableText(
            fingerprint,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
          ),
          const SizedBox(height: 12),
          const Text(
            'AMT Manager will save this fingerprint and block future '
            'connections if it changes.',
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Refuse'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Trust and pin'),
        ),
      ],
    ),
  );
  return confirmed ?? false;
}

/// Root navigator key so services can surface dialogs outside widget context.
final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

class AmtManagerApp extends ConsumerWidget {
  const AmtManagerApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final demo = ref.watch(demoModeProvider);
    Route<dynamic> route(RouteSettings settings,
        [AmtDevice? target, TabSession? session]) {
      final name = settings.name ?? '/';
      final segments = name.split('/').where((s) => s.isNotEmpty).toList();

      if (!demo && name == '/settings') {
        return MaterialPageRoute(builder: (_) => const SettingsScreen());
      }

      // /device/<id> and its sub-routes
      if (segments.isNotEmpty &&
          segments.first == 'device' &&
          segments.length >= 2) {
        final deviceId = Uri.decodeComponent(segments[1]);
        final device = target ?? _findDevice(ref, deviceId);
        if (device != null && device.id == deviceId) {
          switch (segments.length) {
            case 2:
              return MaterialPageRoute(
                builder: (_) => DeviceDetailScreen(device: device),
              );
            case 3:
              final kvm = segments[2] == 'kvm';
              if (kvm || (segments[2] == 'terminal' && !demo)) {
                // Named routes can also be opened without tapping a tile.
                return MaterialPageRoute(
                    builder: (_) => Consumer(
                          builder: (context, ref, _) {
                            final check =
                                ref.watch(capabilitiesProvider(device));
                            if (check.isLoading) {
                              return const Scaffold(
                                  body: Center(
                                      child: CircularProgressIndicator()));
                            }
                            final caps =
                                check.value ?? const DeviceCapabilities();
                            if ((kvm ? caps.kvm : caps.serial).blocked) {
                              return DeviceDetailScreen(device: device);
                            }
                            return kvm
                                ? KvmScreen(device: device, session: session)
                                : TerminalScreen(
                                    deviceId: deviceId, session: session);
                          },
                        ));
              }
          }
        }
      }

      // Unknown route — fall back to the device list with a message.
      return MaterialPageRoute(
        builder: (_) => const DeviceListScreen(),
      );
    }

    return MaterialApp(
      supportedLocales: const [Locale('en'), Locale('en', 'XA')],
      navigatorKey: navigatorKey,
      title: 'AMT Manager',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: ThemeMode.system,
      home: switch (defaultTargetPlatform) {
        TargetPlatform.linux ||
        TargetPlatform.windows ||
        TargetPlatform.macOS =>
          DesktopTabs(route: route),
        _ => const DeviceListScreen(),
      },
      onGenerateRoute: route,
    );
  }

  AmtDevice? _findDevice(WidgetRef ref, String deviceId) {
    final devices = ref.read(devicesProvider).devices;
    for (final device in devices) {
      if (device.id == deviceId) return device;
    }
    return null;
  }
}
