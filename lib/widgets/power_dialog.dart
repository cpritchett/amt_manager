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
      'Request that this machine start.'),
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

// A transport timeout cannot establish whether the device applied a write.
Future<String> sendPowerOnce(AmtDevice target, PowerChoice choice,
    Future<bool> Function(AmtDevice, String) send) async {
  try {
    final accepted =
        await send(target, choice.command).timeout(const Duration(seconds: 30));
    if (accepted) return 'Request sent to ${target.name}';
    return 'Power request rejected by ${target.name}. Check the device state.';
  } catch (e) {
    final reason = Failure.from(e);
    if ([Failure.denied, Failure.trust, Failure.cancelled].contains(reason)) {
      return '${target.name} · ${reason.message}';
    }
    return 'Power outcome unknown for ${target.name}. Check the device before sending another request.';
  }
}
