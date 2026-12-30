import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../services/script_preview.dart';

/// Reachable only from the offline demo. Accepts no address or credentials.
class ScriptPreviewScreen extends StatefulWidget {
  const ScriptPreviewScreen(
      {super.key, required this.name, required this.sample});
  final String name;
  final SampleDevice sample;
  @override
  State<ScriptPreviewScreen> createState() => _ScriptPreviewScreenState();
}

class _ScriptPreviewScreenState extends State<ScriptPreviewScreen> {
  final _history = <PreviewRecord>[];
  final _output = <String>[];
  String? _choice = PreviewPlan.examples.keys.first;
  PreviewPlan? _plan = PreviewPlan.parse(PreviewPlan.examples.values.first);
  PreviewRun? _run;
  String? _notice;
  bool _clipboard = false;
  bool get _busy => _run != null || _clipboard;

  @override
  void dispose() {
    _run?.cancel();
    super.dispose();
  }

  void _choose(String name) => setState(() {
        _plan = PreviewPlan.parse(PreviewPlan.examples[name]!);
        _choice = name;
        _notice = null;
        _output.clear();
      });

  Future<void> _paste() async {
    setState(() {
      _clipboard = true;
      _choice = null;
      _plan = null;
      _notice = null;
      _output.clear();
    });
    try {
      final input = await Clipboard.getData(Clipboard.kTextPlain);
      if (!mounted) return;
      _plan = PreviewPlan.parse(input?.text ?? '');
      _notice = 'Review the steps before you run the script.';
    } on FormatException {
      _notice =
          'Can’t use this script. Check the format and commands against the examples.';
    } catch (_) {
      _notice = 'Could not read the clipboard.';
    } finally {
      if (mounted) setState(() => _clipboard = false);
    }
  }

  Future<void> _copy() async {
    setState(() => _clipboard = true);
    String message;
    try {
      await Clipboard.setData(ClipboardData(text: _plan!.source));
      message = 'Steps copied.';
    } catch (_) {
      message = 'Could not copy the steps.';
    }
    if (mounted) {
      setState(() {
        _clipboard = false;
        _notice = message;
      });
    }
  }

  Future<void> _start() async {
    final run = PreviewRun(widget.sample);
    setState(() {
      _run = run;
      _output.clear();
      _notice = null;
    });
    final record = await run.run(_plan!, (line) {
      if (mounted) setState(() => _output.add(line));
    });
    if (!mounted) return;
    setState(() {
      _run = null;
      _history.insert(0, record);
      if (_history.length > 8) _history.removeLast();
      _notice = switch (record.outcome) {
        PreviewOutcome.cancelled => 'Cancelled. No further steps ran.',
        PreviewOutcome.timeout =>
          'The script exceeded the 2-second limit for wait commands.',
        PreviewOutcome.unavailable =>
          'This information isn’t available for the sample device.',
        PreviewOutcome.completed => 'Preview complete.',
      };
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final plan = _plan;
    return Scaffold(
        appBar: AppBar(title: const Text('Script preview')),
        body: SafeArea(
            child: Center(
                child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 760),
                    child: ListView(
                        padding: const EdgeInsets.fromLTRB(18, 22, 18, 36),
                        children: [
                          Text('${widget.name} · Offline demo',
                              style: theme.textTheme.headlineSmall
                                  ?.copyWith(fontWeight: FontWeight.bold)),
                          const SizedBox(height: 6),
                          const Text(
                              'Try a script on sample data. It won’t connect to a device, use credentials or change settings.'),
                          const SizedBox(height: 16),
                          Wrap(spacing: 8, runSpacing: 6, children: [
                            for (final name in PreviewPlan.examples.keys)
                              ChoiceChip(
                                  label: Text(name),
                                  selected: _choice == name,
                                  onSelected:
                                      _busy ? null : (_) => _choose(name)),
                            TextButton.icon(
                                onPressed: _busy ? null : _paste,
                                icon: const Icon(Icons.content_paste_rounded,
                                    size: 18),
                                label: const Text('Paste script')),
                          ]),
                          const SizedBox(height: 14),
                          if (plan != null) ...[
                            Card(
                                child: Padding(
                                    padding: const EdgeInsets.all(18),
                                    child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          Text('What the script can read',
                                              style: theme.textTheme.titleMedium
                                                  ?.copyWith(
                                                      fontWeight:
                                                          FontWeight.bold)),
                                          const SizedBox(height: 4),
                                          Text(plan.reads
                                              .map((e) => e.label)
                                              .join(' · ')),
                                          const SizedBox(height: 14),
                                          DecoratedBox(
                                              decoration: BoxDecoration(
                                                  color: theme.colorScheme
                                                      .surfaceContainer,
                                                  borderRadius:
                                                      BorderRadius.circular(
                                                          12)),
                                              child: Padding(
                                                  padding:
                                                      const EdgeInsets.all(14),
                                                  child: Text(plan.source,
                                                      style: const TextStyle(
                                                          fontFamily:
                                                              'monospace',
                                                          height: 1.5)))),
                                          const SizedBox(height: 14),
                                          Wrap(
                                              spacing: 10,
                                              runSpacing: 6,
                                              children: [
                                                if (_run != null)
                                                  OutlinedButton.icon(
                                                      onPressed: _run!.cancel,
                                                      icon: const Icon(
                                                          Icons.stop_rounded),
                                                      label: const Text(
                                                          'Cancel preview'))
                                                else
                                                  FilledButton.icon(
                                                      onPressed:
                                                          _busy ? null : _start,
                                                      icon: const Icon(Icons
                                                          .play_arrow_rounded),
                                                      label: const Text(
                                                          'Run preview')),
                                                TextButton.icon(
                                                    onPressed:
                                                        _busy ? null : _copy,
                                                    icon: const Icon(
                                                        Icons.copy_rounded,
                                                        size: 18),
                                                    label: const Text(
                                                        'Copy steps')),
                                              ]),
                                        ]))),
                          ],
                          const SizedBox(height: 14),
                          if (_notice != null)
                            Semantics(
                                liveRegion: true,
                                child: Text(_notice!,
                                    style: theme.textTheme.titleMedium)),
                          for (final line in _output)
                            Padding(
                                padding: const EdgeInsets.only(top: 6),
                                child: Text(line)),
                          if (_history.isNotEmpty) ...[
                            const SizedBox(height: 18),
                            const Divider(),
                            Text('Session history',
                                style: theme.textTheme.titleMedium
                                    ?.copyWith(fontWeight: FontWeight.bold)),
                            for (final entry in _history)
                              Padding(
                                  padding: const EdgeInsets.only(top: 8),
                                  child: Text(
                                      '${entry.outcome.label} · ${entry.steps} ${entry.steps == 1 ? 'step' : 'steps'} · ${entry.reads} ${entry.reads == 1 ? 'read' : 'reads'}')),
                          ],
                        ])))));
  }
}
