import 'package:material_ui/material_ui.dart';

import '../utils/theme.dart';

/// Keep providers that read credentials and trust pins behind a working store.
class StartupGate extends StatefulWidget {
  const StartupGate({super.key, required this.initialize, required this.child});

  final Future<void> Function() initialize;
  final Widget child;

  @override
  State<StartupGate> createState() => _StartupGateState();
}

class _StartupGateState extends State<StartupGate> {
  late Future<bool> _attempt = _open();

  Future<bool> _open() async {
    try {
      await widget.initialize();
      return true;
    } catch (_) {
      // Handle even immediate retry failures before the next frame. Loader
      // and database exceptions may include local paths or private values.
      return false;
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<bool>(
        future: _attempt,
        builder: (context, state) {
          final ready = state.connectionState == ConnectionState.done;
          if (ready && state.data == true) return widget.child;
          return MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: AppTheme.lightTheme,
            darkTheme: AppTheme.darkTheme,
            home: Scaffold(
              body: SafeArea(
                child: Center(
                  child: !ready
                      ? const CircularProgressIndicator(
                          semanticsLabel: 'Opening local storage')
                      : _StorageRecovery(
                          onRetry: () => setState(() {
                            _attempt = _open();
                          }),
                        ),
                ),
              ),
            ),
          );
        },
      );
}

class _StorageRecovery extends StatelessWidget {
  const _StorageRecovery({required this.onRetry});
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.storage_rounded,
                size: 36, color: theme.colorScheme.primary),
            const SizedBox(height: 20),
            Text('Can’t open local storage',
                style: theme.textTheme.headlineSmall),
            const SizedBox(height: 12),
            const Text(
                'AMT Manager needs access to saved settings and trusted certificates before it can connect.'),
            const SizedBox(height: 12),
            const Text(
                'Check that your account can write to its data folder and that the full app is installed. Keep your existing data when repairing the installation.'),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Try again'),
            ),
          ],
        ),
      ),
    );
  }
}
