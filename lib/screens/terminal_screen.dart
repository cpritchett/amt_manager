import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:xterm/xterm.dart';

import '../bridge/api.dart' as bridge;
import '../bridge/frb_generated.dart';
import '../models/device.dart';
import '../providers/device_provider.dart';
import '../services/relay_trust.dart';
import '../services/storage_service.dart';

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

  const TerminalScreen({super.key, required this.deviceId});

  @override
  ConsumerState<TerminalScreen> createState() => _TerminalScreenState();
}

class _TerminalScreenState extends ConsumerState<TerminalScreen> {
  final StorageService _storage = StorageService();
  late Terminal _terminal;
  late TerminalController _controller;
  WebSocketChannel? _wsChannel;
  bool _isConnected = false;
  bool _isConnecting = false;
  int _baudRate = 115200;

  // Direct-mode state (Rust core SOL session).
  BigInt? _solSessionId;
  Timer? _solPollTimer;

  @override
  void initState() {
    super.initState();
    _terminal = Terminal(
      maxLines: 2000,
      // xterm invokes onOutput with escape sequences produced by keystrokes;
      // forward them verbatim to the device's serial line.
      onOutput: (data) {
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
    _solPollTimer?.cancel();
    final sol = _solSessionId;
    if (sol != null) {
      bridge.solClose(sessionId: sol);
    }
    _wsChannel?.sink.close();
    _controller.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    setState(() => _isConnecting = true);
    try {
      // Desktop mode: talk to the device directly through the Rust core.
      if (RustLib.instance.initialized) {
        await _connectDirect();
        return;
      }
      await _connectViaRelay();
    } catch (e) {
      _terminal.write('\r\nConnection failed: $e\r\n');
      if (mounted) setState(() => _isConnected = false);
    } finally {
      if (mounted) setState(() => _isConnecting = false);
    }
  }

  /// Connect directly to the device's CIRA redirection port via the Rust
  /// core (desktop mode).
  Future<void> _connectDirect() async {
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
      certFingerprint: device.certFingerprint.isNotEmpty
          ? device.certFingerprint
          : await _storage.getDeviceCertFingerprint(widget.deviceId),
    );

    _solSessionId = sessionId;
    // Poll the Rust-side SOL pump for incoming serial bytes and disconnects.
    _solPollTimer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      final id = _solSessionId;
      if (id == null || !mounted) return;
      try {
        if (bridge.solIsClosed(sessionId: id)) {
          _terminal.write('\r\n[disconnected]\r\n');
          _stopSolPolling();
          setState(() => _isConnected = false);
          return;
        }
        final data = bridge.solRead(sessionId: id);
        if (data.isNotEmpty) {
          _terminal.write(utf8.decode(data, allowMalformed: true));
        }
      } catch (e) {
        _terminal.write('\r\n[connection error: $e]\r\n');
        _stopSolPolling();
        setState(() => _isConnected = false);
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

  Future<void> _connectViaRelay() async {
    final relayUrl =
        await _storage.getRelayServerUrl() ?? 'https://localhost:3001';

    final client = await RelayTrust.instance.clientFor(relayUrl);
    final response = await client.post(
      Uri.parse('$relayUrl/api/serial/start'),
      headers: await _storage.relayHeaders(),
      body: jsonEncode({'deviceId': widget.deviceId}),
    );

    if (response.statusCode != 200) {
      throw Exception(
          'Relay returned ${response.statusCode}: ${response.body}');
    }

    final data = jsonDecode(response.body) as Map<String, dynamic>;
    if (data['status'] == 'error') {
      throw Exception(data['message'] ?? 'Relay refused the session');
    }
    final wsUrl = data['wsUrl'] as String;

    // Use the short-lived, one-use ticket returned by the start endpoint.
    // The long-lived relay bearer token is never placed in a URL.
    var wsUri = Uri.parse(relayUrl.replaceFirst('http', 'ws'))
        .replace(path: '/ws/serial');
    wsUri = wsUri.replace(queryParameters: {
      ...Uri.parse(wsUrl).queryParameters,
    });

    final channel = await RelayTrust.instance.connectWebSocket(wsUri);
    await channel.ready;

    channel.stream.listen(
      (message) {
        if (message is List<int>) {
          _terminal.write(utf8.decode(message, allowMalformed: true));
        } else if (message is String) {
          _terminal.write(message);
        }
      },
      onError: (Object error) {
        if (mounted) {
          _terminal.write('\r\n[connection error: $error]\r\n');
          setState(() => _isConnected = false);
        }
      },
      onDone: () {
        if (mounted) {
          _terminal.write('\r\n[disconnected]\r\n');
          setState(() => _isConnected = false);
        }
      },
    );

    setState(() {
      _wsChannel = channel;
      _isConnected = true;
    });
    _terminal.write('Connected to ${widget.deviceId} at $_baudRate baud.\r\n');
  }

  Future<void> _disconnect() async {
    _stopSolPolling();
    await _wsChannel?.sink.close();
    _wsChannel = null;
    if (mounted) setState(() => _isConnected = false);
    _terminal.write('\r\nDisconnected.\r\n');
  }

  /// Ask the operator to confirm disconnecting an active session. Returns
  /// `true` when the user chose to disconnect, `false` to stay on the page.
  Future<bool> _confirmDisconnect() async {
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Disconnect terminal?'),
        content: const Text(
          'A terminal session is currently connected. '
          'Do you want to disconnect before leaving?',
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
          if (!_isConnected)
            FilledButton(
              onPressed: _isConnecting ? null : _connect,
              child: Text(_isConnecting ? 'Connecting…' : 'Connect'),
            )
          else
            FilledButton.tonal(
              onPressed: _disconnect,
              child: const Text('Disconnect'),
            ),
          PopupMenuButton<int>(
            enabled: !_isConnected,
            tooltip:
                'Baud rate (informational — SOL uses the AMT-configured speed)',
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
      body: TerminalView(
        _terminal,
        controller: _controller,
        theme: TerminalThemes.whiteOnBlack,
      ),
    );
  }
}
