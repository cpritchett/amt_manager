# Recover credentials

**If the keychain is locked, stop and unlock it first.** Reopen the app under the original OS account. If it still cannot read credentials, preserve the database and its key backups before trying a restore. Creating a new key cannot recover old passwords.

## What to keep

Close the app and stop the relay before copying data. Take a consistent SQLite backup, including any remaining journal or WAL files when copying a closed database. Label the data and matching keys with the same backup date. Restrict access to both and store the keys separately in protected recovery storage. Check whether your platform can restore secure items under the same account and app identity.

| Store | Data backup | Key or identity backup |
| --- | --- | --- |
| Flutter client | `amt_credentials.db` in the app documents directory, including device IDs, usernames, pins, settings and the active key slot | OS secure storage entry `master_key` or the entry named by `credential_key_slot`. Keep `relay_auth_token` separately. |
| Native Rust client (Windows, Linux, macOS and iOS) | `amt_secrets.db` in the platform app-data directory or the file selected by `AMT_MANAGER_DB_PATH` | OS keyring service `amt_manager`, account `master-key` |
| Relay | `relay-state.json` in `RELAY_DATA_DIR` and the [power journal](power.md) | Matching `relay.key` or the supplied `RELAY_CRYPTO_KEY`, the TLS certificate chain and private key, and access to the shared `RELAY_AUTH_TOKEN` |

On Unix, the native client creates new store directories with mode `0700` and the database with mode `0600`. It checks existing database, journal, WAL and shared-memory files on open. Existing parent directories keep their original permissions. On Windows, access follows the directory ACL. Choose a private local directory for `AMT_MANAGER_DB_PATH` and use the same database path across concurrent clients. Android uses Flutter secure storage.

If the native store is busy, allow the other operation to finish and retry. The native list API returns account metadata only. Retrieving an individual credential still requires its device ID and access to the OS keyring.

On Linux, also check [application support](qualification.md#repeat-a-clean-installation) for `amt_credentials.db` when the profile was created without an XDG Documents directory.


The database files contain readable metadata. Older Flutter files can also contain the master key, a token or an unencrypted certificate. Treat all copies as sensitive, even after migration. Removing a row does not erase earlier backups or journal pages.

## What changes during an upgrade

- **Flutter** stores passwords and certificates as AES-256-GCM text with a base64 IV and base64 sealed data separated by a colon. The secure key is base64. Older installations may also have `master_key_fallback` in SQLite. The app tries both keys for mixed records. If only the fallback remains, the app checks the existing records before copying it to secure storage. A locked store stops the operation. The app no longer generates a fallback in the database.
- **Relay tokens** move from `relay_token` in SQLite to `relay_auth_token` in secure storage. An existing secure token wins. The app reads back a new copy before removing the old value. If cleanup stops midway, reopening retries cleanup. If the secure token is stale, enter the current token in Settings.
- **Rust** stores AES-256-GCM binary fields with a 12-byte nonce followed by ciphertext and tag. The keyring stores a hex key. A new key requires both an empty database and an absent entry. Keyring errors stop the operation.
- **Relay** stores each encrypted password as base64 of the nonce, ciphertext and tag. The service verifies every record before loading a snapshot. A supplied hex key takes precedence over the key file. Keep the original key source when restoring.

### Legacy certificates

Both clients accept a single parseable plaintext X.509 PEM during the 0.x series and through the first stable release. Reading the full credential migrates the certificate in place. Reading only a password may leave it pending. A malformed certificate or unreadable encrypted field stops the read and leaves the value intact. Never approve a replacement fingerprint to work around a storage error.

Before retiring compatibility, open every full credential in a protected copy, verify a second read after restart and inventory any remaining plaintext rows by count. Recover unsupported bundles or damaged rows from a known good backup. Keep compatibility until the checks pass and the removal has been announced.

## Verify a restore

1. Preserve the failed installation. Restore a copy under an isolated test account or host with the right app identity. Block outbound device traffic and leave [relay discovery](relay.md) off. Restore the matching keys before opening the copy.
2. Compare expected device counts, usernames and pins privately. Read each full credential twice. For a relay, check that startup accepts the whole snapshot, compare its TLS fingerprint independently and verify authenticated inventory on loopback.
3. Restart with the same data and repeat. Keep the original offline until both checks pass. Review the power journal and actual device state before resuming writes. Session tickets expire and must be requested again.
4. If verification fails, stop the copy and roll back the **entire previous data and key set**. Restore the matching application version if needed. If a key is permanently lost, recover passwords from your password manager or reset them through the device owner. Re-enter credentials in a fresh store and independently verify trust again. Replace a lost relay access token on both ends.

## Rehearse rotation

Run the [recovery tests](testing.md#exercise-credential-recovery) on synthetic data first. There is no operator-facing bulk rotation command.

The first Flutter password or full credential read, or the next credential save, automatically migrates a database that still uses a fallback key. The app checks every password and certificate with the available keys, including mixed-key records. It writes a fresh key to a new secure slot, verifies it, then commits re-encrypted rows, the active slot and removal of the legacy fallback in one SQLite transaction. If the keychain is locked or any row is unreadable, the original rows and fallback remain. Unlock the keychain or restore the matching backup pair, then retry the same operation.

Removing the fallback cannot erase old backups, SQLite journals, WAL files or unused pages. Protect and expire those copies under the same retention policy as the original database. An interruption can leave an unused secure entry. The previous database still selects its original key. Keep the old key until the backup retention period ends.

The native and relay tests stage separate copies, re-encrypt records with a new key, simulate an interrupted write, then reopen both versions with their respective keys. Keep production writers stopped during an offline migration. Verify the staged pair before switching, and retain the original pair for rollback. Simply changing `RELAY_CRYPTO_KEY` leaves the old snapshot unreadable. [TLS renewal](relay.md) is a separate operation.

Never upload a database, private key, token, console recording or raw diagnostic log to an issue. Report counts, versions and the failing step. Keep test output and temporary directories private.
