import 'dart:async';
import 'dart:io';
import 'package:material_ui/material_ui.dart';
import 'appearance.dart';
import 'appearance.dart' as ui show confirm;
import 'pairing_qr.dart';
import 'providers.dart';
import 'sync.dart';
import 'ledger_crypto.dart' show admissionFields, admissionFingerprint;

// UI for the existing coordinator, not the owner of any persisted sync state.
// Project configuration, invitation, admission, approval and merging are
// distinct actions. A displayed invitation or successful QR decode is only
// input to the workflow, not confirmation that another device may receive data.
// Reopening the page reads the saved state instead of reviving an old UI draft.
class SyncPage extends StatefulWidget {
  final VaultSync sync;
  final VoidCallback changed;
  const SyncPage(this.sync, this.changed, {super.key});
  @override
  State<SyncPage> createState() => _SyncPageState();
}

class _SyncPageState extends State<SyncPage> with PageOperation<SyncPage> {
  final input = TextEditingController(),
      project = TextEditingController(),
      webKey = TextEditingController();
  String? code, invite, pending, fingerprint, recovery;
  bool savedProject = false;
  // Set while an exit the owner confirmed still has to reach the project.
  bool leaving = false, retiring = false;
  // The same for retired vaults that are not open, by record.
  Map<String, String> elsewhere = const {};
  late final VaultSync sync = widget.sync;

  // Saving stores the two values. This signs in with them and reads the
  // database the way pairing will, so a console step that was missed is named
  // here and not when the vault is created.
  Future<void> checkProject() async {
    try {
      await sync.checkProject();
      problem = 'Project saved. Sign-in and database access checks passed.';
    } on StateError catch (e) {
      problem = 'Project saved, but it is not ready. ${e.message}';
    }
  }

  // Automatic sync can finish an exit while this page is open.
  void exited() {
    if (code != null && !busy && sync.status.value == null) {
      unawaited(act(checkExit));
    }
  }

  Future<void> checkExit() async {
    elsewhere = await sync.retirements();
    code = await sync.pairingCode();
    leaving = await sync.leaving();
    retiring = await sync.retiring();
    if (code != null) return;
    pending = recovery = invite = fingerprint = null;
    forgetTransfer();
    if (mounted) input.clear();
  }

  Future<void> finishExit() async {
    try {
      await sync.sync();
    } finally {
      await checkExit();
    }
  }

  @override
  void initState() {
    super.initState();
    sync.status.addListener(exited);
    act(() async {
      final address = await sync.project();
      if (!mounted) return;
      project.text = address;
      savedProject = project.text.isNotEmpty;
      elsewhere = await sync.retirements();
      code = await sync.pairingCode();
      if (code != null) {
        recovery = await sync.recoveryToShow();
        leaving = await sync.leaving();
        retiring = await sync.retiring();
        // The first exchange can take minutes. Show the pairing before it.
        if (mounted) setState(() {});
        if (leaving || retiring) {
          await finishExit();
        } else {
          await refresh();
        }
      }
    }, opening: true);
  }

  // Provider connections sent to this device by another paired device.
  // Nothing is saved until the owner adds them here.
  String? arrivedFrom, arrivedProblem, receipt;
  List<ProviderAccount> arrived = const [];
  String short(String uid) =>
      uid.length <= 6 ? uid : uid.substring(uid.length - 6);

  void forgetTransfer() {
    receipt = arrivedFrom = arrivedProblem = null;
    arrived = const [];
  }

  Future<void> refresh() async {
    forgetTransfer();
    try {
      final waiting = await sync.syncAndCheckProviders(
        onReceipt: (value) => receipt = value,
      );
      if (waiting == null) return;
      arrivedFrom = waiting.from;
      arrived = ProviderAccount.sent(waiting.accounts);
    } on FormatException catch (e) {
      arrivedProblem = e.message;
    } on StateError catch (e) {
      arrivedProblem = e.message;
    }
  }

  Future<void> sendProviders(String uid) async {
    final rows = await ProviderAccount.transferable();
    if (rows.isEmpty) {
      problem = 'This device has no providers to send.';
      return;
    }
    final names = [
      for (final row in rows.values) row['config']['name'] as String,
    ];
    if (!await confirm(
      'Send providers to device ${short(uid)}?',
      '${names.join(', ')}, with ${names.length == 1 ? 'its API key' : 'their API keys'}. The copy is sealed so that only that device can open it, and it waits in your sync project until that device adds or discards it, for 24 hours at most. Check the ID against “This device” in Device sync on the receiving device.',
      'Send providers',
      destructive: false,
    )) {
      return;
    }
    await sync.sendProviders(uid, rows);
    problem =
        'Sent. On device ${short(uid)}, open Device sync and choose Add to this device.';
  }

