import 'dart:convert';
import 'dart:typed_data';

import 'package:xml/xml.dart';
import 'capability_probe.dart';

const _cim = 'http://schemas.dmtf.org/wbem/wscim/1/cim-schema/2';
const _amt = 'http://intel.com/wbem/wscim/1/amt-schema/1';
const _enumeration = 'http://schemas.xmlsoap.org/ws/2004/09/enumeration';
const _log = '$_amt/AMT_MessageLog';
const eventLimit = 32;

class DeviceEvent {
  const DeviceEvent(this.time, this.sensor, this.type, this.offset, this.source,
      this.severity);
  final DateTime? time;
  final int sensor, type, offset, source, severity;

  String get category => switch (sensor) {
        1 => 'Temperature',
        2 => 'Voltage',
        4 => 'Fan',
        7 => 'Processor',
        8 => 'Power supply',
        12 => 'Memory',
        15 => 'Firmware',
        18 => 'System event',
        29 => 'System boot',
        _ => 'Sensor $sensor',
      };

  // AMT_MessageLog.GetRecords returns base64 strings of 21 bytes each.
  factory DeviceEvent.decode(String value) {
    final bytes = base64Decode(value);
    if (bytes.length != 21) throw const FormatException();
    final seconds = ByteData.sublistView(bytes).getUint32(0, Endian.little);
    return DeviceEvent(
        seconds == 0 || seconds == 0xffffffff
            ? null
            : DateTime.fromMillisecondsSinceEpoch(seconds * 1000, isUtc: true),
        bytes[5],
        bytes[6],
        bytes[7],
        bytes[8],
        bytes[9]);
  }
}

typedef Reading = ({String label, String value, String resource});

class DeviceInventory {
  const DeviceInventory(this.origin, this.at, this.hardware, this.boot,
      this.events, this.logNote);
  final String origin;
  final DateTime at;
  final List<Reading> hardware, boot;
  final List<DeviceEvent> events;
  final String? logNote;

  factory DeviceInventory.demo(String firmware) {
    final now = DateTime.now().toUtc();
    return DeviceInventory(
        'Offline sample',
        now,
        [
          (
            label: 'AMT firmware',
            value: firmware,
            resource: 'CIM_SoftwareIdentity'
          ),
          (label: 'BIOS', value: 'Q01 02.18.00', resource: 'CIM_BIOSElement'),
          (
            label: 'Processor',
            value: 'Intel Core i7-12700T',
            resource: 'CIM_Processor'
          ),
          (
            label: 'Memory',
            value: '32 GiB · 2 modules',
            resource: 'CIM_PhysicalMemory'
          ),
        ],
        [
          (label: 'BIOS setup', value: 'Off', resource: 'AMT_BootSettingData'),
          (
            label: 'Serial redirection',
            value: 'Off',
            resource: 'AMT_BootSettingData'
          ),
          (
            label: 'Media redirection',
            value: 'Off',
            resource: 'AMT_BootSettingData'
          ),
        ],
        [
          DeviceEvent(
              now.subtract(const Duration(minutes: 16)), 29, 1, 0, 3, 2),
          DeviceEvent(now.subtract(const Duration(hours: 3)), 1, 1, 7, 3, 8),
          DeviceEvent(now.subtract(const Duration(days: 1)), 15, 1, 2, 3, 2),
        ],
        null);
  }
}

/// Only the fixed reads below are available. No remote log clear, power,
/// configuration or media operations are part of an inventory refresh.
class InventoryProbe {
  InventoryProbe(this.read);
  final ReadResource read;
  static const missing = 'Not reported';
  static const failed = 'Read failed';
  static const unsupported = 'Unsupported';

  static String _field(XmlElement? node, String name) =>
      node?.childElements
          .where((e) => e.name.local == name)
          .singleOrNull
          ?.innerText
          .trim() ??
      '';

  Future<XmlElement> _body(String action, String uri, String request) async {
    final response = await read(action, uri, request);
    if (response == null || response.length > 1024 * 1024) {
      throw const FormatException();
    }
    final body = XmlDocument.parse(response)
        .rootElement
        .childElements
        .where((e) => e.name.local == 'Body')
        .single;
    if (body.findAllElements('Fault', namespaceUri: '*').isNotEmpty) {
      throw const FormatException();
    }
    return body;
  }

  Future<List<XmlElement>> _rows(String uri) async {
    final result = <XmlElement>[];
    String? token;
    for (var page = 0; page < 4; page++) {
      final body = await _body(
          token == null ? 'Enumerate' : 'Pull',
          uri,
          token == null
              ? ''
              : '<e:Pull xmlns:e="$_enumeration"><e:EnumerationContext>${XmlText(token).toXmlString()}</e:EnumerationContext><e:MaxElements>32</e:MaxElements></e:Pull>');
      result
          .addAll(body.findAllElements(uri.split('/').last, namespaceUri: '*'));
      if (result.length > 128) throw const FormatException();
      if (body.findAllElements('EndOfSequence', namespaceUri: '*').isNotEmpty) {
        return result;
      }
      token = body
          .findAllElements('EnumerationContext', namespaceUri: '*')
          .singleOrNull
          ?.innerText
          .trim();
      if (token == null || token.isEmpty) return result;
      if (token.length > 1024) throw const FormatException();
    }
    // Never sum memory from a truncated enumeration.
    throw const FormatException();
  }

