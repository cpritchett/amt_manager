import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import '../models/credential.dart';
import '../models/device.dart';
import '../providers/device_provider.dart';
import '../services/amt_service.dart';
import '../services/manual_device_service.dart';
import '../services/relay_trust.dart';
import '../services/storage_service.dart';
import '../widgets/certificate_dialog.dart';
import '../widgets/hardware.dart';

/// Device detail screen — shows device info and action buttons
class DeviceDetailScreen extends ConsumerStatefulWidget {
  final AmtDevice device;

  const DeviceDetailScreen({super.key, required this.device});

  @override
  ConsumerState<DeviceDetailScreen> createState() => _DeviceDetailScreenState();
}

class _DeviceDetailScreenState extends ConsumerState<DeviceDetailScreen> {
  late AmtDevice _device;
  AmtDevice get device => _device;
  final _amtService = AmtService();
  final _iderService = IderService();

  @override
  void initState() {
    super.initState();
    _device = widget.device;
  }

  @override
  void didUpdateWidget(DeviceDetailScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Refresh when the route rebuilds with an updated device record (e.g.
    // after a certificate fingerprint was captured during connection).
    if (oldWidget.device.id != widget.device.id ||
        oldWidget.device.certFingerprint != widget.device.certFingerprint) {
      setState(() => _device = widget.device);
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  void _showFullError(BuildContext context, String title, Object error) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(title),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520, maxHeight: 360),
          child: SingleChildScrollView(
            child: SelectableText(
              error.toString(),
              style: TextStyle(
                color: Theme.of(ctx).colorScheme.error,
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  bool _sending = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final demo = ref.watch(demoModeProvider);
    final wide = MediaQuery.sizeOf(context).width >= 850 &&
        MediaQuery.textScalerOf(context).scale(14) < 19;
    final details = Card(
        child: Padding(
      padding: const EdgeInsets.all(22),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Device information',
            style: theme.textTheme.titleMedium!
                .copyWith(fontWeight: FontWeight.bold)),
        const SizedBox(height: 14),
        _infoRow(
            'Connection', device.useTls ? 'HTTPS (TLS)' : 'HTTP (unencrypted)'),
        _infoRow('AMT version', device.amtVersion),
        _infoRow('Manufacturer', device.manufacturer),
        _infoRow('Model', device.model),
        _infoRow('Serial number', device.serialNumber),
        _infoRow('UUID', device.uuid),
        _infoRow('Mode', device.managementMode),
      ]),
    ));

    final actions = Card(
        child: Column(children: [
      _action(
          Icons.monitor_outlined,
          'KVM',
          'Remote desktop',
          demo
              ? null
              : () => Navigator.pushNamed(
                  context, '/device/${Uri.encodeComponent(device.id)}/kvm')),
      _action(
          Icons.terminal_rounded,
          'Terminal',
          'Serial over LAN',
          demo
              ? null
              : () => Navigator.pushNamed(context,
                  '/device/${Uri.encodeComponent(device.id)}/terminal')),
      _action(
          Icons.power_settings_new_rounded,
          'Power',
          _sending
              ? 'Sending request…'
              : demo
                  ? 'Preview power controls'
                  : 'Start, shut down or restart',
          _sending ? null : _showPowerDialog),
      const Divider(),
      _action(
          Icons.verified_user_outlined,
          'Certificate',
          'Review the TLS fingerprint',
          demo
              ? null
              : () async {
                  final changed =
                      await showCertificateDialog(context, device: device);
                  if (changed && mounted) {
                    _showMessage('Certificate pin updated for ${device.name}');
                  }
                }),
      _action(Icons.album_outlined, 'IDER', 'Attach or detach an ISO',
          demo ? null : () => _showIderDialog(context)),
    ]));

    return Scaffold(
      appBar: AppBar(
          toolbarHeight: 68,
          title: Text(demo ? 'Offline demo' : 'Devices'),
          actions: [
            if (!demo) ...[
              IconButton(
                  icon: const Icon(Icons.edit_outlined),
                  tooltip: 'Edit device',
                  onPressed: () => _showEditDialog(context)),
              IconButton(
                  icon: const Icon(Icons.key),
                  tooltip: 'Set credentials',
                  onPressed: () => _showCredentialDialog(context)),
              IconButton(
                  icon: const Icon(Icons.delete_outline),
                  tooltip: 'Remove device',
                  onPressed: () => _showDeleteDialog(context)),
              const SizedBox(width: 10),
            ],
          ]),
      body: SafeArea(
          child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1120),
                child: ListView(
                    padding: EdgeInsets.all(wide ? 32 : 16),
                    children: [
                      _identityBanner(wide),
                      const SizedBox(height: 20),
                      if (wide)
                        Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(flex: 6, child: details),
                              const SizedBox(width: 20),
                              Expanded(flex: 5, child: actions),
                            ])
                      else ...[actions, const SizedBox(height: 16), details],
                      if (demo)
                        Padding(
                            padding: const EdgeInsets.only(top: 16),
                            child: Text(
                                'Sample devices only. No network connection or credentials are used.',
                                style: theme.textTheme.bodySmall!
                                    .copyWith(color: colors.onSurfaceVariant))),
                    ]),
              ))),
    );
  }

  Widget _identityBanner(bool wide) {
    final theme = Theme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          gradient: const LinearGradient(
              colors: [Color(0xFF142849), Color(0xFF20448D), Color(0xFF3264CB)],
              begin: Alignment.centerLeft,
              end: Alignment.topRight)),
      child: Padding(
          padding:
              EdgeInsets.symmetric(horizontal: wide ? 32 : 20, vertical: 22),
          child: Row(children: [
            Expanded(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(device.isOnline ? Icons.circle : Icons.circle_outlined,
                        size: 10,
                        color: device.isOnline
                            ? const Color(0xFF6FEAD1)
                            : Colors.white70),
                    const SizedBox(width: 8),
                    Flexible(
                        child: Text(
                            device.isOnline ? 'AMT online' : 'AMT unverified',
                            style: theme.textTheme.labelLarge!
                                .copyWith(color: Colors.white))),
                  ]),
                  const SizedBox(height: 12),
                  Text(device.name,
                      style: (wide
                              ? theme.textTheme.headlineLarge
                              : theme.textTheme.headlineSmall)!
                          .copyWith(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.7)),
                  const SizedBox(height: 4),
                  SelectableText('${device.ipAddress}:${device.managementPort}',
                      style: theme.textTheme.bodyMedium!
                          .copyWith(color: const Color(0xFFDCE9FF))),
                ])),
            const SizedBox(width: 12),
            HardwareArt(
                model: device.model,
                online: device.isOnline,
                size: wide ? 136 : 78),
          ])),
    );
  }

  Widget _infoRow(String label, String value) {
    final theme = Theme.of(context);
    return Padding(
        padding: const EdgeInsets.symmetric(vertical: 9),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
              flex: 4,
              child: Text(label,
                  style: theme.textTheme.bodyMedium!
                      .copyWith(color: theme.colorScheme.onSurfaceVariant))),
          const SizedBox(width: 12),
          Expanded(
              flex: 6,
              child: SelectableText(value.isEmpty ? 'Unknown' : value,
                  style: theme.textTheme.bodyMedium!
                      .copyWith(fontWeight: FontWeight.w600))),
        ]));
  }

  Widget _action(
      IconData icon, String label, String help, VoidCallback? onTap) {
    final theme = Theme.of(context);
    return ListTile(
      enabled: onTap != null,
      onTap: onTap,
      contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 3),
      leading:
          Icon(icon, color: onTap == null ? null : theme.colorScheme.primary),
      title: Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text(help),
      trailing:
          onTap == null ? null : const Icon(Icons.chevron_right, size: 20),
    );
  }

  Future<void> _showPowerDialog() async {
    final target = device;
    final demo = ref.read(demoModeProvider);
    final choice = await showDialog<_PowerChoice>(
        context: context,
        builder: (ctx) => AlertDialog(
              title: Text('Power controls for ${target.name}'),
              scrollable: true,
              content: SizedBox(
                  width: 360,
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    for (final choice in _PowerChoice.values)
                      ListTile(
                          leading: Icon(choice.icon),
                          title: Text(choice.label),
                          onTap: () => Navigator.pop(ctx, choice)),
                  ])),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('Cancel'))
              ],
            ));
    if (!mounted || choice == null) return;
    final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
              scrollable: true,
              title: Text('${choice.label} ${target.name}?'),
              content: Text(
                  '${target.ipAddress}:${target.managementPort}\n\n${choice.effect}${demo ? '\n\nOffline demo. No command will be sent.' : ''}'),
              actions: [
                TextButton(
                    autofocus: true,
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text('Cancel')),
                FilledButton(
                    style: choice.forced
                        ? FilledButton.styleFrom(
                            backgroundColor: Theme.of(ctx).colorScheme.error,
                            foregroundColor: Theme.of(ctx).colorScheme.onError)
                        : null,
                    onPressed: () => Navigator.pop(ctx, true),
                    child: Text(choice.label)),
              ],
            ));
    if (!mounted || confirmed != true) return;
    if (demo) {
      _showMessage('Preview complete. No command sent.');
      return;
    }
    setState(() => _sending = true);
    try {
      final ok = await _amtService.powerAction(target, choice.command);
      _showMessage(ok
          ? 'Request sent to ${target.name}'
          : 'Power request failed for ${target.name}');
    } catch (e) {
      if (mounted) _showFullError(context, 'Power request failed', e);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  /// IDER dialog — attach or detach an ISO image via IDE Redirection.
  void _showIderDialog(BuildContext context) {
    final storage = StorageService();
    final isoController = TextEditingController();

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text('IDER — ${device.name}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Present an ISO image to the managed machine as a virtual '
              'IDE drive. Use a URL the device can reach, e.g. '
              'http://server/deploy.iso.',
            ),
            const SizedBox(height: 12),
            TextField(
              controller: isoController,
              decoration: const InputDecoration(
                labelText: 'ISO path or URL',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () async {
              Navigator.pop(ctx);
              _showMessage('Detaching IDER media…');
              try {
                // Detach any session recorded for this device.
                final sessionId =
                    await storage.getConfig('ider_session_${device.id}');
                if (sessionId == null || sessionId.isEmpty) {
                  _showMessage('No active IDER session for this device');
                  return;
                }
                await _iderService.detachIso(device, sessionId);
                await storage.setConfig('ider_session_${device.id}', '');
                _showMessage('IDER media detached');
              } catch (e) {
                _showMessage('Detach failed: $e');
              }
            },
            child: const Text('Detach'),
          ),
          FilledButton(
            onPressed: () async {
              final isoPath = isoController.text.trim();
              if (isoPath.isEmpty) {
                _showMessage('Enter an ISO path or URL first');
                return;
              }
              Navigator.pop(ctx);
              _showMessage('Attaching $isoPath…');
              try {
                final session = await _iderService.attachIso(device, isoPath);
                await storage.setConfig(
                  'ider_session_${device.id}',
                  session.sessionId,
                );
                _showMessage('ISO attached (session ${session.sessionId})');
              } catch (e) {
                _showMessage('Attach failed: $e');
              }
            },
            child: const Text('Attach'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
  }

  void _showCredentialDialog(BuildContext context) {
    final storage = StorageService();
    final usernameController = TextEditingController(text: 'admin');
    final passwordController = TextEditingController();
    bool showPassword = false;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          return AlertDialog(
            scrollable: true,
            title: const Text('AMT Credentials'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: usernameController,
                  decoration: const InputDecoration(labelText: 'Username'),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: passwordController,
                  obscureText: !showPassword,
                  decoration: InputDecoration(
                    labelText: 'Password',
                    suffixIcon: IconButton(
                      icon: Icon(showPassword
                          ? Icons.visibility_off
                          : Icons.visibility),
                      tooltip: showPassword ? 'Hide password' : 'Show password',
                      onPressed: () =>
                          setDialogState(() => showPassword = !showPassword),
                    ),
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () async {
                  final username = usernameController.text.trim();
                  final password = passwordController.text;
                  if (username.isEmpty) {
                    _showMessage('Username is required');
                    return;
                  }
                  if (password.isEmpty) {
                    _showMessage('Password is required');
                    return;
                  }

                  try {
                    await AmtService().validateCredentials(
                      device,
                      username,
                      password,
                    );
                  } catch (e) {
                    if (ctx.mounted) {
                      _showFullError(
                        ctx,
                        'Credentials rejected; nothing was saved',
                        e,
                      );
                    }
                    return;
                  }

                  try {
                    final now = DateTime.now();
                    await storage.saveCredential(AmtCredential(
                      deviceId: device.id,
                      username: username,
                      passwordEncrypted: password,
                      createdAt: now,
                      updatedAt: now,
                    ));
                  } catch (e) {
                    if (ctx.mounted) {
                      Navigator.pop(ctx);
                    }
                    _showMessage('Could not save credentials: $e');
                    return;
                  }

                  // Best-effort: also push credentials to the relay so relayed
                  // sessions (KVM/SOL/WS-MAN proxy) can authenticate. The relay
                  // keys them by host:port and encrypts at rest with AES-256-GCM.
                  var relaySynced = false;
                  try {
                    final relayUrl = await storage.getRelayServerUrl();
                    if (relayUrl != null) {
                      final client =
                          await RelayTrust.instance.clientFor(relayUrl);
                      final response = await client.post(
                        Uri.parse('$relayUrl/api/credentials'),
                        headers: await storage.relayHeaders(),
                        body: jsonEncode({
                          'host': device.ipAddress,
                          'port': device.managementPort,
                          'username': usernameController.text.trim(),
                          'password': passwordController.text,
                          'useTls': device.useTls,
                        }),
                      );
                      relaySynced = response.statusCode == 200;
                    }
                  } catch (_) {
                    // Relay sync is best-effort; local save already succeeded.
                  }

                  if (ctx.mounted) Navigator.pop(ctx);
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          relaySynced
                              ? 'Credentials saved for ${device.name} and synced to relay'
                              : 'Credentials saved for ${device.name}'
                                  '${await storage.getRelayServerUrl() != null ? ' (relay sync failed)' : ''}',
                        ),
                      ),
                    );
                  }
                },
                child: const Text('Save'),
              ),
            ],
          );
        },
      ),
    );
  }

  void _showEditDialog(BuildContext context) {
    final nameController = TextEditingController(text: device.name);
    final hostController = TextEditingController(text: device.ipAddress);
    final portController =
        TextEditingController(text: device.managementPort.toString());
    bool useTls = device.useTls;
    String? errorText;

    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          Future<void> submit() async {
            final host = hostController.text.trim();
            final port = int.tryParse(portController.text.trim());
            final validation = ManualDeviceService.validateHost(host);
            if (validation != null) {
              setDialogState(() => errorText = validation);
              return;
            }
            if (port == null || port < 1 || port > 65535) {
              setDialogState(
                  () => errorText = 'Port must be between 1 and 65535');
              return;
            }

            final updated = device.copyWith(
              name: nameController.text.trim().isEmpty
                  ? host
                  : nameController.text.trim(),
              ipAddress: host,
              httpPort: useTls ? 16992 : port,
              httpsPort: useTls ? port : 16993,
              useTls: useTls,
              isManual: true,
            );
            final saved =
                await ref.read(devicesProvider.notifier).updateDevice(updated);
            if (!ctx.mounted) return;
            Navigator.pop(ctx);
            if (!mounted) return;
            setState(() => _device = saved);
            _showMessage('${saved.name} updated');
          }

          return AlertDialog(
            scrollable: true,
            title: const Text('Edit Device'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameController,
                  decoration: const InputDecoration(labelText: 'Name'),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: hostController,
                  decoration: InputDecoration(
                    labelText: 'IP address or hostname',
                    errorText: errorText,
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: portController,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'AMT port',
                    helperText: 'TLS: 16993, HTTP: 16992',
                  ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('TLS'),
                  value: useTls,
                  onChanged: (value) {
                    setDialogState(() {
                      useTls = value;
                      portController.text = value ? '16993' : '16992';
                    });
                  },
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: submit,
                child: const Text('Save'),
              ),
            ],
          );
        },
      ),
    );
  }

  void _showDeleteDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('Remove Device'),
        content: Text('Are you sure you want to remove ${device.name}? '
            'Stored credentials will be deleted.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton.tonal(
            onPressed: () async {
              Navigator.pop(ctx);
              try {
                await _amtService.deleteDevice(device);
                await ref
                    .read(devicesProvider.notifier)
                    .removeDevice(device.id);
                if (context.mounted) Navigator.pop(context);
                _showMessage('${device.name} removed');
              } catch (e) {
                _showMessage('Failed to remove device: $e');
              }
            },
            style: FilledButton.styleFrom(backgroundColor: Colors.red.shade400),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
  }
}

enum _PowerChoice {
  on('Power on', 'On', Icons.power_settings_new,
      'Request that this machine start.'),
  shutdown('Shut down', 'GracefulShutdown', Icons.power_off_outlined,
      'Ask the operating system to shut down. Running services will stop.'),
  restart('Force restart', 'ForceRestart', Icons.restart_alt,
      'Restart immediately. Unsaved work may be lost.'),
  off('Force off', 'ForceOff', Icons.power_off,
      'Cut power immediately. Unsaved work may be lost.');

  const _PowerChoice(this.label, this.command, this.icon, this.effect);
  final String label, command, effect;
  final IconData icon;
  bool get forced => this == restart || this == off;
}
