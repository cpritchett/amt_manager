# Review a script offline

Run the [demo](demo.md), open **Atlas → Script preview** and choose **Check KVM availability**. Review the script and the data it can read. **Run preview** reports controller status and whether KVM is enabled. Try **Beacon** for a machine without KVM or **Orion** for the offline branch. **Count events** shows how to skip a log read when a controller is offline.

**Paste script** reads plain text once and discards the previous plan. The preview validates the whole input, including skipped lines. Only an accepted plan enables **Run preview**. **Copy steps** exports normalized source without sample data or results. Never paste credentials or sensitive information. System clipboard history may sync to other machines.

## Compatibility target

MeshCommander’s [command table and interpreter](https://github.com/Ylianst/MeshCommander/blob/1cd156ba8740c624bfc458e45535e3da79cbc2bf/amt-script-0.2.0.js) distinguish core commands, functions and optional operations. This preview uses a small text subset with simulated reads. It cannot load compiled scripts or reproduce MeshCommander object layouts. The examples below are the supported starting point.

| Commands | Scope and approval |
| --- | --- |
| `pullsystemstatus`, `pullhardware`, `pulleventlog` | Read one offline fixture after **Run preview**. Produce `online` and `kvm` as flags, and `events` as a count. |
| `set expected 0` or `set expected 1` | Set the single local comparison variable. |
| `print online`, `print kvm`, `print events` | Show a previously read value using fixed display text. |
| `jump :done online "=" expected` | Exit early on equality. Compare `online` or `kvm` with `0`, `1` or a defined `expected`. Only the final `:done` label is valid. |
| `wait 250`, `wait 500`, `wait 1000` | Local preview extension in milliseconds. |
| Generic WS-Management reads and subscriptions | Unsupported. Live access would require explicit target, trust, permissions and data review. |
| `wsput`, `wscreate`, `wsdelete`, `wsexec`, power and configuration | Rejected. Future writes require separate authorization, single-device validation, confirmation, audit and recovery. |
| Arbitrary names, strings, comments, code, shell, file access, network access or other commands | Rejected. No escape into a general purpose interpreter. |

## Examples

### Check KVM availability

```text
set expected 0
pullsystemstatus
print online
jump :done online "=" expected
wait 500
pullhardware
print kvm
:done
```

### Count events

```text
pullsystemstatus
print online
jump :done online "=" 0
wait 500
pulleventlog
print events
:done
```

## Limits and storage

Use one command per line with ASCII spaces. The parser accepts case-insensitive commands, up to 1,024 ASCII characters, 16 steps and a cumulative wait budget of two seconds. There are no loops. Cancellation during a wait or leaving the page prevents later steps. Unavailable readings and exhausted wait budgets stop the run.

The accepted plan, current output and last eight outcomes live in memory until the screen closes. History keeps only outcome, step count and read count. To reuse a plan, explicitly copy its source into a local text file and paste it for fresh review. There is no background execution, saved permission grant, automatic import or device access.
