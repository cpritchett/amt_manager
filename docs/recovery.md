# Recover an installation

**Keep the last working installation intact.** If settings stop loading, first check the OS account, application identity, disk access and keychain lock. Keep copies of the database and its matching keys from the same point in time. Do not reset a pin or generate replacement keys just to dismiss an error.

## Make a recovery point

| Installation | Before changing versions | Restore and verify |
| --- | --- | --- |
| Windows, Linux and macOS | Quit the app. Keep the complete old bundle. Back up `amt_credentials.db` in application documents, its remaining SQLite sidecars and any [native state](credential-recovery.md). Preserve the original account’s secure items separately using a supported OS recovery method. | Restore the matching data and keys under an isolated account with the same app identity. Check manual devices, saved views, preferences and pins. Read a sample credential twice with a restart between reads. Unlock the desktop credential service if access fails. |
| Android and iOS | Upgrade in place with the same application ID and signing identity. Check the platform backup policy first. Some secure items are tied to the device. Retain independent copies of the controller credentials and relay enrollment information. | A restored app database alone cannot unlock credentials. Check the device and relay fingerprints independently before re-enrolling. If a key is non-transferable, keep the old installation intact and set up a fresh profile on the new device. |
| Relay | Stop the service. Preserve the entire data directory, including `relay-state.json` and `power-audit.sqlite3`, its matching key, TLS identity and service settings. Keep the token and any externally supplied keys separately. | Start the restored copy on loopback with discovery off. Verify the expected TLS fingerprint and authenticated inventory. Reconnect sessions individually. Consult the [power journal](power.md) before repeating an interrupted action. |

Use [the key inventory](credential-recovery.md) for exact store names, legacy fallback keys and rotation. Manual devices, pins, relay URL, saved views and settings live in the client database. Transient discoveries and live sessions are not backups. A relay has its own copy of device state and credentials.

## If an upgrade fails

For example, after moving to a new laptop the device names and pins appear but the app cannot read passwords. Stop using that copy. Preserve its data, unlock the original account and confirm you have the matching secure storage entry. Restore a **copy** of the pre-upgrade database and matching keys with the old application version. Test it offline before reconnecting. If the old profile still works, restart the migration from that profile. If the key is lost, recover access through an independent authorized account and re-enroll. Do not point the old app at a newer database schema.

For a disposable drill, run `flutter test test/credential_recovery_test.dart`. Also run `flutter test test/installation_test.dart` once [the clean installation tests](https://github.com/nlistgarten/amt_manager/pull/32) are present. The latter copies a closed database into an empty directory and rehearses missing, locked and restored secure storage. The [relay lifecycle test](simulator.md#relay-lifecycle-on-loopback) checks restart and refusal of damaged state. Use fixtures only.

## Troubleshoot privately

| Symptom | First check |
| --- | --- |
| Settings will not open | Unlock secure storage, check that the original app account can access its documents, then retry. |
| Direct connection missing | Restore the complete platform bundle. If the native core cannot load, configure an HTTPS relay for supported operations. |
| Relay rejected | Check the URL, token and certificate out of band. Follow the [renewal procedure](relay.md#certificates-and-planned-renewal) for an intentional change. |
| Unknown outcome | Read the operation history and current state before retrying. |
| No picture | Check firmware support, user consent and capture state. The offline demo cannot prove hardware support. |

In **Settings → Support**, review the report even if loading settings failed. **Copy report** places only the displayed block on the clipboard. It contains the client version, platform, native library status, settings status and, when available, whether relay configuration and pins exist. It omits addresses, credentials, certificate values, logs, input, images and management traffic. Close without copying to discard the preview. Clipboard history or synchronization can retain a copy. Check the destination and remove the copy when finished.

## Privacy and removal

The client keeps preferences, device metadata, pins, credentials and local operation records on the device. Discovery sends presence traffic on the chosen network. Direct management sends requests to controllers. A configured relay receives management requests and can store credentials and operate consoles. Remote media can contact the selected source. The report feature sends nothing. There is no automatic crash reporting.

1. Disconnect consoles, detach media and retire any enrollment you no longer need. Revoke or rotate shared tokens and device accounts independently. Removing a list entry does not revoke access.
2. On desktop, quit and remove the application, its dedicated database files, application state, journal and matching secure storage entries. On mobile, clear app data where supported and uninstall. Verify whether keychain items and device backups survived. Do not delete a shared system keychain.
3. For a retired relay, stop and disable its service, revoke its credentials and remove its dedicated data directory, service configuration and external secret copies. Preserve any audit records required by local policy.
4. Review backups, synced folders and clipboard history separately. Removing the local copy does not erase those copies or controller logs.