  Future<void> addProviders() async {
    final result = await ProviderAccount.adopt(arrived);
    if (mounted) widget.changed();
    final adopted = [
      if (result.added.isNotEmpty) 'Added ${result.added.join(', ')}.',
      if (result.kept.isNotEmpty)
        'This device already had ${result.kept.join(', ')} and kept its own.',
    ].join(' ');
    try {
      await finishTransfer();
      problem = adopted;
    } catch (e) {
      forgetTransfer();
      problem =
          '$adopted The sent copy is still in your sync project. ${failureText(e)} Discard it here, or it is deleted within 24 hours of being sent.';
    }
  }

  Future<void> discardProviders() async {
    await finishTransfer();
    problem = 'Discarded. Nothing was added to this device.';
  }

  Future<void> finishTransfer() async {
    final removed = await sync.clearProviders(receipt!);
    forgetTransfer();
    if (!removed && mounted) await refresh();
  }

  @override
  void dispose() {
    sync.status.removeListener(exited);
    input.dispose();
    project.dispose();
    webKey.dispose();
    super.dispose();
  }

  // The status panel reports the check made on [opening] the page.
  Future<void> act(Future<void> Function() action, {bool opening = false}) =>
      run('Syncing', () async {
        try {
          await action();
        } on SyncFailure catch (failure) {
          // Pairing commits before the first upload. Show the saved membership
          // and recovery action even if that upload went offline.
          if (code == null) {
            code = await sync.pairingCode();
            if (code == null) {
              problem = failure.detail;
            } else {
              recovery = await sync.recoveryToShow();
            }
          } else if (!opening) {
            problem = 'This did not go through. ${failure.detail}';
          }
        }
      }).then((_) => showOutcome());

