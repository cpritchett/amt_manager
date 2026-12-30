import '../services/amt_service.dart';
import '../services/recovery.dart';
import 'flow_text.dart';
import 'package:material_ui/material_ui.dart';
import '../models/device.dart';

Future<PowerChoice?> confirmPower(BuildContext context, AmtDevice target,
    {required bool demo, bool inKvm = false}) async {
  final choice = await showDialog<PowerChoice>(
      context: context,
      builder: (ctx) => AlertDialog(
            title: Text('${FlowText.power.of(ctx)} ${target.name}'),
            scrollable: true,
            content: SizedBox(
                width: 360,
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  for (final choice in PowerChoice.values)
                    ListTile(
                        leading: Icon(choice.icon),
                        title: Text(choice.label),
                        onTap: () => Navigator.pop(ctx, choice)),
                ])),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text(FlowText.cancel.of(ctx)))
            ],
          ));
  if (!context.mounted || choice == null) return null;
  final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
            scrollable: true,
            title: Text('${choice.label} ${target.name}?'),
            content: Text(
                '${target.ipAddress}:${target.managementPort}\n\n${choice.effect}${inKvm && !demo ? '\n\nThe remote desktop may disconnect.' : ''}${demo ? '\n\nOffline demo. No command will be sent.' : ''}'),
            actions: [
              TextButton(
                  autofocus: true,
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(FlowText.cancel.of(ctx))),
              FilledButton(
                  style: choice.forced
                      ? FilledButton.styleFrom(
                          backgroundColor: Theme.of(ctx).colorScheme.error,
                          foregroundColor: Theme.of(ctx).colorScheme.onError)
                      : null,
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(choice.label)),
            ],
          ));
  if (!context.mounted || confirmed != true) return null;
  return choice;
}

enum PowerChoice {
  on('Power on', 'On', Icons.power_settings_new,
      'Send a power-on request to the device.'),
  shutdown('Shut down', 'GracefulShutdown', Icons.power_off_outlined,
      'Ask the operating system to shut down. Running services will stop.'),
  restart('Force restart', 'ForceRestart', Icons.restart_alt,
      'Restart immediately. Unsaved work may be lost.'),
  off('Force off', 'ForceOff', Icons.power_off,
      'Cut power immediately. Unsaved work may be lost.');

  const PowerChoice(this.label, this.command, this.icon, this.effect);
  final String label, command, effect;
  final IconData icon;
  bool get forced => this == restart || this == off;
}

typedef PowerSender = Future<PowerResult> Function(AmtDevice, String, String?);

Future<PowerResult> _submit(PowerSender send, AmtDevice target, String command,
    [String? retryOf]) async {
  try {
    return await send(target, command, retryOf)
        .timeout(const Duration(seconds: 40));
  } catch (error) {
    return switch (Failure.from(error)) {
      Failure.denied => const PowerResult('denied'),
      Failure.trust || Failure.cancelled => const PowerResult('trust'),
      _ => const PowerResult('unknown'),
    };
  }
}

String _message(AmtDevice target, PowerResult result) {
  final name = target.name;
  return switch (result.outcome) {
    'accepted' =>
      result.replayed ? 'Already sent to $name' : 'Request sent to $name',
    'rejected' || 'invalid' => 'Power request rejected for $name.',
    'denied' => '$name · ${Failure.denied.message}',
    'trust' => '$name · ${Failure.trust.message}',
    'pending' || 'busy' => 'A power request is in progress for $name.',
    'conflict' =>
      'Conflicting power requests for $name. Check its power state before trying again.',
    _ =>
      'Couldn’t confirm whether the power command worked on $name. Check its power state before trying again.',
  };
}

Future<String> sendPower(BuildContext context, AmtDevice target,
    PowerChoice choice, PowerSender send, bool Function() current) async {
  final result = await _submit(send, target, choice.command);
  final message = _message(target, result);
  if (!context.mounted ||
      !current() ||
      !['unknown', 'checkRequired'].contains(result.outcome)) {
    return message;
  }

  final check = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      title: Text('Check ${target.name}?'),
      content: Text(result.outcome == 'unknown'
          ? 'The command may have worked even though there was no reply. Checking the power state won’t repeat the command.'
          : 'A previous request may already have taken effect. Check the current power state first.'),
      actions: [
        TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(FlowText.cancel.of(ctx))),
        FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Check power state')),
      ],
    ),
  );
  if (check != true || !context.mounted || !current()) return message;
  final observed = await _submit(send, target, 'Status');
  if (!context.mounted || !current()) return message;
  if (observed.outcome != 'observed' || observed.state == null) {
    return 'Could not check ${target.name}. The power command wasn’t repeated.';
  }
  final state = switch (observed.state) {
    2 => 'On',
    8 => 'Off',
    _ => 'Power state ${observed.state}',
  };
  final summary = '${target.name} · $state';
  if (observed.retryOf == null) {
    return '$summary. The power command wasn’t repeated.';
  }
  final retry = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      title: Text(summary),
      content: Text(
          '${target.ipAddress}:${target.managementPort}\n\nThe current power state can’t tell you whether the last command ran. Send it again?\n\n${choice.effect}'),
      actions: [
        TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(FlowText.cancel.of(ctx))),
        FilledButton(
            style: choice.forced
                ? FilledButton.styleFrom(
                    backgroundColor: Theme.of(ctx).colorScheme.error,
                    foregroundColor: Theme.of(ctx).colorScheme.onError)
                : null,
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Retry · ${choice.label}')),
      ],
    ),
  );
  if (retry != true || !context.mounted || !current()) {
    return '$summary. The power command wasn’t repeated.';
  }
  return _message(
      target, await _submit(send, target, choice.command, observed.retryOf));
}
