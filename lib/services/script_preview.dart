/// A small, closed language for offline examples. No bridge, file system,
/// network, user-defined literal strings or dynamic dispatch.
enum SampleRead {
  status('System status'),
  hardware('Hardware'),
  events('Event count');

  const SampleRead(this.label);
  final String label;
}

enum PreviewOutcome {
  completed('Completed'),
  cancelled('Cancelled'),
  timeout('Timed out'),
  unavailable('Data unavailable');

  const PreviewOutcome(this.label);
  final String label;
}

typedef PreviewRecord = ({PreviewOutcome outcome, int steps, int reads});
typedef SampleDevice = ({bool online, bool? hasKvm, int events});

class PreviewRun {
  PreviewRun(this.sample);
  final SampleDevice sample;
  bool _cancelled = false;
  bool _started = false;
  void cancel() => _cancelled = true;

  /// Use a virtual clock for the budget. Tests can finish waits instantly.
  Future<PreviewRecord> run(PreviewPlan plan, void Function(String) display,
      {Future<void> Function(Duration) pause = Future<void>.delayed}) async {
    if (_started) throw StateError('Create a new run after review.');
    _started = true;
    var steps = 0, reads = 0, elapsed = 0;
    PreviewRecord finish(PreviewOutcome outcome) =>
        (outcome: outcome, steps: steps, reads: reads);
    final values = <String, int>{};
    for (final line in plan._lines) {
      if (_cancelled) return finish(PreviewOutcome.cancelled);
      steps++;
      switch (line.split(' ')) {
        case ['set', 'expected', final value]:
          values['expected'] = int.parse(value);
        case ['pullsystemstatus']:
          reads++;
          values['online'] = sample.online ? 1 : 0;
        case ['pullhardware']:
          reads++;
          if (!sample.online || sample.hasKvm == null) {
            return finish(PreviewOutcome.unavailable);
          }
          values['kvm'] = sample.hasKvm! ? 1 : 0;
        case ['pulleventlog']:
          reads++;
          if (!sample.online) return finish(PreviewOutcome.unavailable);
          values['events'] = sample.events;
        case ['print', final key]:
          final value = values[key]!;
          display(switch (key) {
            'online' => value == 1 ? 'Controller online' : 'Controller offline',
            'kvm' => value == 1 ? 'KVM enabled' : 'KVM unavailable',
            _ => 'Device events · $value',
          });
        case ['jump', ':done', final variable, '"="', final expected]:
          if (values[variable] ==
              (expected == 'expected'
                  ? values[expected]
                  : int.parse(expected))) {
            return finish(PreviewOutcome.completed);
          }
        case ['wait', final milliseconds]:
          final delay = int.parse(milliseconds);
          elapsed += delay;
          if (elapsed > 2000) return finish(PreviewOutcome.timeout);
          await pause(Duration(milliseconds: delay));
          if (_cancelled) return finish(PreviewOutcome.cancelled);
        case [':done']:
          return finish(PreviewOutcome.completed);
        default:
          throw StateError('Invalid compiled instruction');
      }
    }
    return finish(PreviewOutcome.completed);
  }
}

class PreviewPlan {
  PreviewPlan._(this._lines, this.reads);
  final List<String> _lines;
  final Set<SampleRead> reads;
  String get source => _lines.join('\n');
  int get length => _lines.length;

  static const examples = {
    'Check KVM availability': '''set expected 0
pullsystemstatus
print online
jump :done online "=" expected
wait 500
pullhardware
print kvm
:done''',
    'Count events': '''pullsystemstatus
print online
jump :done online "=" 0
wait 500
pulleventlog
print events
:done''',
  };

  /// Validate every line, including unreachable lines, before retaining it.
  /// Rejections never echo untrusted text or include the original input.
  factory PreviewPlan.parse(String source) {
    const refused =
        FormatException('Only the offline example commands are allowed.');
    if (source.isEmpty ||
        source.length > 1024 ||
        source.contains(RegExp(r'[^ -~\r\n]'))) {
      throw refused;
    }
    final lines = source
        .replaceAll('\r\n', '\n')
        .trim()
        .split('\n')
        .map((line) => line.trim().toLowerCase().replaceAll(RegExp(' +'), ' '))
        .toList();
    if (lines.length > 16) throw refused;
    final reads = <SampleRead>{};
    final variables = <String>{};
    for (final (i, line) in lines.indexed) {
      switch (line.split(' ')) {
        case ['set', 'expected', '0' || '1']:
          variables.add('expected');
        case ['pullsystemstatus']:
          reads.add(SampleRead.status);
          variables.add('online');
        case ['pullhardware']:
          reads.add(SampleRead.hardware);
          variables.add('kvm');
        case ['pulleventlog']:
          reads.add(SampleRead.events);
          variables.add('events');
        case ['print', final name]
            when variables.contains(name) && name != 'expected':
          break;
        case [
            'jump',
            ':done',
            'online' || 'kvm',
            '"="',
            '0' || '1' || 'expected'
          ]:
          final parts = line.split(' ');
          if (!variables.contains(parts[2]) ||
              lines.last != ':done' ||
              (parts.last == 'expected' && !variables.contains('expected'))) {
            throw refused;
          }
        case ['wait', '250' || '500' || '1000']:
          break;
        case [':done'] when i == lines.length - 1:
          break;
        default:
          throw refused;
      }
    }
    if (reads.isEmpty) throw refused;
    return PreviewPlan._(List.unmodifiable(lines), Set.unmodifiable(reads));
  }
}
