# Vault migration and format compatibility

Application release, live database schema, portable backup, editable card and hosted wire protocol have separate versions. See [product version](PRODUCT-VERSION.md) and [protection boundaries](PROTECTION-AUDIT.md).

The default studio records a local `ready` file on its first successful open with this build. Restored profiles use the same marker after import. With a marker present, Keep refuses to initialize a missing, empty or version-zero database. Without a marker the studio still supports first launch and interrupted setup. A missing entire studio directory cannot be distinguished from a new installation. Backup import checks source lists, compiled Figure records for both modes and message ancestry before activation.

**Before upgrading from RC 2.0.1 or earlier**, save an encrypted backup and keep its password. Opening a vault in K1.1 upgrades it to schema 30. Earlier apps refuse this database. To go back, restore that backup in a separate vault and pair the restored vault again. K1.1 writes backup archive 28, which earlier apps cannot read.

A restored profile becomes active only after import succeeds. On startup Keep discards unfinished restores and their keys unless another running copy still holds the import lock.

Host measurements and automatic blocks stay on each device. Host limits, pins and the blocks you set yourself sync and are in vault backups. The ones you already have survive the upgrade. If two devices differ, the one you update second asks which should stay. Keep maps recognized timing limits to revised presets and leaves custom limits in place. New vaults start on Balanced.

## What the current app reads and writes

| Format | Write / read support | Purpose |
| --- | --- | --- |
| Live encrypted SQLite vault | Schema 30 adds three empty tables: `favorites`, which syncs and is backed up, and `portrait_light` and `room_light`, which nothing reads. Schema 29 adds a device-local merge base for each synced Figure and profile. Keep uses the last agreed values to merge offline edits to different fields. Schema 28 adds height and attractiveness comparisons, both off by default. Schema 27 adds an empty Revision direction to schemas 20 through 26. Existing compilations stay in place. Schema 26 adds an empty Narration style to schemas 20 through 25 and preserves Response directive and existing compilations. Schema 25 adds nullable learned timestamps and event dates to memories in schemas 20 through 24. Existing rows retain their sources and start undated. Opening schema 20 to 23 adds each Figure’s five After Dark fields, empty, and the Soul model’s selection table, empty, and removes the vault-wide After Dark prompt those fields replace. On a paired vault the same step recreates the trigger that publishes Figure edits so it covers the fields, and adds the triggers that publish a Soul model selection. Opening schema 20, 21 or 22 adds each Figure’s Real date and time switch, off, and covers it in that trigger. Opening schema 20 or 21 also preserves existing turns as originally authored and adds a Director flag for new turns. Schema 20 also gains the prepared Wandering Thought text column. An app older than this schema refuses the upgraded vault. | The per-device room selection stays in this vault. |
| Password-protected Keep vault backup | Writes archive 28 and reads archives 19 through 28. Before archive 28, no message is a favorite. Earlier archives restore both comparisons off. Before archive 26, Revision direction starts empty. Before archive 25, Narration style starts empty. Before archive 24, memory dates start unknown. Before archive 23, After Dark fields and Soul model selections start empty and the old vault-wide prompt is discarded. Before archive 22, Real date and time starts off. Older apps cannot read archive 28. | Restore into a fresh encrypted profile. Update both paired apps to display directed turns with their attribution. |
| Editable Keep Figure ZIP | Writes `Keep Figure.yaml` format 1. Cards with a nonempty `heightRelation`, `attractionRelation`, `narrationStyle` or `revisionDirection` require a reader that recognizes the field. Also reads older Keep-generated `Keep Figure.json` cards. | Authored identity and album, compatible model selection; not a transcript or account backup. |
| Hosted sync | KV3 signed ledger, KI3 invitation, KR3 recovery. | Explicitly approved membership and ongoing convergence between devices running a compatible build. |
| Kotlin Keep and early Flutter archives | Current Keep does not read them. | Keep does not parse KEEPDEV2 archives or arbitrary Tavern cards. |

The current owning readers are [vault.dart](lib/vault.dart), [backup.dart](lib/backup.dart), [figure_file.dart](lib/figure_file.dart), [figure_card.dart](lib/figure_card.dart) and [ledger_sync.dart](lib/ledger_sync.dart). Never substitute a live database for a portable backup.

## Restore or transfer a current vault

The desktop Save As picker can replace an existing export. Keep verifies a sibling copy in the selected directory before renaming it into place. An interrupted copy leaves the previously saved file usable. If the process terminates before cleanup, the directory can also contain an unpublished `.keep-*.tmp` file. Android hands the staged export to the selected document provider, which owns its final write.

Backup and restore compare album and attachment row counts and every column by ID, including the bytes. This avoids building a temporary index of all media. Restore checks every message branch, including branches outside the current room cursor. A branch must reach a root message by following its parent IDs. A circular branch rejects the restore and rolls back the fresh destination. A missing or binary record identity also rejects the restore with the affected table name. The owner can select a healthy archive from the same picker. Local Enthusiast stats have a separate migration. The first opening of each vault with rate-only history resets those measurements. Portable backup and sync exclude those rows.

