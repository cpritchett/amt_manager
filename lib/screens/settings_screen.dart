import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../providers/storage_provider.dart';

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
  Map<String, String> _devicePins = const {};

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  Future<void> _loadSettings() async {
    final storage = ref.read(storageProvider);
    final url = await storage.getRelayServerUrl();
    if (url != null) {
      _relayController.text = url;
    }
    final token = await storage.getRelayToken();
    if (token != null && token.isNotEmpty) {
      _tokenController.text = token;
    }
    final pins = await storage.getDevicePins();
    setState(() {
      _devicePins = pins;
      _isLoading = false;
    });
  }

  Future<void> _saveSettings() async {
    final storage = ref.read(storageProvider);
    await storage.setRelayServerUrl(_relayController.text.trim());
    await storage.setRelayToken(_tokenController.text.trim());
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Settings saved')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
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
                          'Relay Server',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _relayController,
                          decoration: const InputDecoration(
                            labelText: 'Server URL',
                            hintText: 'https://localhost:3001',
                            prefixIcon: Icon(Icons.cloud),
                            helperText:
                                'The relay always serves TLS. Use https:// — '
                                'the first connection asks you to confirm the '
                                'server certificate fingerprint.',
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _tokenController,
                          obscureText: !_showToken,
                          decoration: InputDecoration(
                            labelText: 'Auth token',
                            hintText:
                                'Must match RELAY_AUTH_TOKEN on the relay',
                            prefixIcon: const Icon(Icons.vpn_key),
                            suffixIcon: IconButton(
                              icon: Icon(_showToken
                                  ? Icons.visibility_off
                                  : Icons.visibility),
                              tooltip: _showToken
                                  ? 'Hide token'
                                  : 'Show token',
                              onPressed: () => setState(
                                  () => _showToken = !_showToken),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Align(
                          alignment: Alignment.centerRight,
                          child: FilledButton(
                            onPressed: _saveSettings,
                            child: const Text('Save'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 16),

                // Security section
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Security',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 8),
                        ListTile(
                          leading: const Icon(Icons.key),
                          title: const Text('Master Key'),
                          subtitle: const Text(
                              'Stored in OS keychain (flutter_secure_storage)'),
                          trailing: const Icon(Icons.check_circle,
                              color: Colors.green),
                        ),
                        ListTile(
                          leading: const Icon(Icons.lock_outline),
                          title: const Text('Encryption'),
                          subtitle: const Text(
                              'AES-256-GCM per field; database itself is plain SQLite'),
                          trailing: const Icon(Icons.check_circle,
                              color: Colors.green),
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
                          'Pinned Certificates',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 8),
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
                                onPressed: () async {
                                  final storage = ref.read(storageProvider);
                                  final messenger =
                                      ScaffoldMessenger.of(context);
                                  await storage.deleteDevicePin(entry.key);
                                  final pins = await storage.getDevicePins();
                                  if (!mounted) return;
                                  setState(() => _devicePins = pins);
                                  messenger.showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        'Pin removed for ${entry.key}',
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 16),

                // About section
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'About',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: 8),
                        const ListTile(
                          leading: Icon(Icons.info_outline),
                          title: Text('Version'),
                          subtitle: Text('0.0.1'),
                        ),
                        const ListTile(
                          leading: Icon(Icons.code),
                          title: Text('License'),
                          subtitle: Text('Apache 2.0'),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
    );
  }

  @override
  void dispose() {
    _relayController.dispose();
    _tokenController.dispose();
    super.dispose();
  }
}
