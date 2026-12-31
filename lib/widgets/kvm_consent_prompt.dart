import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/device.dart';
import '../services/kvm_consent.dart';

/// An inline prompt belongs to one console, including when its tab is hidden.
class KvmConsentPrompt extends StatefulWidget {
  const KvmConsentPrompt(
      {super.key,
      required this.device,
      required this.client,
      required this.initial,
      required this.complete,
      required this.demo});
  final AmtDevice device;
  final KvmConsent client;
  final ConsentStatus initial;
  final ValueChanged<bool> complete;
  final bool demo;

  @override
  State<KvmConsentPrompt> createState() => _KvmConsentPromptState();
}

class _KvmConsentPromptState extends State<KvmConsentPrompt> {
  static const _limit = Duration(seconds: 10);
  final _code = TextEditingController();
  late final _client = widget.client;
  late ConsentState _state = widget.initial.state;
  Timer? _deadline, _poll;
  bool _owned = false, _busy = false, _done = false;
  String? _error;
  ConsentFailure? _failure;

  @override
  void initState() {
    super.initState();
    _watch();
  }

  void _watch() {
    if (_state == ConsentState.required) return;
    _deadline ??=
        Timer(widget.initial.timeout, () => _fail(ConsentFailure.expired));
    if (_state == ConsentState.requested) {
      _poll = Timer(const Duration(seconds: 1), () => _run(_refresh));
    }
  }

  Future<void> _refresh({bool rejected = false}) async {
    final status = await _client.status().timeout(_limit);
    if (_done || _failure != null) return;
    _state = status.state;
    if (_state == ConsentState.ready) {
      _owned = false;
      if (rejected) {
        _fail(ConsentFailure.uncertain);
      } else {
        _finish(true);
      }
    } else if (_state == ConsentState.required) {
      _owned = false;
      _fail(ConsentFailure.expired);
    } else {
      _watch();
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_done || _busy || _failure != null) return;
    setState(() => _busy = true);
    try {
      await action();
    } on ConsentFailure catch (error) {
      _fail(error);
    } catch (_) {
      _fail(ConsentFailure.uncertain);
    } finally {
      if (!_done) {
        setState(() => _busy = false);
      }
      if (_done || _failure != null) {
        await _cleanup();
      }
    }
  }

  Future<void> _request() async {
    await _client.request().timeout(_limit);
    _owned = true;
    if (_done) return;
    _state = ConsentState.requested;
    _watch();
    await _refresh();
  }

  Future<void> _submit() async {
    final code = _code.text;
    if (code.length != 6) {
      _error = 'Enter all six digits.';
      return;
    }
    _code.clear();
    _error = null;
    final accepted = await _client.submit(code).timeout(_limit);
    if (accepted) _owned = false;
    if (_done || _failure != null) return;
    if (!accepted) {
      _error = 'The device rejected the code. Check the digits and try again.';
    }
    await _refresh(rejected: !accepted);
    if (accepted && !_done && _failure == null) _fail(ConsentFailure.uncertain);
  }

  void _fail(ConsentFailure error) {
    if (_done || _failure != null) return;
    _deadline?.cancel();
    _poll?.cancel();
    _code.clear();
    setState(() => _failure = error);
    if (!_busy) unawaited(_cleanup());
  }

  void _finish(bool granted) {
    if (_done) return;
    _stop();
    widget.complete(granted);
  }

  void _stop() {
    if (_done) return;
    _done = true;
    _deadline?.cancel();
    _poll?.cancel();
    if (!_busy) unawaited(_cleanup());
  }

  bool _closed = false;
  Future<void> _cleanup() async {
    if (_closed) return;
    _closed = true;
    try {
      // Never cancel a prompt already present when this console opened.
      if (_owned) {
        final status = await _client.status().timeout(_limit);
        if (status.state == ConsentState.requested ||
            status.state == ConsentState.displayed) {
          await _client.cancel().timeout(_limit);
        }
      }
    } catch (_) {
      // The controller also enforces its own display timeout.
    } finally {
      _client.close();
    }
  }

  @override
  void dispose() {
    _stop();
    _code.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.device;
    final type = Theme.of(context).textTheme;
    final enter = _state == ConsentState.displayed;
    final request = _state == ConsentState.required;
    return Center(
        child: SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Card(
            child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(children: [
                  Icon(Icons.verified_user_outlined,
                      color: Theme.of(context).colorScheme.primary),
                  const SizedBox(width: 12),
                  Expanded(
                      child: Text('Remote access consent',
                          style: type.titleLarge)),
                ]),
                const SizedBox(height: 12),
                Text('${d.name} · ${d.ipAddress}', style: type.titleSmall),
                const SizedBox(height: 12),
                Semantics(
                    liveRegion: true,
                    child: Text(_failure?.message ??
                        (request
                            ? 'Ask someone at this computer to approve remote access. They’ll see a six-digit code on its screen.'
                            : enter
                                ? 'Ask the person at the computer for the code on their screen.'
                                : 'Waiting for the computer to display a code…'))),
                if (_failure == null && enter) ...[
                  const SizedBox(height: 18),
                  if (widget.demo)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 18),
                      child: Text('Demo code: 042681',
                          style: type.titleMedium?.copyWith(
                              color: Theme.of(context).colorScheme.primary)),
                    ),
                  TextField(
                    controller: _code,
                    autofocus: true,
                    enabled: !_busy,
                    decoration: InputDecoration(
                        labelText: 'Six-digit code',
                        errorText: _error,
                        errorMaxLines: 3),
                    keyboardType: TextInputType.number,
                    obscureText: true,
                    enableSuggestions: false,
                    autocorrect: false,
                    autofillHints: null,
                    enableIMEPersonalizedLearning: false,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(6)
                    ],
                    onSubmitted: (_) => _run(_submit),
                  ),
                ],
                const SizedBox(height: 20),
                if (_busy) const LinearProgressIndicator(),
                Wrap(alignment: WrapAlignment.end, spacing: 10, children: [
                  TextButton(
                      onPressed: () => _finish(false),
                      child: Text(_failure == null ? 'Cancel' : 'Back to KVM')),
                  if (_failure == null && (request || enter))
                    FilledButton(
                        onPressed: _busy
                            ? null
                            : () => _run(request ? _request : _submit),
                        child: Text(request ? 'Request code' : 'Connect')),
                ]),
              ]),
        )),
      ),
    ));
  }
}
