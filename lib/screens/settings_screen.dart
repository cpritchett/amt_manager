import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import '../providers/inventory_cache.dart';
import '../bridge/frb_generated.dart';
import '../providers/storage_provider.dart';
import '../widgets/support_report.dart';

/// Settings screen for app configuration
class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  final _relayController = TextEditingController();
  final _tokenController = TextEditingController();
  bool _isLoading = true;
  bool _showToken = false;
  bool _saving = false;
  String? _urlError;
  bool _loadFailed = false;
  bool _relayConfigured = false;
  Map<String, String> _relayPins = const {};
  Map<String, String> _devicePins = const {};

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  Future<void> _loadSettings() async {
    final storage = ref.read(storageProvider);
    try {
      final url = await storage.getRelayServerUrl();
      final token = await storage.getRelayToken();
      final pins = await storage.getDevicePins();
      final relays = await storage.getRelayPins();
      if (!mounted) return;
      setState(() {
        _relayController.text = url ?? '';
        _relayConfigured = url?.trim().isNotEmpty ?? false;
        _tokenController.text = token ?? '';
        _devicePins = pins;
        _relayPins = relays;
        _isLoading = false;
        _loadFailed = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _loadFailed = true;
        });
      }
    }
  }

  Future<void> _saveSettings() async {
    final url = _relayController.text.trim().replaceFirst(RegExp(r'/+$'), '');
    final token = _tokenController.text.trim();
    final uri = Uri.tryParse(url);
    if (url.isNotEmpty &&
        (uri == null ||
            uri.scheme != 'https' ||
            uri.host.isEmpty ||
            uri.userInfo.isNotEmpty ||
            uri.hasQuery ||
            uri.hasFragment)) {
      setState(() => _urlError =
          'Enter an HTTPS address without a username, password, query string or fragment.');
      return;
    }
    setState(() {
      _saving = true;
      _urlError = null;
    });
    final storage = ref.read(storageProvider);
    try {
      ref.invalidate(inventoryCacheProvider);
      if (url.isEmpty) {
        await storage.deleteConfig('relay_server_url');
      } else {
        await storage.setRelayServerUrl(url);
      }
      _relayConfigured = url.isNotEmpty;
      await storage.setRelayToken(token);
      if (!mounted) return;
      _relayController.text = url;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Settings saved')),
      );
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text(
                  'Could not save all settings. Check the relay address and keychain access.')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _removePin(String id, {bool relay = false}) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove certificate pin?'),
        content: Text(relay
            ? 'Close active sessions and verify the new fingerprint for $id with the relay operator before approving it.'
            : 'You will need to verify the fingerprint for $id again.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Remove pin')),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    final storage = ref.read(storageProvider);
    try {
      if (relay) {
        ref.invalidate(inventoryCacheProvider);
        await storage.deleteRelayPin(id);
        final pins = await storage.getRelayPins();
        if (mounted) setState(() => _relayPins = pins);
        return;
      }
      ref.read(inventoryCacheProvider).forget(id);
      await storage.deleteDevicePin(id);
      final pins = await storage.getDevicePins();
      if (mounted) setState(() => _devicePins = pins);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text(
                  'Could not update certificate pins. Reload settings to check.')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
        actions: [
          TextButton.icon(
            icon: const Icon(Icons.description_outlined, size: 19),
            label: const Text('Support'),
            onPressed: () {
              final report = SupportReport(
                platform: defaultTargetPlatform,
                native: RustLib.instance.initialized,
                settings: _isLoading
                    ? SettingsRead.loading
                    : _loadFailed
                        ? SettingsRead.unavailable
                        : SettingsRead.ready,
                relayConfigured: _relayConfigured,
                relayPins: _relayPins.isNotEmpty,
                devicePins: _devicePins.isNotEmpty,
              );
              showDialog<void>(
                  context: context,
                  builder: (_) => SupportReportDialog(report: report));
            },
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _loadFailed
              ? Center(
                  child: TextButton.icon(
                      icon: const Icon(Icons.refresh),
                      onPressed: _loadSettings,
                      label: const Text('Retry loading settings')))
              : SafeArea(
                  child: Align(
                      alignment: Alignment.topCenter,
                      child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 760),
                          child: _settingsList()))),
    );
  }

  Widget _settingsList() {
    final theme = Theme.of(context);
    final heading =
        theme.textTheme.titleMedium!.copyWith(fontWeight: FontWeight.bold);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        // Relay Server Configuration
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Relay server',
                  style: heading,
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _relayController,
                  enabled: !_saving,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  decoration: InputDecoration(
                    errorText: _urlError,
                    errorMaxLines: 3,
                    helperMaxLines: 4,
                    labelText: 'Server URL',
                    hintText: 'https://localhost:3001',
                    prefixIcon: const Icon(Icons.cloud_outlined),
                    helperText:
                        'Use an https:// address. The first time you connect, '
                        'verify the relay’s certificate fingerprint.',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _tokenController,
                  enabled: !_saving,
                  autocorrect: false,
                  enableSuggestions: false,
                  obscureText: !_showToken,
                  decoration: InputDecoration(
                    labelText: 'Access token',
                    hintText: 'Enter the relay’s RELAY_AUTH_TOKEN',
                    prefixIcon: const Icon(Icons.vpn_key),
                    suffixIcon: IconButton(
                      icon: Icon(
                          _showToken ? Icons.visibility_off : Icons.visibility),
                      tooltip: _showToken ? 'Hide token' : 'Show token',
                      onPressed: () => setState(() => _showToken = !_showToken),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton(
                    onPressed: _saving ? null : _saveSettings,
                    child: Text(_saving ? 'Saving…' : 'Save changes'),
                  ),
                ),
              ],
            ),
          ),
        ),

        const SizedBox(height: 16),

        // Pinned certificates section
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Pinned certificates',
                  style: heading,
                ),
                const SizedBox(height: 8),
                for (final entry in _relayPins.entries)
                  ListTile(
                    leading: const Icon(Icons.dns_outlined),
                    title: Text('Relay · ${entry.key}'),
                    subtitle: Text(entry.value,
                        style: const TextStyle(
                            fontFamily: 'monospace', fontSize: 12)),
                    trailing: IconButton(
                      tooltip: 'Remove relay pin',
                      onPressed: () => _removePin(entry.key, relay: true),
                      icon: const Icon(Icons.link_off),
                    ),
                  ),
                if (_devicePins.isEmpty)
                  const ListTile(
                    leading: Icon(Icons.verified_user_outlined),
                    title: Text('No device pins stored'),
                    subtitle: Text(
                      'Pin a device certificate from its detail screen',
                    ),
                  )
                else
                  for (final entry in _devicePins.entries)
                    ListTile(
                      leading: const Icon(Icons.verified_user),
                      title: Text(entry.key),
                      subtitle: Text(
                        entry.value,
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 12,
                        ),
                      ),
                      trailing: IconButton(
                        icon: const Icon(Icons.link_off),
                        tooltip: 'Remove pin',
                        onPressed: () => _removePin(entry.key),
                      ),
                    ),
              ],
            ),
          ),
        ),

        const SizedBox(height: 16),

        Card(
            child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Local storage', style: heading),
                      const SizedBox(height: 8),
                      const Text(
                          'AMT Manager encrypts each password and certificate. Device details remain readable. Unlock your system keychain to use saved credentials. Keep backups secure because older databases may contain a fallback key.'),
                    ]))),
        const SizedBox(height: 24),
        Text('$appVersionLabel  ·  Apache 2.0',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall!
                .copyWith(color: theme.colorScheme.onSurfaceVariant)),
        const SizedBox(height: 12),
      ],
    );
  }

  @override
  void dispose() {
    _relayController.dispose();
    _tokenController.dispose();
    super.dispose();
  }
}
