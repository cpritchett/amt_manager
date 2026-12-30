import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../models/credential.dart';
import '../models/device.dart';
import '../services/amt_service.dart';
import '../services/recovery.dart';
import '../services/relay_trust.dart';
import '../services/storage_service.dart';
import 'certificate_dialog.dart';
import 'flow_text.dart';

typedef CredentialCheck = Future<void> Function(AmtDevice, String, String);

class CredentialDialog extends StatefulWidget {
  const CredentialDialog({super.key, required this.target, this.validate});
  final AmtDevice target;
  final CredentialCheck? validate;

  @override
  State<CredentialDialog> createState() => _CredentialDialogState();
}

class _CredentialDialogState extends State<CredentialDialog> {
  final _user = TextEditingController(text: 'admin');
  final _password = TextEditingController();
  bool _visible = false;
  FlowText? _progress;
  String? _error;
  bool _cancelled = false;

  @override
  void dispose() {
    _user.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<String> _sync(
      StorageService store, String user, String password) async {
    final device = widget.target;
    final result = 'Credentials saved for ${device.name}';
    try {
      final url = await store.getRelayServerUrl();
      if (url == null) return result;
      final client = await RelayTrust.instance.clientFor(url);
      try {
        final response = await client
            .post(Uri.parse('$url/api/credentials'),
                headers: await store.relayHeaders(),
                body: jsonEncode({
                  'host': device.ipAddress,
                  'port': device.managementPort,
                  'username': user,
                  'password': password,
                  'useTls': device.useTls
                }))
            .timeout(const Duration(seconds: 15));
        Failure.checkRelay(response.statusCode);
        if (jsonDecode(response.body)['status'] != 'ok') throw Failure.relay;
        return '$result and synced to the relay';
      } finally {
        client.close();
      }
    } catch (e) {
      return 'Saved credentials for ${device.name} in this app. Couldn’t confirm whether the relay saved them. ${Failure.from(e, viaRelay: true).message}';
    }
  }

  Future<void> _submit() async {
    if (_progress != null) return;
    final user = _user.text.trim();
    final password = _password.text;
    if (user.isEmpty || password.isEmpty) {
      setState(() => _error = 'Enter a username and password.');
      return;
    }
    setState(() {
      _progress = FlowText.checking;
      _visible = false;
      _error = null;
    });
    try {
      Future<void> validate() => (widget.validate ??
              AmtService().validateCredentials)(widget.target, user, password)
          .timeout(const Duration(seconds: 30));
      try {
        await validate();
      } on CertificatePinRequiredException catch (error) {
        if (!mounted ||
            _cancelled ||
            ModalRoute.of(context)?.isCurrent != true) {
          return;
        }
        final changed = await showCertificateDialog(context,
            device: error.device,
            observedFingerprint: error.observedFingerprint);
        if (!mounted || _cancelled) return;
        if (!changed) {
          setState(() => _progress = null);
          return;
        }
        await validate();
      }
      if (!mounted || _cancelled || ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      setState(() => _progress = FlowText.saving);
      final store = StorageService();
      final now = DateTime.now();
      await store.saveCredential(AmtCredential(
          deviceId: widget.target.id,
          username: user,
          passwordEncrypted: password,
          createdAt: now,
          updatedAt: now));
      final result = await _sync(store, user, password);
      if (mounted) Navigator.pop(context, result);
    } catch (e) {
      if (!mounted || _cancelled) return;
      setState(() {
        _error = _progress == FlowText.saving
            ? 'Check whether your credentials were saved on this device.'
            : '${Failure.from(e).message} Nothing was saved.';
        _progress = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final busy = _progress != null;
    final target = widget.target;
    return PopScope(
      canPop: _progress != FlowText.saving,
      onPopInvokedWithResult: (popped, _) {
        if (popped) _cancelled = true;
      },
      child: AlertDialog(
        scrollable: true,
        title: Text(FlowText.credentials.of(context)),
        content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                  '${target.name}\n${target.ipAddress}:${target.managementPort}'),
              const SizedBox(height: 16),
              TextField(
                  controller: _user,
                  readOnly: busy,
                  autofocus: true,
                  textInputAction: TextInputAction.next,
                  decoration: InputDecoration(
                      labelText: FlowText.username.of(context))),
              const SizedBox(height: 12),
              TextField(
                  controller: _password,
                  readOnly: busy,
                  obscureText: !_visible,
                  autocorrect: false,
                  enableSuggestions: false,
                  onSubmitted: (_) => _submit(),
                  decoration: InputDecoration(
                      labelText: FlowText.password.of(context),
                      suffixIcon: IconButton(
                          tooltip: _visible ? 'Hide password' : 'Show password',
                          icon: Icon(_visible
                              ? Icons.visibility_off
                              : Icons.visibility),
                          onPressed: busy
                              ? null
                              : () => setState(() => _visible = !_visible)))),
              if (_error != null)
                Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Semantics(
                        liveRegion: true,
                        child: Text(localized(context, _error!),
                            style: TextStyle(
                                color: Theme.of(context).colorScheme.error)))),
            ]),
        actions: [
          TextButton(
              onPressed: _progress == FlowText.saving
                  ? null
                  : () {
                      _cancelled = true;
                      Navigator.pop(context);
                    },
              child: Text(FlowText.cancel.of(context))),
          FilledButton(
              onPressed: busy ? null : _submit,
              child: Semantics(
                  liveRegion: true,
                  child: Text((_progress ?? FlowText.save).of(context)))),
        ],
      ),
    );
  }
}