1. In **Vault**, use **Save encrypted backup**. Enter the password twice; new exports reject trivial or short choices. Keep the original file and password privately.
2. On the destination use **Open backup in a separate vault** with that file's original password. The import authenticates the archive, compares copied contents and validates references before activating the fresh profile. Older passwords remain accepted for existing supported backups.
3. Check the restored Figures, branches, assets, memories and choices. Switch between local profiles in Vault. Delete only an inactive restored profile after reviewing the listed contents.
4. Configure providers and credentials on the destination, or pair it and choose **Send providers** beside it on a device that has them. For ongoing sync, [pair the destination as a new device](#set-up-device-sync). A local restore does not recreate a device's pairing, recovery identity, account credentials or stats.

The backup stores portable records as defined in source; it deliberately retains additional local content such as drafts and preferences. The [protection matrix](PROTECTION-AUDIT.md#data-projections) distinguishes it from sync and Figure export.

### Android installation identity

The release APK uses `com.sanderstek.keep.flutter`. An APK with a different application ID installs alongside it, even with the same signing certificate. It gets separate private storage and Android Keystore access. Keep excludes its private data from Android cloud backup and device transfer. If you ever move between those installations, export inside the old Keep and verify the restored room and media in the new one before uninstalling the original. An APK with the same application ID and a different signing certificate is the other case: Android refuses to install it over the first, so the first has to be uninstalled, and its vault goes with it. RC 1.0.16 changed Keep’s signing certificate, and [the Android guide](docs/android-install.md#coming-from-rc-1015-or-earlier) has the steps for that one move. [Android application IDs](https://developer.android.com/build/configure-app-module#set-application-id) · [Android Keystore](https://developer.android.com/privacy-and-security/keystore)

## Set up device sync

Update paired devices together. An earlier build stops syncing with an error when it meets a record it does not know: a favorite, or a setting that now applies to every device.

**Already syncing?** Publish the [current database rules](sync/database.rules.json) in your Firebase project, as in step 2 below. Older rules refuse some deletions. Device sync says so, and Keep finishes them once the new rules are published.

Migration and the first paired sync compare installed triggers with the current definitions. Keep replaces stale definitions and registers previously untracked rows, including saved local speed and automatic reading choices. Existing revision and pending-change flags survive. Figure samples retain their existing asset format.

Use this when you want ongoing sync between installations. The first device creates the synced vault. Each additional device joins it.

1. In your own Firebase project, enable **Authentication → Sign-in method → Email/Password**. Keep creates a login for each device. You don’t need to create users by hand. [Firebase password authentication](https://firebase.google.com/docs/auth/web/password-auth)
2. Create a **Realtime Database** for Keep. In that database’s **Rules** tab, replace the rules with the complete contents of Keep’s rules file and choose **Publish**. Use a dedicated database so you don’t replace rules another app needs. Copy its HTTPS database URL and the same project’s Web API key. [Keep database rules](sync/database.rules.json) · [Find your Firebase API key](https://firebase.google.com/docs/projects/api-keys#find-api-keys)
3. On the first device, open **Settings → Vault & sync → Device sync**. Expand **Use your Firebase project**, enter the **Realtime Database URL** and **Web API key**, then choose **Save project**. Keep signs in to the project and reads the database before it saves anything else, and tells you which of steps 1 and 2 was missed if the project refuses. **Test saved project** repeats the test later. Then choose **Create synced vault**. Store the offline recovery code privately with your project details.
4. On the paired device, choose **Show pairing QR**. In **Device sync** on the new device, scan it on Android, open a QR image on either platform, or paste the invitation. Review the project and choose **Request access**. On the paired device, choose **Check for pairing request**, compare the fingerprints on both screens, then choose **Approve matching device** if they match.
5. On the new device, choose **Check approval → Join and sync**. This merges the local profile with the synced vault. Model providers and API keys do not sync. To copy them, choose **Send providers** beside the new device on a device that has them, then **Add to this device** on the new one; the copy is sealed for that device and deleted from your project once it is added or discarded, or after 24 hours. Or enter them by hand.

## Editable Figure interchange

Open **Figures → Import Figure**, choose the ZIP, review its name, identity and contents, and save as a separate copy if the name collides. Save adds the Figure, assets and valid role overrides in one transaction with new IDs. The current writer uses a readable YAML card with typed album filenames under photos/. Keep-generated earlier JSON exports remain readable, not generic third-party cards. Conversion to other character-card formats belongs to separate tools.

Keep checks archive size and declared expansion against 512 MiB, each album item against 32 MiB and the card against 8 MiB. Import validates the manifest, decoded file lengths, lore syntax and model temperature (0–2). The default export excludes conversation history, derived records, profile preferences, crops and credentials. The optional `Conversation transcript.txt` is readable by anyone with the ZIP. Import ignores it. RC 1.0.13 and earlier do not import a ZIP that holds one. See the [card implementation](lib/figure_card.dart).
