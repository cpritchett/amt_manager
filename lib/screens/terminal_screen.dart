import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:xterm/xterm.dart';

import '../bridge/api.dart' as bridge;
import '../bridge/frb_generated.dart';
import '../models/device.dart';
import '../models/tab_session.dart';
import '../providers/device_provider.dart';
import '../services/amt_service.dart';
import '../services/recovery.dart';
import '../services/relay_trust.dart';
import '../services/storage_service.dart';
import '../widgets/certificate_dialog.dart';
import '../widgets/flow_text.dart';

/// Only the ticket query is supplied by the start response. Keep the approved
/// HTTPS authority and the fixed serial path even for an absolute ticket URL.
Uri serialSocketUri(String url, String ticket) {
  final relay = Uri.parse(url);
  if (relay.scheme != 'https' ||
      relay.host.isEmpty ||
      relay.userInfo.isNotEmpty) {
    throw Failure.relay;
  }
  return relay
      .replace(
          scheme: 'wss', path: '/ws/serial', query: Uri.parse(ticket).query)
      .removeFragment();
}

/// Terminal screen for Serial-over-LAN (SOL).
///
/// Desktop mode connects directly to the device's CIRA redirection port
/// (16994/16995) through the Rust core, which keeps the SOL stream alive in
/// the background; this screen polls it and forwards keystrokes.
///
/// When the Rust core is unavailable (mobile), the screen falls back to the
/// relay server: POST /api/serial/start registers a session, then serial
/// bytes are tunneled over the returned WebSocket. The relay performs the
/// CIRA handshake on the AMT device's redirection port and frames keystrokes
/// as SOL data messages.
class TerminalScreen extends ConsumerStatefulWidget {
  final String deviceId;
  final TabSession? session;

  final StorageService? storage;
  final RelayTrust? relay;
  const TerminalScreen(
      {super.key,
      required this.deviceId,
      this.session,
      this.storage,
      this.relay});

  @override
  ConsumerState<TerminalScreen> createState() => _TerminalScreenState();
}

class _TerminalScreenState extends ConsumerState<TerminalScreen> {
  late final StorageService _storage = widget.storage ?? StorageService();
  late final RelayTrust _relay = widget.relay ?? RelayTrust.instance;
  late Terminal _terminal;
  late TerminalController _controller;
  WebSocketChannel? _wsChannel;
  StreamSubscription<dynamic>? _subscription;
  Future<void> Function()? _stopRelay;
  Failure? _failure;
  CertificatePinRequiredException? _review;
  int _attempt = 0;
  bool _current(int attempt) => mounted && attempt == _attempt;
  bool _isConnected = false;
  bool _isConnecting = false;
  int _baudRate = 115200;
  bool _readOnly = false;

  void _disarm() => setState(() => _readOnly = true);

  // Direct-mode state (Rust core SOL session).
  BigInt? _solSessionId;
  Timer? _solPollTimer;

  @override
  void initState() {
    super.initState();
    widget.session?.releaseInput = _disarm;
    _terminal = Terminal(
      maxLines: 2000,
      // xterm invokes onOutput with escape sequences produced by keystrokes;
      // forward them verbatim to the device's serial line.
      onOutput: (data) {
        if (_readOnly || widget.session?.active == false) return;
        final sol = _solSessionId;
        if (sol != null && _isConnected) {
          try {
            bridge.solWrite(sessionId: sol, data: utf8.encode(data));
          } catch (_) {
            // The pump task will report the disconnect on the next poll.
          }
          return;
        }
        final sink = _wsChannel?.sink;
        if (sink != null && _isConnected) {
          sink.add(utf8.encode(data));
        }
      },
    );
    _controller = TerminalController();
  }

