import 'package:xml/xml.dart';

import 'capability_probe.dart';

enum ConsentState { ready, required, requested, displayed }

typedef ConsentStatus = ({ConsentState state, Duration timeout});

abstract interface class KvmConsent {
  Future<ConsentStatus> status();
  Future<void> request();
  Future<bool> submit(String code);
  Future<void> cancel();
  void close();
}

enum ConsentFailure implements Exception {
  unavailable(
      'Couldn’t read the consent settings. Check the connection and try again.'),
  insecure(
      'Consent requires HTTPS to the device. If you use a relay, update it and verify its device certificate.'),
  refused(
      'The device refused the request. Check whether another operator requested a code.'),
  expired('The consent request expired or was cancelled. Request a new code.'),
  uncertain(
      'No confirmation from the device. Check the screen before requesting another code.');

  const ConsentFailure(this.message);
  final String message;
}

/// Intel IPS_OptInService. Only the controller grants consent. Never change policy.
class WsmanConsent implements KvmConsent {
  WsmanConsent(this._send, this._secure, this._close);
  static const resource =
      'http://intel.com/wbem/wscim/1/ips-schema/1/IPS_OptInService';
  final ReadResource _send;
  final bool Function() _secure;
  final void Function() _close;

  XmlElement _result(String? xml, String expected) {
    if (xml == null || xml.length > 1024 * 1024) {
      throw ConsentFailure.unavailable;
    }
    const soap = 'http://www.w3.org/2003/05/soap-envelope';
    try {
      final root = XmlDocument.parse(xml).rootElement;
      final body = root.findElements('Body', namespaceUri: soap).singleOrNull;
      final result = body?.childElements.singleOrNull;
      if (root.localName != 'Envelope' ||
          root.namespaceUri != soap ||
          result == null ||
          result.localName != expected ||
          result.namespaceUri != resource) {
        throw ConsentFailure.unavailable;
      }
      return result;
    } on XmlException {
      throw ConsentFailure.unavailable;
    }
  }

  int _field(XmlElement result, String name) {
    final value =
        result.childElements.where((e) => e.localName == name).singleOrNull;
    return int.tryParse(value?.innerText.trim() ?? '') ??
        (throw ConsentFailure.unavailable);
  }

  @override
  Future<ConsentStatus> status() async {
    final xml = await _send('Get', resource, '');
    final result = _result(xml, 'IPS_OptInService');
    final policy = _field(result, 'OptInRequired');
    if (policy != 0 && policy != 1 && policy != 0xffffffff) {
      throw ConsentFailure.unavailable;
    }
    final state = policy == 0
        ? ConsentState.ready
        : switch (_field(result, 'OptInState')) {
            0 => ConsentState.required,
            1 => ConsentState.requested,
            2 => ConsentState.displayed,
            3 || 4 => ConsentState.ready,
            _ => throw ConsentFailure.unavailable,
          };
    if (state != ConsentState.ready && !_secure()) {
      throw ConsentFailure.insecure;
    }
    final seconds =
        result.childElements.any((e) => e.localName == 'OptInDisplayTimeout')
            ? _field(result, 'OptInDisplayTimeout')
            : 300;
    return (state: state, timeout: Duration(seconds: seconds.clamp(10, 4095)));
  }

  Future<int> _invoke(String method, [String input = '']) async {
    if (!_secure()) throw ConsentFailure.insecure;
    final xml = await _send('$resource/$method', resource,
        '<h:${method}_INPUT xmlns:h="$resource">$input</h:${method}_INPUT>');
    return _field(_result(xml, '${method}_OUTPUT'), 'ReturnValue');
  }

  @override
  Future<void> request() async {
    if (await _invoke('StartOptIn') != 0) throw ConsentFailure.refused;
  }

  @override
  Future<bool> submit(String code) async {
    if (!RegExp(r'^[0-9]{6}$').hasMatch(code)) throw const FormatException();
    // The displayed code has six digits. The SOAP parameter is a uint32.
    final result = await _invoke(
        'SendOptInCode', '<h:OptInCode>${int.parse(code)}</h:OptInCode>');
    return switch (result) {
      0 => true,
      2066 => false,
      2 => throw ConsentFailure.expired,
      _ => throw ConsentFailure.refused,
    };
  }

  @override
  Future<void> cancel() async {
    if (await _invoke('CancelOptIn') != 0) throw ConsentFailure.uncertain;
  }

  @override
  void close() => _close();
}
