# Power and recovery

From the device or KVM viewer, choose **Power**. Check the name, address and effect before confirming. **Shut down** asks the OS to stop. **Force off** and **Force restart** can lose unsaved work.

## When a reply goes missing

1. Assume the machine may have acted. An accepted request also says nothing about whether the OS finished restarting.
2. Choose **Check power state**. This reads `CIM_AssociatedPowerManagementService`. A reading of **On** cannot tell you whether a restart took place.
3. Check the machine independently. Cancel if the result is unclear. If another command is necessary, review the target and explicitly confirm the new request. A failed read offers no retry.

## What gets sent

`AmtService.powerAction` creates a UUID v4 for each deliberate submission. Native clients call `power_command`. Relay clients use [POST /api/power](api.md). Both use the Rust journal before sending one authenticated `AMT_PowerService/RequestState`. A read obtains the Digest challenge. Generic power writes through the WS-MAN proxy are refused.

| Situation | Result |
| --- | --- |
| Same ID and parameters | Return the recorded outcome with `replayed` set. Use a fresh ID for a current reading. |
| Same ID with different parameters | Conflict. No write. |
| Another command in progress for this endpoint | Busy. Wait and check again. |
| Missing reply, timeout or interrupted write | Unknown. Check power before submitting another command. |
| Same command within 30 seconds of acceptance | Check first. An intentional repeat requires confirmation. |
| Successful check with `retryOf` | Send a fresh ID with that reference only after explicit approval. A stale reference is refused. |

The claim survives restart. Device I/O has a 20-second budget. A pending claim becomes unknown on the next journal access after 45 seconds. A failed journal claim blocks the write. The device itself cannot guarantee exactly-once execution.

## Inspect the audit log

Direct clients keep `power-audit.sqlite3` beside the native secrets database. The relay stores its own file under `RELAY_DATA_DIR`. Each file covers only its own callers. The target is a SHA-256 digest of the lowercased endpoint URL. Aliases, separate clients, ports, schemes and separate relay directories can have independent histories.

Restrict the directory to the service or desktop account. New Unix files use mode 0600. There is no remote log endpoint. From that directory, an authorized operator can inspect recent submissions locally.

```sh
sqlite3 -readonly power-audit.sqlite3 \
  "SELECT datetime(started,'unixepoch'),caller,target,action,request_id,retry_of,outcome FROM audit ORDER BY seq DESC LIMIT 20"
```

The journal records valid submissions, replays, conflicts and denials after authentication. The caller is local or the shared relay token role. It cannot distinguish individual token holders. Transport-level authentication failures and malformed HTTP requests do not enter the journal. Credentials, raw SOAP, console data and tokens are excluded.

Entries expire after seven days on access. Backups may retain them longer. Protect and expire copies separately. This policy covers single-device power. Configuration writes, credential changes, device removal, virtual media and future bulk actions need separate retry policies.