  @override
  void dispose() {
    widget.session?.releaseInput = null;
    unawaited(_release());
    _controller.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    if (_isConnecting || _isConnected) return;
    widget.session?.value = SessionStatus.opening;
    final attempt = ++_attempt;
    setState(() {
      _isConnecting = true;
      _failure = null;
      _review = null;
    });
    try {
      await (RustLib.instance.initialized
              ? _connectDirect(attempt)
              : _connectViaRelay(attempt))
          .timeout(const Duration(seconds: 30));
    } catch (e) {
      if (_current(attempt)) {
        if (e is CertificatePinRequiredException) _review = e;
        _lost(Failure.from(e, viaRelay: !RustLib.instance.initialized));
      }
    } finally {
      if (_current(attempt)) {
        widget.session?.value = SessionStatus.serial;
        setState(() => _isConnecting = false);
      }
    }
  }

  void _lost(Failure failure) {
    widget.session?.value = SessionStatus.lost;
    unawaited(_release());
    setState(() {
      _failure = failure;
      _isConnecting = false;
      _isConnected = false;
    });
  }

  /// Connect directly to the device's CIRA redirection port via the Rust
  /// core (desktop mode).
  Future<void> _connectDirect(int attempt) async {
    final devices = ref.read(devicesProvider).devices;
    final AmtDevice? device =
        devices.where((d) => d.id == widget.deviceId).firstOrNull;
    if (device == null) {
      throw Exception('Device ${widget.deviceId} not found');
    }
    final credential = await _storage.getCredential(widget.deviceId);
    final password = await _storage.getPassword(widget.deviceId);
    if (password == null) {
      throw Exception('No credentials found for device ${device.name}');
    }
    final username = credential?.username ?? 'admin';

    final sessionId = await bridge.solOpenSession(
      host: device.ipAddress,
      username: username,
      password: password,
      useTls: device.useTls,
      certFingerprint: await verifiedDevicePin(_storage, device),
    );

    if (!_current(attempt)) {
      bridge.solClose(sessionId: sessionId);
      return;
    }
    _solSessionId = sessionId;
    // Poll the Rust-side SOL pump for incoming serial bytes and disconnects.
    _solPollTimer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      final id = _solSessionId;
      if (id == null || !mounted) return;
      try {
        if (bridge.solIsClosed(sessionId: id)) {
          _lost(Failure.expired);
          return;
        }
        final data = bridge.solRead(sessionId: id);
        if (data.isNotEmpty) {
          _terminal.write(utf8.decode(data, allowMalformed: true));
        }
      } catch (e) {
        _lost(Failure.from(e));
      }
    });

    setState(() => _isConnected = true);
    _terminal.write(
        'Connected to ${widget.deviceId} at $_baudRate baud (direct).\r\n');
  }

  void _stopSolPolling() {
    _solPollTimer?.cancel();
    _solPollTimer = null;
    final id = _solSessionId;
    if (id != null) {
      bridge.solClose(sessionId: id);
      _solSessionId = null;
    }
  }

  Future<void> _connectViaRelay(int attempt) async {
    final url = await _storage.getRelayServerUrl();
    if (url == null) throw Failure.relay;
    final headers = await _storage.relayHeaders();
    final client = await _relay.clientFor(url);
    if (!_current(attempt)) {
      client.close();
      return;
    }
    String? id;
    _stopRelay = () async {
      try {
        if (id != null) {
          await client
              .post(Uri.parse('$url/api/serial/stop'),
                  headers: headers, body: jsonEncode({'sessionId': id}))
              .timeout(const Duration(seconds: 5));
        }
      } finally {
        client.close();
      }
    };
    final http.Response response = await client.post(
        Uri.parse('$url/api/serial/start'),
        headers: headers,
        body: jsonEncode({'deviceId': widget.deviceId}));
    if (!_current(attempt)) return;
    Failure.checkRelay(response.statusCode);
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    if (data['status'] == 'error') throw Failure.from(data['message'] ?? '');
    id = data['sessionId'] as String;
    final uri = serialSocketUri(url, data['wsUrl'] as String);
    final channel = await _relay.connectWebSocket(uri);
    if (!_current(attempt)) {
      await channel.sink.close();
      return;
    }
    _wsChannel = channel;
    await channel.ready;
    if (!_current(attempt)) return;
    _subscription = channel.stream.listen((message) {
      if (!_current(attempt)) return;
      if (message is List<int>) {
        _terminal.write(utf8.decode(message, allowMalformed: true));
      } else if (message is String) {
        _terminal.write(message);
      }
    }, onError: (Object error) {
      if (_current(attempt)) _lost(Failure.from(error, viaRelay: true));
    }, onDone: () {
      if (_current(attempt)) _lost(Failure.expired);
    });
    setState(() => _isConnected = true);
  }

  Future<void> _release() async {
    ++_attempt;
    _stopSolPolling();
    final subscription = _subscription;
    final channel = _wsChannel;
    final stop = _stopRelay;
    _subscription = null;
    _wsChannel = null;
    _stopRelay = null;
    // Start every cleanup even if one of the transports has failed.
    await Future.wait([
      if (subscription != null) subscription.cancel(),
      if (channel != null) channel.sink.close().then<void>((_) {}),
      if (stop != null) stop(),
    ].map((f) =>
        f.timeout(const Duration(seconds: 5)).catchError((Object _) {})));
  }

  Future<void> _disconnect() async {
    widget.session?.value = SessionStatus.idle;
    setState(() {
      _isConnected = false;
      _isConnecting = true;
    });
    await _release();
    if (mounted) {
      setState(() => _isConnecting = false);
      _terminal.write('\r\nDisconnected.\r\n');
    }
  }

  /// Ask the operator to confirm disconnecting an active session. Returns
  /// `true` when the user chose to disconnect, `false` to stay on the page.
  Future<bool> _confirmDisconnect() async {
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Disconnect terminal?'),
        content: const Text(
          'Leaving this screen will disconnect the terminal.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Disconnect'),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  Future<void> _handleBack() async {
    if (_isConnected) {
      final confirmed = await _confirmDisconnect();
      if (!confirmed) return;
      await _disconnect();
    }
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final name = ref
        .watch(devicesProvider)
        .devices
        .where((d) => d.id == widget.deviceId)
        .firstOrNull
        ?.name;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          tooltip: 'Back',
          onPressed: _handleBack,
        ),
        title: Text(name ?? 'Terminal', overflow: TextOverflow.ellipsis),
        actions: [
          if (_isConnected && _readOnly)
            TextButton(
              onPressed: () => setState(() => _readOnly = false),
              style: TextButton.styleFrom(foregroundColor: Colors.white),
              child: const Text('Enable input'),
            ),
          if (!_isConnected)
            FilledButton(
              onPressed: _isConnecting ? null : _connect,
              child: Text(_isConnecting
                  ? 'Connecting…'
                  : _failure == null
                      ? 'Connect'
                      : FlowText.reconnect.of(context)),
            )
          else
            FilledButton.tonal(
              onPressed: _disconnect,
              child: const Text('Disconnect'),
            ),
          PopupMenuButton<int>(
            enabled: !_isConnected,
            tooltip:
                'Baud rate for display only. AMT sets the connection speed.',
            onSelected: (value) => setState(() => _baudRate = value),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 9600, child: Text('9600')),
              PopupMenuItem(value: 19200, child: Text('19200')),
              PopupMenuItem(value: 38400, child: Text('38400')),
              PopupMenuItem(value: 57600, child: Text('57600')),
              PopupMenuItem(value: 115200, child: Text('115200')),
            ],
          ),
        ],
      ),
      body: Column(children: [
        if (_failure != null)
          Semantics(
              liveRegion: true,
              child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(localized(context, _failure!.message)))),
        if (_review case final review?)
          TextButton(
              onPressed: () => showCertificateDialog(context,
                  device: review.device,
                  observedFingerprint: review.observedFingerprint),
              child: const Text('Review certificate')),
        Expanded(
            child: TerminalView(
          _terminal,
          controller: _controller,
          readOnly: _readOnly,
          theme: TerminalThemes.whiteOnBlack,
        ))
      ]),
    );
  }
}
