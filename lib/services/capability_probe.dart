import 'package:xml/xml.dart';

import '../models/capabilities.dart';

typedef ReadResource = Future<String?> Function(
    String action, String uri, String body);

const _cim = 'http://schemas.dmtf.org/wbem/wscim/1/cim-schema/2';
const _intel = 'http://intel.com/wbem/wscim/1';
const _enum = 'http://schemas.xmlsoap.org/ws/2004/09/enumeration';

/// Reads only. Do not infer support from the firmware version, a generic
/// computer name, an empty enumeration, or a permissions fault.
class CapabilityProbe {
  CapabilityProbe(this.read);
  final ReadResource read;

  // A failed later read must not erase an already verified restriction.
  DeviceCapabilities _observed = const DeviceCapabilities();
  DeviceCapabilities get observed => _observed;

  Future<DeviceCapabilities> run() async {
    final profiles = await _instances('$_cim/CIM_RegisteredProfile');
    final matches = <ManagementProfile>{};
    for (final row in profiles) {
      final name = _normalize(_field(row, 'RegisteredName'));
      final id = _normalize(_field(row, 'InstanceID'));
      if (name == 'intel(r) amt' && id == 'intel(r) me:intel(r) amt') {
        matches.add(ManagementProfile.amt);
      } else if (name == 'intel(r) standard manageability' && id == name) {
        matches.add(ManagementProfile.standard);
      }
    }
    if (matches.isEmpty) {
      for (final row in await _instances('$_cim/CIM_ComputerSystem')) {
        switch (_normalize(_field(row, 'ElementName'))) {
          case 'intel(r) amt subsystem':
            matches.add(ManagementProfile.amt);
          case 'intel(r) standard manageability subsystem':
            matches.add(ManagementProfile.standard);
        }
      }
    }
    final profile =
        matches.length == 1 ? matches.single : ManagementProfile.unknown;
    _observed = DeviceCapabilities(profile: profile);
    var kvm = Availability.unknown;
    if (profile != ManagementProfile.standard) {
      final sap = await _singleton('$_cim/CIM_KVMRedirectionSAP');
      kvm = switch (_field(sap, 'EnabledState')) {
        '2' => Availability.enabled,
        '3' => Availability.disabled,
        _ => Availability.unknown,
      };
      if (!kvm.blocked) {
        final settings = await _singleton(
            '$_intel/ips-schema/1/IPS_KVMRedirectionSettingData');
        if (_off(_field(settings, 'EnabledByMEBx'))) {
          kvm = Availability.disabled;
        }
      }
    }

    _observed = DeviceCapabilities(profile: profile, kvmState: kvm);
    // AMT_RedirectionService defines separate IDER and SOL bits in
    // EnabledState 32768..32771. The listener must also be running.
    final service =
        await _singleton('$_intel/amt-schema/1/AMT_RedirectionService');
    final listenerOff = _off(_field(service, 'ListenerEnabled'));
    if (listenerOff) kvm = Availability.disabled;
    final state = int.tryParse(_field(service, 'EnabledState'));
    Availability feature(int bit) {
      if (listenerOff || state == 3) return Availability.disabled;
      if (state == null || state < 32768 || state > 32771) {
        return Availability.unknown;
      }
      return state & bit == 0 ? Availability.disabled : Availability.enabled;
    }

    _observed = DeviceCapabilities(
        profile: profile, kvmState: kvm, serial: feature(2), media: feature(1));
    return observed;
  }

  static String _normalize(String value) =>
      value.toLowerCase().replaceAll('®', '(r)');
  static bool _off(String value) =>
      value == '0' || value.toLowerCase() == 'false';
  static String _field(XmlElement? row, String name) =>
      row?.childElements
          .where((e) => e.name.local == name)
          .singleOrNull
          ?.innerText
          .trim() ??
      '';

  Future<XmlElement?> _singleton(String uri) async {
    final rows = await _instances(uri, get: true);
    if (rows.isNotEmpty) return rows.singleOrNull;
    // Some firmware requires selectors for Get. Enumerate instead.
    return (await _instances(uri)).singleOrNull;
  }

  Future<List<XmlElement>> _instances(String uri, {bool get = false}) async {
    final rows = <XmlElement>[];
    final name = uri.split('/').last;
    var token = '';
    for (var page = 0; page < 8; page++) {
      final action = get
          ? 'Get'
          : page == 0
              ? 'Enumerate'
              : 'Pull';
      final payload = page == 0
          ? ''
          : '<e:Pull xmlns:e="$_enum"><e:EnumerationContext>${XmlText(token).toXmlString()}</e:EnumerationContext>'
              '<e:MaxElements>32</e:MaxElements></e:Pull>';
      final xml = await read(action, uri, payload);
      if (xml == null || xml.length > 1024 * 1024) return [];
      try {
        final doc = XmlDocument.parse(xml);
        final body = doc.rootElement.childElements
            .where((e) => e.name.local == 'Body')
            .singleOrNull;
        if (body == null ||
            body.findAllElements('Fault', namespaceUri: '*').isNotEmpty) {
          return [];
        }
        rows.addAll(body.findAllElements(name, namespaceUri: '*'));
        if (get ||
            body
                .findAllElements('EndOfSequence', namespaceUri: '*')
                .isNotEmpty) {
          return rows;
        }
        token = body
                .findAllElements('EnumerationContext', namespaceUri: '*')
                .singleOrNull
                ?.innerText
                .trim() ??
            '';
        if (token.isEmpty) return rows;
      } on XmlException {
        return [];
      }
    }
    // An incomplete list could omit a conflicting profile.
    return [];
  }
}
