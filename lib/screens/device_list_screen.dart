import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../providers/device_provider.dart';
import '../services/discovery_service.dart';
import '../services/manual_device_service.dart';
import '../services/relay_trust.dart';
import '../services/storage_service.dart';
import '../services/amt_service.dart';
import '../models/credential.dart';
import '../models/device.dart';
import '../widgets/device_card.dart';
import '../widgets/certificate_dialog.dart';
import '../widgets/empty_state.dart';

/// Main device list screen — shows discovered AMT devices
class DeviceListScreen extends ConsumerStatefulWidget {
  const DeviceListScreen({super.key});

  @override
  ConsumerState<DeviceListScreen> createState() => _DeviceListScreenState();
}

class _DeviceListScreenState extends ConsumerState<DeviceListScreen> {
  final _searchController = TextEditingController();

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _showFullError(BuildContext context, String title, Object error) {
    final message = error.toString();
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520, maxHeight: 360),
          child: SingleChildScrollView(
            child: SelectableText(
              message,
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

  /// Prompt the operator to confirm a device's TLS certificate fingerprint.
  ///
  /// Shows the certificate dialog directly (with the freshly observed
  /// fingerprint) and returns `true` when a pin was stored for the device,
  /// so the caller can retry the connection.
  Future<bool> _promptCertificatePin(
    BuildContext context,
    CertificatePinRequiredException error,
  ) async {
    final storage = StorageService();
    if (!context.mounted) return false;

    // Show the same certificate dialog used on the device detail page, with
    // the observed fingerprint pre-loaded so the operator can pin it here.
    final changed = await showCertificateDialog(
      context,
      device: error.device,
      observedFingerprint: error.observedFingerprint,
    );
    if (!changed) return false;

    // The operator may have pinned or unpinned in the dialog; check whether
    // a pin now exists so the connection can be retried.
    final pin = await storage.getDevicePin(error.device.id);
    return pin != null && pin.isNotEmpty;
  }

  @override
  Widget build(BuildContext context) {
    final devices = ref.watch(filteredDevicesProvider);
    final state = ref.watch(devicesProvider);
    final query = ref.watch(searchQueryProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('AMT Manager'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: () => ref.read(devicesProvider.notifier).refresh(),
            tooltip: 'Refresh',
          ),
          PopupMenuButton<String>(
            onSelected: (value) {
              if (value == 'settings') {
                Navigator.pushNamed(context, '/settings');
              } else if (value == 'advanced-scan') {
                _showAdvancedScanDialog(context);
              } else if (value == 'local-scan') {
                ref.read(devicesProvider.notifier).refresh();
              }
            },
            itemBuilder: (_) => [
              const PopupMenuItem(
                value: 'local-scan',
                child: Row(children: [
                  Icon(Icons.radar),
                  SizedBox(width: 12),
                  Text('Scan local network')
                ]),
              ),
              const PopupMenuItem(
                value: 'advanced-scan',
                child: Row(children: [
                  Icon(Icons.settings_input_antenna),
                  SizedBox(width: 12),
                  Text('Advanced scan')
                ]),
              ),
              const PopupMenuItem(
                value: 'settings',
                child: Row(children: [
                  Icon(Icons.settings),
                  SizedBox(width: 12),
                  Text('Settings')
                ]),
              ),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          // Search bar
          Padding(
            padding: const EdgeInsets.all(16),
            child: TextField(
              controller: _searchController,
              decoration: InputDecoration(
                hintText: 'Search devices...',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: query.isNotEmpty
                    ? IconButton(
                        icon: const Icon(Icons.clear),
                        onPressed: () {
                          ref.read(searchQueryProvider.notifier).setQuery('');
                          _searchController.clear();
                        },
                      )
                    : null,
              ),
              onChanged: (value) =>
                  ref.read(searchQueryProvider.notifier).setQuery(value),
            ),
          ),

          // Status bar
          if (state.isLoading)
            const LinearProgressIndicator()
          else if (state.error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(
                state.error!,
                style: TextStyle(color: Colors.red.shade400),
              ),
            ),

          // Device list
          Expanded(
            child: devices.isEmpty
                ? EmptyState(
                    icon: Icons.devices,
                    title: 'No devices found',
                    subtitle: state.isLoading
                        ? 'Discovering AMT devices...'
                        : 'Tap Scan to find Intel AMT devices on your '
                            'network, or Add to enter an IP address.',
                  )
                : ReorderableListView.builder(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    buildDefaultDragHandles: false,
                    itemCount: devices.length,
                    onReorderItem: query.isEmpty
                        ? (oldIndex, newIndex) => ref
                            .read(devicesProvider.notifier)
                            .reorderDevice(oldIndex, newIndex)
                        : (_, __) {},
                    itemBuilder: (context, index) {
                      final device = devices[index];
                      return ReorderableDelayedDragStartListener(
                        key: ValueKey(device.id),
                        index: index,
                        child: DeviceCard(
                          device: device,
                          showDragHandle: query.isEmpty,
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
      floatingActionButton: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          FloatingActionButton.extended(
            heroTag: 'add-device',
            onPressed: () => _showAddDeviceDialog(context),
            icon: const Icon(Icons.add),
            label: const Text('Add'),
          ),
          const SizedBox(width: 12),
          FloatingActionButton.extended(
            heroTag: 'scan-devices',
            onPressed: () => _showAdvancedScanDialog(context),
            icon: const Icon(Icons.radar),
            label: const Text('Advanced Scan'),
          ),
        ],
      ),
    );
  }

  void _showAdvancedScanDialog(BuildContext context) {
    final rangeController = TextEditingController();
    String? errorText;

    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          Future<void> scan({required bool local}) async {
            final range = local ? '' : rangeController.text.trim();
            if (!local) {
              final validation = DiscoveryService.validateScanRange(range);
              if (validation != null) {
                setDialogState(() => errorText = validation);
                return;
              }
            }
            Navigator.pop(ctx);
            await ref.read(devicesProvider.notifier).refresh(
                  range: range.isEmpty ? null : range,
                );
          }

          return AlertDialog(
            title: const Text('Advanced Scan'),
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Scan a specific network, subnet, IP address, or IP range.',
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: rangeController,
                    autofocus: true,
                    decoration: const InputDecoration(
                      labelText: 'Network or subnet',
                      hintText: '192.168.1.0/24',
                      helperText:
                          'Examples: 192.168.1.0/24, 192.168.1.50, or 192.168.1.1-192.168.1.254',
                      helperMaxLines: 3,
                    ),
                    onSubmitted: (_) => scan(local: false),
                  ),
                  if (errorText != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      errorText!,
                      style: TextStyle(
                        color: Theme.of(ctx).colorScheme.error,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => scan(local: true),
                child: const Text('Scan Local Network'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => scan(local: false),
                child: const Text('Scan'),
              ),
            ],
          );
        },
      ),
    );
  }

  /// Dialog for manually adding a device by IP address or hostname,
  /// mirroring MeshCommander's "Add Computer" flow.
  /// Ask the operator whether to update an existing device that shares the
  /// same stable id as the host being added. Returns `true` to proceed with
  /// the update, `false` to cancel.
  Future<bool> _confirmUpdateExistingDevice(BuildContext context) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Device already exists'),
        content: const Text(
          'A device with this address is already in your list. '
          'Do you want to update it with the new details?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Update'),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  void _showAddDeviceDialog(BuildContext context) {
    final hostController = TextEditingController();
    final nameController = TextEditingController();
    final portController = TextEditingController(text: '16993');
    final usernameController = TextEditingController(text: 'admin');
    final passwordController = TextEditingController();
    bool useTls = true;
    bool showPassword = false;
    String? errorText;
    bool connecting = false;
    // Incremented whenever the user cancels an in-flight connection so any
    // still-running submit() can detect that its result is stale.
    int cancelToken = 0;
    void Function(void Function())? updateDialog;
    BuildContext? addDialogCtx;

    // Clears the captured dialog references when a dialog is dismissed so
    // a stale StatefulBuilder can never receive setState calls.
    void clearDialogRefs() {
      updateDialog = null;
      addDialogCtx = null;
    }

    Future<void> submit() async {
      if (connecting) return; // Prevent duplicate submissions.
      final tokenAtStart = cancelToken;
      // True once the user has cancelled this submission's connection work.
      bool isCancelled() => cancelToken != tokenAtStart;
      // Applies dialog state only while this submission is still active and
      // its dialog is still mounted; a dismissed or replaced dialog must not
      // receive setState calls.
      void dialogState(void Function() fn) {
        if (isCancelled()) return;
        final ctx = addDialogCtx;
        if (ctx == null || !ctx.mounted) return;
        updateDialog?.call(fn);
      }
      final defaultPort = useTls ? 16993 : 16992;
      final port = int.tryParse(portController.text.trim()) ?? defaultPort;
      if (port < 1 || port > 65535) {
        dialogState(
            () => errorText = 'Port must be between 1 and 65535');
        return;
      }
      final validationError =
          ManualDeviceService.validateHost(hostController.text);
      if (validationError != null) {
        dialogState(() => errorText = validationError);
        return;
      }
      final username = usernameController.text.trim();
      final password = passwordController.text;
      if (username.isEmpty) {
        dialogState(() => errorText = 'Enter a username');
        return;
      }
      if (password.isEmpty) {
        dialogState(() => errorText = 'Enter a password');
        return;
      }
      connecting = true;
      dialogState(() => errorText = null);
      try {
        final host = hostController.text.trim();
        final deviceId = ManualDeviceService.stableDeviceId(host);
        final temporaryDevice = AmtDevice(
          id: deviceId,
          name: nameController.text.trim().isEmpty
              ? host
              : nameController.text.trim(),
          ipAddress: host,
          httpPort: useTls ? 16992 : port,
          httpsPort: useTls ? port : 16993,
          useTls: useTls,
          tags: const ['manual'],
          isManual: true,
          lastSeen: DateTime.now(),
        );

        // If a device with the same stable id already exists (e.g. it was
        // discovered by a scan or added earlier), ask before overwriting.
        final existingDevice = ref
            .read(devicesProvider)
            .devices
            .where((d) => d.id == deviceId)
            .firstOrNull;
        if (existingDevice != null) {
          // Dismiss the add dialog while the confirmation popup is shown so
          // it can never be left behind showing "Connecting…".
          Navigator.pop(addDialogCtx!);
          clearDialogRefs();
          final updateExisting = await _confirmUpdateExistingDevice(context);
          if (!context.mounted) return;
          // Reopen the add dialog with the previously entered values, both
          // after confirming the update and after cancelling the prompt.
          var confirmedUpdate = !updateExisting;
          await showDialog<void>(
            context: context,
            builder: (ctx2) => StatefulBuilder(
              builder: (ctx3, setDialogState2) {
                updateDialog = setDialogState2;
                addDialogCtx = ctx3;
                return _buildAddDeviceDialog(
                  ctx3,
                  hostController: hostController,
                  nameController: nameController,
                  portController: portController,
                  usernameController: usernameController,
                  passwordController: passwordController,
                  useTls: useTls,
                  showPassword: showPassword,
                  errorText: errorText,
                  connecting: connecting,
                  onSubmit: () {
                    if (confirmedUpdate) {
                      submit();
                    } else {
                      // Re-ask for confirmation before proceeding.
                      Navigator.pop(ctx3);
                      clearDialogRefs();
                      _confirmUpdateExistingDevice(context).then((ok) {
                        confirmedUpdate = ok;
                        if (ok && context.mounted) submit();
                      });
                    }
                  },
                  onCancel: () => Navigator.pop(ctx3),
                  onToggleShowPassword: () => setDialogState2(
                      () => showPassword = !showPassword),
                  onTlsChanged: (value) {
                    setDialogState2(() {
                      useTls = value;
                      portController.text = value ? '16993' : '16992';
                    });
                  },
                );
              },
            ),
          ).whenComplete(clearDialogRefs);
          // The reopened dialog was dismissed without confirming the update.
          if (!confirmedUpdate || !context.mounted) return;
        }
        // Validate credentials first; the stored device is only updated or
        // added after a successful connection below.
        await AmtService().validateCredentials(
          temporaryDevice,
          username,
          password,
        );

        final storage = StorageService();

        if (!context.mounted) return;

        // Keep the dialog open while connecting so the user sees progress,
        // cannot resubmit, and can cancel the pending connection.
        dialogState(() => errorText = null);
        bool connected = false;
        try {
          // Pass the typed credentials through so the connection test does
          // not depend on stored credentials, which do not exist yet for a
          // first-time add.
          connected = await ref
              .read(devicesProvider.notifier)
              .connectToDevice(
                temporaryDevice,
                overrideUsername: username,
                overridePassword: password,
              );
        } on CertificatePinRequiredException catch (pinError) {
          if (isCancelled() || !context.mounted) return;
          // The device needs its certificate confirmed before it can be
          // used. Show the certificate dialog directly, which also
          // re-attempts the connection once the pin is stored.
          final confirmed = await _promptCertificatePin(context, pinError);
          if (isCancelled() || !context.mounted) return;
          if (confirmed) {
            connected = await ref
                .read(devicesProvider.notifier)
                .connectToDevice(
                  temporaryDevice,
                  overrideUsername: username,
                  overridePassword: password,
                );
          }
        }
        connecting = false;
        // If the user cancelled while the connection was in flight, leave
        // the dialog up so they can adjust and retry; just drop this result.
        if (isCancelled()) return;
        if (!context.mounted) return;
        if (!connected) {
          final error =
              ref.read(devicesProvider).error ?? 'Connection failed';
          _showFullError(context, 'Device connection failed', error);
          return;
        }

        // Connection succeeded — now persist the device and credentials.
        final AmtDevice device;
        if (existingDevice != null) {
          // Update the existing entry in place so its position and any
          // stored pin are preserved.
          device = await ref.read(devicesProvider.notifier).updateDevice(
                temporaryDevice.copyWith(id: existingDevice.id),
              );
        } else {
          device = await ref.read(devicesProvider.notifier).addManualDevice(
                host: host,
                name: nameController.text,
                httpsPort: port,
                useTls: useTls,
              );
        }
        final now = DateTime.now();
        try {
          await storage.saveCredential(AmtCredential(
            deviceId: device.id,
            username: username,
            passwordEncrypted: password,
            createdAt: now,
            updatedAt: now,
          ));
        } catch (e) {
          if (!isCancelled() && context.mounted) {
            _showFullError(context, 'Credential storage failed', e);
          }
          return;
        }

        try {
          final relayUrl = await storage.getRelayServerUrl();
          if (relayUrl != null) {
            final client = await RelayTrust.instance.clientFor(relayUrl);
            await client.post(
              Uri.parse('$relayUrl/api/credentials'),
              headers: await storage.relayHeaders(),
              body: jsonEncode({
                'host': device.ipAddress,
                'port': device.managementPort,
                'username': username,
                'password': password,
                'useTls': device.useTls,
              }),
            );
          }
        } catch (_) {
          // Local credentials are still usable for direct desktop connections.
        }

        if (!context.mounted) return;
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(existingDevice != null
                ? 'Updated and connected to ${hostController.text.trim()}'
                : 'Added and connected to ${hostController.text.trim()}'),
          ),
        );
      } catch (e) {
        connecting = false;
        dialogState(() => errorText = 'Could not add device');
        if (!isCancelled() && context.mounted) {
          _showFullError(context, 'Could not add device', e);
        }
      }
    }

    showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          updateDialog = setDialogState;
          addDialogCtx = ctx;
          return PopScope(
            canPop: !connecting,
            child: _buildAddDeviceDialog(
              ctx,
              hostController: hostController,
              nameController: nameController,
              portController: portController,
              usernameController: usernameController,
              passwordController: passwordController,
              useTls: useTls,
              showPassword: showPassword,
              errorText: errorText,
              connecting: connecting,
              onSubmit: submit,
              onCancel: () {
                if (connecting) {
                  // Cancel the in-flight connection but keep the dialog up
                  // so the user can adjust and retry.
                  cancelToken++;
                  connecting = false;
                  setDialogState(() => errorText = 'Connection cancelled');
                } else {
                  clearDialogRefs();
                  Navigator.pop(ctx);
                }
              },
              onToggleShowPassword: () =>
                  setDialogState(() => showPassword = !showPassword),
              onTlsChanged: (value) {
                setDialogState(() {
                  useTls = value;
                  portController.text = value ? '16993' : '16992';
                });
              },
            ),
          );
        },
      ),
    ).whenComplete(clearDialogRefs);
  }

  /// Builds the Add Device dialog contents. Shared by the initial dialog and
  /// the reopened dialog shown after confirming a device update.
  Widget _buildAddDeviceDialog(
    BuildContext ctx, {
    required TextEditingController hostController,
    required TextEditingController nameController,
    required TextEditingController portController,
    required TextEditingController usernameController,
    required TextEditingController passwordController,
    required bool useTls,
    required bool showPassword,
    required String? errorText,
    required bool connecting,
    required VoidCallback onSubmit,
    required VoidCallback onCancel,
    required VoidCallback onToggleShowPassword,
    required ValueChanged<bool> onTlsChanged,
  }) {
    return AlertDialog(
      title: const Text('Add Device'),
      content: SizedBox(
        width: 420,
        height: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: hostController,
                decoration: const InputDecoration(
                  labelText: 'IP address or hostname',
                  hintText: '192.168.1.100',
                ),
                autofocus: true,
                onSubmitted: (_) => onSubmit(),
              ),
              if (errorText != null) ...[
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  constraints: const BoxConstraints(maxHeight: 160),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Theme.of(ctx).colorScheme.errorContainer,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: SingleChildScrollView(
                    child: SelectableText(
                      errorText,
                      style: TextStyle(
                        color: Theme.of(ctx).colorScheme.onErrorContainer,
                      ),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 8),
              TextField(
                controller: nameController,
                decoration: const InputDecoration(
                  labelText: 'Name (optional)',
                  hintText: 'Defaults to the IP address',
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: portController,
                decoration: const InputDecoration(
                  labelText: 'AMT port',
                  helperText: 'TLS: 16993, HTTP: 16992',
                ),
                keyboardType: TextInputType.number,
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('TLS'),
                subtitle: Text(
                    useTls ? 'Use HTTPS on 16993' : 'Use HTTP on 16992'),
                value: useTls,
                onChanged: onTlsChanged,
              ),
              const Divider(),
              TextField(
                controller: usernameController,
                decoration: const InputDecoration(
                  labelText: 'Username',
                  hintText: 'admin',
                ),
                onSubmitted: (_) => onSubmit(),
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
                    onPressed: onToggleShowPassword,
                  ),
                ),
                onSubmitted: (_) => onSubmit(),
              ),
            ],
          ),
        ),
      ),
      actions: [
        if (connecting)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                SizedBox(width: 12),
                Text('Connecting…'),
              ],
            ),
          ),
        TextButton(
          onPressed: onCancel,
          child: Text(connecting ? 'Cancel connection' : 'Cancel'),
        ),
        FilledButton(
          onPressed: connecting ? null : onSubmit,
          child: Text(connecting ? 'Connecting…' : 'Add & Connect'),
        ),
      ],
    );
  }
}