  Future<DeviceInventory> run(String origin) async {
    final hardware = <Reading>[];
    final boot = <Reading>[];
    final events = <DeviceEvent>[];
    String? note;
    Future<void> collect(
        String uri,
        Map<String, String Function(List<XmlElement>)> fields,
        List<Reading> into) async {
      List<XmlElement>? rows;
      String? status;
      try {
        rows = await _rows(uri);
      } on UnsupportedError {
        status = unsupported;
      } catch (_) {
        status = failed;
      }
      for (final field in fields.entries) {
        final raw = status ?? field.value(rows!);
        into.add((
          label: field.key,
          value: raw.isEmpty
              ? missing
              : (raw.length > 256 ? '${raw.substring(0, 255)}…' : raw),
          resource: uri.split('/').last
        ));
      }
    }

    await collect(
        '$_cim/CIM_SoftwareIdentity',
        {
          'AMT firmware': (rows) {
            for (final id in ['AMT', 'Intel(r) AMT: Firmware Version']) {
              for (final row in rows) {
                if (_field(row, 'InstanceID') == id &&
                    _field(row, 'VersionString').isNotEmpty) {
                  return _field(row, 'VersionString');
                }
              }
            }
            return '';
          }
        },
        hardware);
    await collect('$_cim/CIM_BIOSElement',
        {'BIOS': (rows) => _field(rows.singleOrNull, 'Version')}, hardware);
    await collect(
        '$_cim/CIM_Processor',
        {
          'Processor': (rows) => rows
              .map((e) => _field(e, 'Name'))
              .where((s) => s.isNotEmpty)
              .toSet()
              .join(', ')
        },
        hardware);
    await collect(
        '$_cim/CIM_PhysicalMemory',
        {
          'Memory': (rows) {
            if (rows.isEmpty) return '';
            var bytes = 0;
            for (final row in rows) {
              final size = int.tryParse(_field(row, 'Capacity'));
              if (size == null || size <= 0 || size > (1 << 50)) return '';
              bytes += size;
            }
            final amount = bytes / (1 << 30);
            return '${amount.toStringAsFixed(amount == amount.round() ? 0 : 1)} GiB · ${rows.length} ${rows.length == 1 ? 'module' : 'modules'}';
          }
        },
        hardware);
    String flag(List<XmlElement> rows, String field) =>
        switch (_field(rows.singleOrNull, field).toLowerCase()) {
          '1' || 'true' => 'On',
          '0' || 'false' => 'Off',
          _ => '',
        };
    await collect(
        '$_amt/AMT_BootSettingData',
        {
          'BIOS setup': (rows) => flag(rows, 'BIOSSetup'),
          'Serial redirection': (rows) => flag(rows, 'UseSOL'),
          'Media redirection': (rows) => flag(rows, 'UseIDER'),
        },
        boot);

    try {
      final logs = await _rows(_log);
      final log = logs
          .where((e) => _field(e, 'Name') == 'Intel(r) AMT:MessageLog 1')
          .singleOrNull;
      final count = int.tryParse(_field(log, 'CurrentNumberOfRecords'));
      if (log == null) {
        note = 'Event log not reported';
      } else if (count != 0) {
        final start =
            count != null && count > eventLimit ? count - eventLimit + 1 : 1;
        final body = await _body('$_log/GetRecords', _log,
            '<h:GetRecords_INPUT xmlns:h="$_log"><h:IterationIdentifier>$start</h:IterationIdentifier><h:MaxReadRecords>$eventLimit</h:MaxReadRecords></h:GetRecords_INPUT>');
        final output =
            body.findAllElements('GetRecords_OUTPUT', namespaceUri: '*').single;
        switch (_field(output, 'ReturnValue')) {
          case '0':
            final records = output.childElements
                .where((e) => e.name.local == 'RecordArray');
            for (final item in records.take(eventLimit)) {
              try {
                events.add(DeviceEvent.decode(item.innerText.trim()));
              } on FormatException {
                note = 'Some records could not be decoded';
              }
            }
            if (note == null &&
                (records.length > eventLimit ||
                    start > 1 ||
                    ['0', 'false'].contains(
                        _field(output, 'NoMoreRecords').toLowerCase()))) {
              note = 'Showing a limited set of up to $eventLimit records';
            }
            events.sort((a, b) => (b.time?.millisecondsSinceEpoch ?? 0)
                .compareTo(a.time?.millisecondsSinceEpoch ?? 0));
          case '1':
            note = 'Event log unsupported';
          case '3':
            break;
          default:
            note = 'Event log read failed';
        }
      }
    } on UnsupportedError {
      note = 'Event log unsupported';
    } catch (_) {
      note = 'Event log read failed';
    }
    if (note == 'Event log read failed' &&
        [...hardware, ...boot].every((item) => item.value == failed)) {
      throw StateError('No resources could be read');
    }
    return DeviceInventory(
        origin, DateTime.now().toUtc(), hardware, boot, events, note);
  }
}
