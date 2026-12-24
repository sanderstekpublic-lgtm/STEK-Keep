# Troubleshooting

Find the message or the symptom. Your writing is saved on your device before Keep does anything that can fail, so take your time.

**On this page:** [Installing](#installing) · [Opening a vault](#opening-a-vault) · [No reply](#no-reply) · [A strange reply](#a-strange-reply) · [Sync](#sync) · [Voice](#voice) · [Files](#files) · [Asking for help](#asking-for-help)

## Installing

| What you see | What to do |
| --- | --- |
| Windows: **Smart App Control is on for this PC** | Windows only starts apps signed through an authority Microsoft trusts, and Keep isn’t. Nothing was installed. [What the switch does](../README.md#installation-screens) |
| Windows: **The ZIP does not match its publisher signature** | The download is damaged or isn’t ours. Nothing was installed. Run the line again. If it repeats, tell us. |
| Windows: **Another Keep install is running** | Let the other window finish, then run the line again. |
| Android: the update won’t install over an old Keep | RC 1.0.15 and earlier used another signing key. **Don’t uninstall yet.** [Save your vault first](android-install.md#coming-from-rc-1015-or-earlier). |
| Galaxy: installation is blocked | Look for the name in the message. **Auto Blocker** and the browser’s install permission are two different switches. [Galaxy steps](android-install.md#samsung-galaxy) |
| Ubuntu: `apt update` reports an error for Keep’s source | Installed before build 2114? [Run the install line once more](../README.md#desktop-linux). |
| Ubuntu: **The signing key … is not the one this installer expects** | Stop there and tell us. Nothing was installed. |

## Opening a vault

| What you see | What to do |
| --- | --- |
| **A newer version of Keep saved this vault** | Update Keep. An older version can’t open a vault a newer one has upgraded. |
| **This vault needs its original key or a backup** | The key lives in your system’s credential store: Windows, the Android Keystore or the Ubuntu login keyring. If it is gone, restore a backup. Without the key or a backup, nobody can open the vault. |
| **This vault is missing, empty or damaged** | Choose **Try again** first. Then **Open backup in a separate vault**. Don’t delete the old folder until the restored vault is right. |
| Ubuntu: Keep can’t reach the keyring | Unlock the login keyring. Automatic sign-in can leave it locked. |
| **Could not open the backup** | A wrong password and a damaged file look the same. Check the password, then try another copy. |

## No reply

Keep says what it could establish. **Technical details** has the status, the code and a request number you can quote to your provider.

| Keep says | Usually |
| --- | --- |
| Authentication failed | The API key is wrong, expired or belongs to another provider. |
| The provider reported insufficient credit | Exactly that. |
| The usage allowance is exhausted | A plan limit. Wait for the reset or change the plan. |
| The provider is limiting requests | Wait. Keep shows how long when the provider says. |
| Too many requests are running | Your plan allows one or two at a time. Set the account limit in **Providers** so Keep queues them. |
| The requested model was not found | It was renamed or retired. Refresh the list and pick again. |
| The request exceeds the context limit | Lower **context** in the model’s settings to what the host really accepts, or lower the output budget. |
| The output budget was reached or rejected | Raise it. Reasoning is paid from the same budget, so a model that thinks a lot can spend it all before the first word. |
| The model rejected the reasoning setting | Choose another level. Keep lists the ones the service named. |
| No eligible host could serve the request | Your pin, your blocks and **Permissive hosts only** left nobody, or the host is down. Open **Serving hosts**. |
| The provider declined this content | The provider’s rules, not ours. Another host or model may think differently. |
| The service returned no usable content | Often a reasoning model that ran out of budget. Raise the output budget. |
| The connection failed | Check the network and the address. |

**A model on your own PC doesn’t answer your phone.** On the phone, `localhost` is the phone. Use the PC’s number on your network, such as `192.168.1.20`, and not its name. Start the server so that it listens there, and let it through the firewall. Keep doesn’t send an API key over plain HTTP to another machine, so choose no key or put HTTPS in front.

**It’s just slow.** Look at **First readable text** in **Enthusiast stats**. A long wait before the first word is usually the model thinking or the host queueing. Try a lower reasoning level or another host.

## A strange reply

| It | Try |
| --- | --- |
| Forgot something important | **Last Request → Trace**. If the memory isn’t there, pin it or add the words you use for it. If it is, the model ignored it. |
| Contradicts your latest edit | The Actor may still be reading an older Soul Engine sheet. **Save & recompile**. |
| Writes your lines for you | Say so in **Response directive**, and regenerate. Some models can’t help themselves. |
| Repeats a phrase | **Reply rules**. |
| Answers in the wrong language | **Settings → Conversation → Reply language**. |
| Knows what happened on another branch | It shouldn’t. A memory you wrote yourself belongs to no branch, so it applies on all of them. Retire it. |
| Went somewhere you don’t want | **Regenerate** with a direction, **Edit reply**, or **Leave out of future replies**. |

## Sync

Open **Settings → Vault & sync → Device sync**. It shows the last successful exchange and, under **Last sync diagnostic**, the last failure.

| What you see | What to do |
| --- | --- |
| **Save project** refuses | It names the missing step: Email/Password sign-in, or the database rules. [The five steps](../MIGRATION.md#set-up-device-sync) |
| **Database rules need an update** | Replace the rules in the Firebase console with [the current ones](../sync/database.rules.json). Keep then finishes the waiting deletions by itself. |
| **This invitation has expired** | It lives about 14 minutes. Show a fresh QR. If a fresh one also fails, check both clocks. |
| **The synced vault no longer accepts this device** | It was removed on another device, or the rules changed. Your content stays. Disconnect, then pair again. |
| The other device doesn’t show my latest message | Open Keep there. On Android, background sync runs when the system lets it. |
| One device stopped after an update | Update all of them. |
| Two devices had different settings | Keep asks once, on the one you updated second. |
| Disconnecting or retiring doesn’t finish | It repeats until your project confirms. If you deleted the project itself, choose **Stop trying**. |
| I lost every paired device | **Recover with offline code** in Device sync, with the code and the project’s address and key. No code? Then only a backup helps. |

## Voice

| What you see | What to do |
| --- | --- |
| Pocket TTS isn’t offered or won’t play | Install it on this device too. Samples sync. The engine doesn’t. |
| **Choose a WAV with at least three seconds of speech** | Save it as 16-bit PCM, 8 to 48 kHz, one speaker. |
| **Windows blocks the microphone for Keep** | Windows **Settings → Privacy & security → Microphone → Let desktop apps access your microphone**. |
| A paired device uses another voice | That system voice isn’t installed there. Pick a sample or a cloud voice. |

## Files

| What you see | What to do |
| --- | --- |
| **This ZIP has no Keep Figure card at its top level** | You zipped the folder. Zip what is in it. |
| **The ZIP holds “…”, which the card does not list** | Remove the file or add it under `photos`. |
| **Line 12: …** | The card has a mistake there. [The format](figure-files.md) |
| **Unknown field** | A typo, or a newer Keep wrote it. |
| Another app’s character card won’t open | Keep reads its own. Copy the text into a new Figure. |

## Asking for help

- Something is broken: the [bug report form](https://github.com/sanderstekpublic-lgtm/STEK-Keep/issues/new?template=bug-report.yml).
- A question, or a build that won’t: [r/Keep_SandersTek](https://www.reddit.com/r/Keep_SandersTek/).
- A security problem: [privately](../SECURITY.md).

Give the version from **Settings → System**, the platform, what you did and the text under **Technical details**. **Don’t post Last Request as it is.** It holds your conversation. We don’t need to know, and neither does the rest of GitHub.
