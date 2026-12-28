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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(device.name),
        actions: [
          IconButton(
            icon: const Icon(Icons.edit_outlined),
            tooltip: 'Edit device',
            onPressed: () => _showEditDialog(context),
          ),
          IconButton(
            icon: const Icon(Icons.key),
            tooltip: 'Set credentials',
            onPressed: () => _showCredentialDialog(context),
          ),
          IconButton(
            icon: const Icon(Icons.delete_outline),
            onPressed: () => _showDeleteDialog(context),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // Device info card
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      CircleAvatar(
                        backgroundColor:
                            device.isOnline ? Colors.green : Colors.grey,
                        child:
                            Icon(Icons.circle, size: 12, color: Colors.white),
                      ),
                      const SizedBox(width: 12),
                      Text(
                        device.isOnline ? 'Online' : 'Offline',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ],
                  ),
                  const Divider(),
                  _infoRow('IP Address',
                      '${device.ipAddress}:${device.managementPort}'),
                  _infoRow('AMT Version',
                      device.amtVersion.isEmpty ? 'N/A' : device.amtVersion),
                  _infoRow('Manufacturer', device.manufacturer),
                  _infoRow('Model', device.model),
                  _infoRow(
                      'Serial Number',
                      device.serialNumber.isEmpty
                          ? 'N/A'
                          : device.serialNumber),
                  _infoRow('UUID', device.uuid.isEmpty ? 'N/A' : device.uuid),
                  _infoRow('Management Mode', device.managementMode),
                ],
              ),
            ),
          ),

          const SizedBox(height: 16),

          // Action buttons
          Text(
            'Actions',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          _actionGrid(context),
        ],
      ),
    );
  }

  Widget _infoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 120,
            child: Text(
              label,
              style: TextStyle(color: Colors.grey[600]),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(fontWeight: FontWeight.w500),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  Widget _actionGrid(BuildContext context) {
    final actions = [
      _DeviceAction(
        icon: Icons.monitor,
        label: 'KVM',
        color: Colors.purple,
        route: '/device/${device.id}/kvm',
      ),
      _DeviceAction(
        icon: Icons.terminal,
        label: 'Terminal',
        color: Colors.teal,
        route: '/device/${device.id}/terminal',
      ),
      _DeviceAction(
        icon: Icons.power_settings_new,
        label: 'Power',
        color: Colors.orange,
        onTap: () => _showPowerDialog(context),
      ),
      _DeviceAction(
        icon: Icons.verified_user,
        label: 'Certificate',
        color: Colors.green,
        onTap: () async {
          final changed = await showCertificateDialog(context, device: device);
          if (changed && mounted) {
            _showMessage('Certificate pin updated for ${device.name}');
          }
        },
      ),
      _DeviceAction(
        icon: Icons.album,
        label: 'IDER',
        color: Colors.indigo,
        onTap: () => _showIderDialog(context),
      ),
    ];

    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        mainAxisSpacing: 8,
        crossAxisSpacing: 8,
        childAspectRatio: 1,
      ),
      itemCount: actions.length,
      itemBuilder: (context, index) {
        final action = actions[index];
        return _ActionButton(
          icon: action.icon,
          label: action.label,
          color: action.color,
          onTap:
              action.onTap ?? () => Navigator.pushNamed(context, action.route!),
        );
      },
    );
  }

  /// Power management dialog — sends WS-MAN RequestState to AMT_PowerService.
  void _showPowerDialog(BuildContext context) {
    const powerStates = [
      ('On', Icons.arrow_upward),
      ('ForceOff', Icons.arrow_downward),
      ('GracefulShutdown', Icons.power_settings_new),
      ('ForceRestart', Icons.refresh),
    ];

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Power — ${device.name}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (label, icon) in powerStates)
              ListTile(
                leading: Icon(icon),
                title: Text(label),
                onTap: () async {
                  Navigator.pop(ctx);
                  _showMessage('Sending $label…');
                  try {
                    final ok = await _amtService.powerAction(device, label);
                    _showMessage(ok
                        ? 'Power action "$label" sent'
                        : 'Power action "$label" failed');
                  } catch (e) {
                    _showMessage('Power action failed: $e');
                  }
                },
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
  }

  /// IDER dialog — attach or detach an ISO image via IDE Redirection.
  void _showIderDialog(BuildContext context) {
    final storage = StorageService();
    final isoController = TextEditingController();

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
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
                      tooltip:
                          showPassword ? 'Hide password' : 'Show password',
                      onPressed: () => setDialogState(
                          () => showPassword = !showPassword),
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

class _DeviceAction {
  final IconData icon;
  final String label;
  final Color color;
  final String? route;
  final VoidCallback? onTap;
  _DeviceAction({
    required this.icon,
    required this.label,
    required this.color,
    this.route,
    this.onTap,
  });
}

class _ActionButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onTap;

  const _ActionButton({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 36, color: color),
            const SizedBox(height: 8),
            Text(label, style: const TextStyle(fontSize: 12)),
          ],
        ),
      ),
    );
  }
}