  // The outcome line sits under the last control. On a phone that is below
  // the screen for every button above the last few, so bring it into view.
  final outcome = GlobalKey();
  void showOutcome() {
    if (problem == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final line = outcome.currentContext;
      if (line != null && line.mounted) {
        Scrollable.ensureVisible(
          line,
          alignment: 1,
          duration: Motion.of(line, Motion.enter),
        );
      }
    });
  }

  Future<bool> confirm(
    String title,
    String detail,
    String button, {
    bool destructive = true,
  }) async =>
      mounted &&
      await ui.confirm(
        context,
        title,
        detail: detail,
        action: button,
        destructive: destructive,
      );

  // A camera or image supplies text only. Project selection and membership
  // are separate owner decisions, including when an installed account already
  // has a grant. Scanning never merges contents on its own.
  Future<void> scan(bool camera) async {
    final text = await scanPairingQr(camera: camera);
    if (text == null || !mounted) return;
    final target = sync.invitationProject(text);
    input.text = text;
    fingerprint = null;
    problem = 'Invitation for $target. Choose Request access to continue.';
  }

  Future<void> join() async {
    final text = input.text.trim(), target = sync.invitationProject(text);
    if (await sync.project() != target) {
      if (!await confirm(
        'Use this sync project?',
        target,
        'Use project',
        destructive: false,
      )) {
        return;
      }
      await sync.useInvitationProject(text);
      savedProject = true;
    }
    if (!mounted) return;
    project.text = target;
    final status = await sync.requestAdmission(text);
    if (!status.approved) {
      fingerprint = status.fingerprint;
      problem =
          'On the paired device, choose Check for pairing request and compare the fingerprint. If they match, choose Approve matching device there, then Check approval here.';
      return;
    }
    if (!await confirm(
      'Join this vault?',
      'This merges this profile’s contents with the approved vault on $target. '
          'Where both have the same item, the vault’s version is kept. Items only '
          'this profile has are added to the vault. If this device was paired with '
          'this vault before, what has been deleted from the vault since is deleted '
          'here too.',
      'Join and sync',
      destructive: false,
    )) {
      return;
    }
    code = await sync.pair(text);
    if (!mounted) return;
    input.clear();
    fingerprint = null;
    await refresh();
    problem = arrivedFrom == null
        ? 'Joined the protected vault.'
        : 'Joined the protected vault. Providers sent to this device are waiting below.';
  }

  VoidCallback? submit(Future<void> Function() action) =>
      busy ? null : () => act(action);
  Widget button(
    String label,
    Future<void> Function() action, {
    IconData? icon,
    bool destructive = false,
  }) => destructive
      ? OutlinedButton.icon(
          style: OutlinedButton.styleFrom(foregroundColor: danger),
          onPressed: submit(action),
          icon: Icon(icon ?? Icons.warning_amber_outlined),
          label: Text(label),
        )
      : actionButton(
          label,
          submit(action),
          button: OutlinedButton.icon,
          icon: icon,
        );
  Widget tile(String title, Widget? subtitle, [Widget? trailing]) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(title),
    subtitle: subtitle,
    trailing: trailing,
  );
  Widget copyValue(String title, String value) => tile(
    title,
    SelectableText(
      value,
      maxLines: title == 'Recovery code' ? null : 3,
      style: technical,
    ),
    actionIcon(
      'Copy $title',
      Icons.copy,
      () => copyValueToClipboard(context, title, value),
    ),
  );
  Future<void> showInvite() async {
    invite = await sync.inviteForDisplay();
    pending = null;
    if (mounted) {
      await showPairingQr(context, 'Scan on the new device', invite!);
    }
  }

  // Keep the private recovery record out of the invitation widget and QR.
  // Acknowledgment deletes its local display copy only after the owner saves it.
  Future<void> showRecovery() async {
    final value = recovery = await sync.recoveryToShow();
    if (value == null || !mounted) return;
    final saved = await dialog<bool>(
      context,
      (c) => AlertDialog(
        title: const Text('Save your offline recovery code'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'With this code and the sync project, someone can recover the vault and remove its devices. Store it privately.',
              ),
              copyValue('Recovery code', value),
            ],
          ),
        ),
        actions: [
          dialogButton(c, 'Later', false),
          actionButton(
            'I saved it',
            () => Navigator.pop(c, true),
            button: FilledButton.icon,
          ),
        ],
      ),
    );
    if (saved == true) {
      await sync.acknowledgeRecovery();
      recovery = null;
    }
  }

  Future<void> recover() async {
    final value = await editText<String>(
      context,
      'Recover a protected vault',
      '',
      (v) => v.trim(),
      label: 'Offline recovery code',
      action: 'Continue',
      minLines: 1,
      maxLines: 1,
      secret: true,
    );
    if (value == null ||
        !await confirm(
          'Replace access to the vault?',
          'This device becomes the only member. All previous devices and the old recovery code lose future access.',
          'Recover vault',
        )) {
      return;
    }
    code = await sync.recoverProtected(value);
    await showRecovery();
  }

  Future<void> disconnect({required bool retire}) async {
    if (!await confirm(
      retire ? 'Retire this vault?' : 'Disconnect this device?',
      retire
          ? 'This deletes the hosted vault for every device. Each device keeps its local contents. Without a connection, Keep deletes it as soon as it can.'
          : 'This device sends its last changes, keeps its vault and stops syncing. Your other devices still list it until you choose Remove on one of them. Without a connection, Keep goes on trying until your project has all of it, deletions included.',
      retire ? 'Retire vault' : 'Disconnect',
    )) {
      return;
    }
    try {
      await (retire ? sync.retire() : sync.leave());
    } finally {
      await checkExit();
    }
  }

  // Group the controls that complete one task. Keeping the gaps on the group
  // also keeps them correct as a fingerprint, recovery code or device appears.
  Widget group(List<Widget> children) =>
      formSection(children, shrink: true, spacing: fieldGap(context));

  Widget inputField(
    String label,
    TextEditingController controller, {
    ValueChanged<String>? changed,
  }) => TextField(
    controller: controller,
    autocorrect: false,
    enableSuggestions: false,
    onChanged: changed,
    textAlignVertical: LabelledField.text,
    decoration: InputDecoration(labelText: label),
  );

  List<Widget> unpairedControls() => [
    group([
      ExpansionTile(
        tilePadding: EdgeInsets.zero,
        childrenPadding: EdgeInsets.symmetric(vertical: fieldGap(context)),
        expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
        title: Text(
          project.text.isEmpty ? 'Use your Firebase project' : project.text,
        ),
        children: [
          group([
            inputField('Realtime Database URL', project),
            inputField('Web API key', webKey),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                button('Save project', () async {
                  await sync.configure(project.text, webKey.text);
                  savedProject = true;
                  final saved = await sync.project();
                  if (mounted) project.text = saved;
                  await checkProject();
                }),
                if (savedProject) button('Test saved project', checkProject),
              ],
            ),
          ]),
        ],
      ),
      actionButton(
        'Create synced vault',
        submit(() async {
          if (project.text.trim() != await sync.project()) {
            throw StateError(
              'Choose Save project first. The project above is not saved yet.',
            );
          }
          code = await sync.pair();
          await showRecovery();
        }),
        button: FilledButton.icon,
      ),
    ]),
    group([
      tile(
        'Join another device’s vault',
        const Text(
          'On the paired device, open Device sync and choose Show pairing QR.',
        ),
      ),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          if (Platform.isAndroid)
            button(
              'Scan pairing QR',
              () => scan(true),
              icon: Icons.qr_code_scanner,
            ),
          button(
            'Open QR image',
            () => scan(false),
            icon: Icons.image_outlined,
          ),
        ],
      ),
      inputField(
        'Pairing invitation',
        input,
        changed: (_) {
          if (fingerprint != null) setState(() => fingerprint = null);
        },
      ),
      if (fingerprint != null)
        tile(
          'Your device fingerprint',
          SelectableText(fingerprint!, style: technical),
        ),
      button(fingerprint == null ? 'Request access' : 'Check approval', join),
    ]),
    actionButton('Recover with offline code', submit(recover)),
  ];

  // Nothing else on the page applies to a pairing that is on its way out. Only
  // the owner can say that its project is gone.
  List<Widget> exitControls() => [
    group([
      tile(
        leaving
            ? 'This device is disconnecting'
            : 'This vault is being retired',
        Text(
          leaving
              ? 'Your project does not have everything yet. Keep goes on trying until it has.'
              : 'Your project has not deleted it yet. Keep goes on trying until it has.',
        ),
      ),
      button('Try now', finishExit),
      stopTrying(),
    ]),
  ];

  // Only the owner ends an exit the project has not confirmed.
  Widget stopTrying([String? record]) => button('Stop trying', () async {
    if (!await confirm(
      'Stop trying?',
      'Choose this only if the Firebase project is gone or no longer accepts this device. Whatever it still holds of the vault stays there, and Keep no longer deletes it. The vault stays on this device, disconnected.',
      'Stop trying',
    )) {
      return;
    }
    await sync.abandonExit(record);
    await checkExit();
  });

  List<Widget> protectedControls() => [
    group([
      tile('Barghest protected vault', Text(project.text)),
      button('Show pairing QR', showInvite, icon: Icons.qr_code),
      if (invite != null) ...[
        copyValue('Pairing invitation', invite!),
        const Text(
          'An invitation expires about 14 minutes after it is made. If the new device says it has expired, choose Show pairing QR again.',
        ),
      ],
      button('Check for pairing request', () async {
        pending = await sync.pendingAdmission();
        if (pending == null) {
          problem = 'No device has requested access.';
        }
      }),
      if (pending != null) ...[
        tile(
          'Compare with the new device',
          SelectableText(admissionFingerprint(pending!), style: technical),
        ),
        button('Approve matching device', () async {
          final device = short(admissionFields(pending!)[1]);
          await sync.approvePending(pending!);
          pending = null;
          invite = null;
          problem =
              'Approved. The new device can now join. To give it this device’s providers and API keys, choose Send providers under Paired device · $device.';
        }),
      ],
    ]),
    if (arrivedFrom != null || arrivedProblem != null)
      group([
        tile(
          arrivedFrom == null
              ? 'Providers sent to this device'
              : 'Providers from device ${short(arrivedFrom!)}',
          Text(
            arrivedProblem ??
                (arrived.length == 1
                    ? '${arrived.single.config.name}, with its API key. A provider names where its conversations are sent, so add it only if you sent it.'
                    : '${[for (final a in arrived) a.config.name].join(', ')}, with their API keys. Each one names where its conversations are sent, so add them only if you sent them.'),
          ),
        ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (arrivedProblem == null)
              button('Add to this device', addProviders),
            if (receipt != null) button('Discard', discardProviders),
          ],
        ),
      ]),
    group([
      if (sync.deviceId != null)
        tile('This device · ${short(sync.deviceId!)}', null),
      for (final uid in sync.otherMembers)
        tile(
          'Paired device · ${short(uid)}',
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              button('Send providers', () => sendProviders(uid)),
              button('Remove', () async {
                if (await confirm(
                  'Remove this device?',
                  'It keeps downloaded data. Future changes use a fresh key for the remaining devices. Providers it has not collected are deleted. The signed list of devices keeps its ID.',
                  'Remove device',
                )) {
                  await sync.removeMember(uid);
                }
              }),
            ],
          ),
        ),
      button('Sync now', () async {
        await refresh();
        problem =
            'Checked the hosted vault. Open Keep on the other device to check its copy.';
      }),
      if (recovery != null)
        button('Save recovery code', showRecovery)
      else
        button('Replace recovery code', () async {
          if (await confirm(
            'Replace recovery code?',
            'The previous recovery code loses access. Store the replacement offline.',
            'Replace',
          )) {
            try {
              await sync.replaceRecovery();
            } catch (_) {
              // The code of an earlier attempt can have become the valid one.
              recovery = await sync.recoveryToShow();
              rethrow;
            }
            await showRecovery();
          }
        }),
      button('Replace synced vault with this device', () async {
        if (await confirm(
          'Replace the synced vault?',
          'Your project then holds this device’s vault. Other devices adopt it when they reconnect. Edits they have not synced yet are replaced too. What was deleted on another device stays deleted.',
          'Replace synced vault',
        )) {
          await sync.cleanup();
          problem =
              'Your project now holds this device’s vault. Other devices adopt it when they sync.';
        }
      }, destructive: true),
    ]),
    group([
      button('Disconnect this device', () => disconnect(retire: false)),
      button(
        'Retire hosted vault',
        () => disconnect(retire: true),
        destructive: true,
      ),
    ]),
  ];

  Widget syncStatus() => ValueListenableBuilder(
    valueListenable: sync.status,
    builder: (context, status, _) {
      if (status == null) return const SizedBox.shrink();
      final (title, detail) = switch (status.state) {
        SyncState.synced => (
          'Last sync with host succeeded',
          'This vault matched the host at the last exchange. Open Keep on the other device to confirm it received your changes.',
        ),
        SyncState.pending => (
          'Sync pending',
          'Saved on this device. Check the connection and choose Sync now, or wait for automatic sync.',
        ),
        SyncState.requiresAttention => (
          'Sync requires attention',
          'Local changes remain saved. Open Last sync diagnostic for the cause, then choose Sync now.',
        ),
      };
      final failure = status.lastFailure, at = status.syncedAt;
      return group([
        tile(
          title,
          Text(
            at == null
                ? detail
                : '$detail\nLast matched · ${TimeOfDay.fromDateTime(at).format(context)}, ${MaterialLocalizations.of(context).formatMediumDate(at)}',
          ),
        ),
        if (failure != null)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text(
              status.state == SyncState.synced
                  ? 'Previous sync failure'
                  : 'Last sync diagnostic',
            ),
            expandedCrossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SelectableText(
                '${failure.observedAt.toLocal()}\n${failure.detail}',
                style: technical,
              ),
            ],
          ),
      ]);
    },
  );

  @override
  Widget build(BuildContext context) => ReadingPage(
    appBar: PageBar(title: const Text('Device sync')),
    body: SingleChildScrollView(
      padding: pageInset,
      child: Align(
        alignment: AlignmentDirectional.topStart,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 600),
          child: formSection([
            if (code == null)
              ...unpairedControls()
            else ...[
              syncStatus(),
              ValueListenableBuilder(
                valueListenable: sync.oldRules,
                builder: (context, old, _) => old
                    ? group([
                        tile(
                          'Database rules need an update',
                          const Text(
                            'Your Firebase project still has rules from an older Keep. They refuse some deletions, such as a retired vault. In the database’s Rules tab, replace everything with Keep’s rules file and choose Publish. Keep then deletes what was left.',
                          ),
                        ),
                      ])
                    : const SizedBox.shrink(),
              ),
              if (leaving || retiring)
                ...exitControls()
              else
                ...protectedControls(),
            ],
            for (final MapEntry(key: record, value: host) in elsewhere.entries)
              group([
                tile(
                  'Another vault is being retired',
                  Text(
                    '$host has not deleted it yet. Keep goes on trying until it has.',
                  ),
                ),
                stopTrying(record),
              ]),
            if (busy) LinearProgressIndicator(semanticsLabel: working),
            if (problem != null)
              Semantics(
                key: outcome,
                liveRegion: true,
                child: SelectableText(problem.toString()),
              ),
          ], spacing: 20),
        ),
      ),
    ),
  );
}
