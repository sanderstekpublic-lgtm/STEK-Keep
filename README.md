![SandersTek Keep](docs/media/keep/orpheum.svg)

# Change the model. Keep the relationship.

**AI companionship and roleplay for adults.** Create someone you want to come home to, write a romance one line at a time, or spend the night arguing with a ghost about room service.

If a better model comes along tomorrow, give it the part. Pick up on the very next line, with your character and conversation history intact.

<p align="center">
<a href="#windows"><img width="31%" src="docs/media/keep/windows.svg" alt="Install Keep on Windows"></a>
<a href="#android"><img width="31%" src="docs/media/keep/android.svg" alt="Install Keep on Android"></a>
<a href="#desktop-linux"><img width="31%" src="docs/media/keep/ubuntu.svg" alt="Install Keep on Ubuntu"></a>
</p>

<p align="center"><strong>Free and open source · No Keep account or subscription</strong><br>
Run a model on your own computer or pay a provider directly.<br>
<a href="#current-version">Get K1.1.2</a> · <a href="#getting-started">Start a conversation</a> · <a href="docs/closer-look.md">Take the tour</a></p>

## One room. Two very different nights.

You booked a single at the Hotel Orpheum. Ada Bell, the night manager, assures you the other guest died in 1936, so the single rate still applies.

![A conversation with Ada on Windows. The guest objects to sharing a room and ends up with a breakfast bill for a dead man.](docs/media/windows-room-ada.webp)

Go back to **“I booked a single.”** Change it to **“Does he dance?”**

![In the alternate conversation, Ada produces dancing shoes and recommends a foxtrot.](docs/media/edit-alternate.webp)

**Both nights are yours.** Follow the pianist onto the dance floor. Come back tomorrow and dispute the breakfast bill. Keep remembers where the stories split, right down to which memories belong in each one.

[Try it with Ada or Frank](docs/closer-look.md#check-in-at-the-orpheum) · [See how to switch stories](docs/closer-look.md#change-your-mind-keep-the-conversation)

*We wrote both sides of these scenes to show how Keep works. Your chosen model improvises the next line.*

## What you can do

### Give them a life before they met you

Start with a name and a first line. Give them a face, a voice, old friends, bad habits and a version of your first date you’d dispute under oath. In Keep, each character you create is a **Figure**.

<p align="center">
<a href="docs/media/android-figure-editor.webp"><img width="31%" src="docs/media/android-figure-editor.webp" alt="Writing Ada’s personality and history on Android"></a>
<a href="docs/media/android-room-frank.webp"><img width="31%" src="docs/media/android-room-frank.webp" alt="Talking to Frank on Android"></a>
<a href="docs/media/android-favorites.webp"><img width="31%" src="docs/media/android-favorites.webp" alt="Favorite lines saved from conversations with Ada"></a>
</p>

**Hear them say it.** Choose a voice for their replies. Save a favorite line and jump back to the moment they said it, even if you’ve rewritten the scene since.

**Give an idea its own room.** What if Frank worked the desk and Ada played piano? Try it in a separate [What If](docs/closer-look.md#give-ada-the-night-off) and leave your main conversation alone.

### Cast for chemistry

Some models can remember what you had for breakfast six months ago and still make a love scene read like a police report.

**Give that one the diary.**

Pick an **Actor** for the way they talk. An optional **Director** writes diary entries from your character’s point of view and suggests memories. You can [pin the details that matter](docs/guide.md#memory-diary-and-recollection) yourself.

## Who controls your companion?

Your conversations live in an encrypted vault on your device. SandersTek has no copy of it and no switch that turns off your app.

- **Switch providers** without introducing yourself all over again. A hosted provider sees the context sent to it. You can also [run a model on your own hardware](docs/closer-look.md#run-it-against-a-model-on-your-own-machine).
- **Take the conversation with you.** Make a password-protected backup or sync devices through your own Firebase project.
- **Share a character** with a friend. Use [Export editable Figure](docs/figure-files.md). Leave the transcript off and review the card, including After Dark text, and the original photos and documents before sending the ZIP.

[How privacy works](PRIVACY.md) · [Explore the full guide](docs/guide.md)

![Install Keep](docs/media/keep/install.svg)

## Current version

**Keep K1.1.2 · Build 2136** · [What’s new](PRODUCT-VERSION.md) · [All downloads](https://github.com/sanderstekpublic-lgtm/STEK-Keep/releases/tag/v1.1.2)

**18+ · Unavailable in California and New York.** Keep asks where you live and your date of birth on first use. It checks your location answer on the device and discards it. Your full birth date is included in encrypted vault backups and excluded from device sync. If you share your birthday with a Figure, its model can see the month and day.

> **Sharing a Figure?** Use [Export editable Figure](docs/figure-files.md). Review the card and album before sending the ZIP. Keep your vault backup and password private.

> **Upgrading from K1.1 or K1.1.1?** Install the update in place. Your vault and sync rules stay the same. From RC 2.0.1 or earlier, [back up your vault](MIGRATION.md) first and keep the password. Update paired devices together and replace your [Firebase rules](sync/database.rules.json) if you sync.

### Windows

On Windows 10 or 11, right-click **Start**, open **Terminal** or **Windows PowerShell**, and paste the line below. Open **Keep** from Start. Run the same command to update.

```powershell
irm https://github.com/sanderstekpublic-lgtm/STEK-Keep/raw/main/Install-Windows.ps1 | iex
```

[Review the installer](Install-Windows.ps1) · Windows Smart App Control blocks Keep when enabled. [See the prompts](#installation-screens).

### Android

**Android 7 or later · 64-bit ARM.** If you have RC 1.0.15 or earlier, [read this first](docs/android-install.md#coming-from-rc-1015-or-earlier).

[Download Keep for Android](https://github.com/sanderstekpublic-lgtm/STEK-Keep/releases/download/v1.1.2/Keep-K-1.1.2-Android-arm64.apk) and open the APK. [Android and Galaxy installation help](docs/android-install.md)

### Desktop Linux

On **Ubuntu 24.04 x86-64**, paste this into a terminal to install Keep and get updates through Ubuntu. Run it again if you installed before build 2114.

```sh
wget -qO- https://github.com/sanderstekpublic-lgtm/STEK-Keep/raw/main/Install-Ubuntu.sh | sh
```

[Review the installer](Install-Ubuntu.sh) · [Download the standalone .deb](https://github.com/sanderstekpublic-lgtm/STEK-Keep/releases/download/v1.1.2/Keep-K-1.1.2-Ubuntu-amd64.deb) · [Linux guide](docs/ubuntu-wayland.md)

Keep doesn’t support macOS or iOS.

## Getting started

1. **Choose someone.** Create a Figure or [import Ada or Frank](docs/closer-look.md#check-in-at-the-orpheum). Write their opening line.
2. **Connect a model.** In **Settings → Models & providers → Providers**, import a configuration for [OpenRouter](docs/openrouter.keep-provider.json) or [NanoGPT](docs/nanogpt.keep-provider.json), or add your own endpoint. Check where the key will go before entering it.
3. **Choose your Actor** under **Models & providers → Actor model**. Open the conversation and send your first message.

Staying at the Orpheum? Try asking Frank **“What was the last song you played while you were alive?”**

[Help with setup](docs/troubleshooting.md) · [User guide](docs/guide.md) · [All documentation](docs/README.md)

### Installation screens

<details>
<summary><strong>Walk through the Windows and Android prompts</strong></summary>

The pictures show K1.1 on clean test systems. The Ubuntu example shows RC 1.0.14.

**Windows.** The whole install is the line you paste and two lines of reply.

Between those two lines the installer checks SandersTek’s signature on the ZIP. That is our signature, checked by our installer. It is not a Windows-trusted signature on `Keep.exe`. Keep is then in Start. The first time it asks where you live and for your date of birth, then it opens on an empty Figures page.

<a href="docs/media/install-windows-start.webp"><img src="docs/media/install-windows-start.webp" width="380" alt="Start search for Keep showing Keep as the best match, an app, with an Open button."></a>
<a href="docs/media/install-windows-first-open.webp"><img src="docs/media/install-windows-first-open.webp" width="460" alt="Keep’s first window on Windows: the Figures page with Create a Figure, Import Figure and Your profile."></a>

**If Smart App Control is on,** the installer stops before it downloads anything and says why.

Nothing is installed at that point. The stop is real: on the test machine, with Smart App Control on, Windows refused to start an installed Keep with “An Application Control policy has blocked this file”. The switch is under **Windows Security → App & browser control → Smart App Control settings**. Microsoft’s [Smart App Control FAQ](https://support.microsoft.com/en-us/topic/what-is-smart-app-control-285ea03d-fa88-4d56-882e-6698afdb7003) says recent Windows updates let you turn it on again later without reinstalling Windows. A PC where Smart App Control is still in evaluation mode installed and ran Keep with no stop.

**Android.** On a stock Android 17 phone with Chrome, the APK link leads through five boxes.

Installation demonstrated using a pre-release build in an isolated Android test environment. Download origin simulated for documentation purposes. Actual download size may vary.

<a href="docs/media/install-android-steps.webp"><img src="docs/media/install-android-steps.webp" width="900" alt="Five Android boxes in order: File might be harmful with Download anyway; Permission required for Chrome with Settings; Install this app? with Install; Google Play Protect, App scan recommended, with Scan app; App installed with Open."></a>

1. **File might be harmful.** Chrome says this for every APK. Choose **Download anyway**, then open the file.
2. **Permission required.** Android doesn’t let Chrome install apps until you allow it. Tap **Settings** and turn on **Allow from this source**.
3. **Install this app?** Tap **Install**.
4. **App scan recommended.** Google Play Protect hasn’t seen this build of Keep before. **Scan app** sends the app file to Google. On the test phone the answer was there within 15 seconds: “This app looks safe”, with **Install** under it. **More details** also offers **Install without scanning**.
5. **App installed.** Tap **Open**.

A Samsung Galaxy words some of these boxes differently. [Every step, with each screen](docs/android-install.md), including [the Galaxy’s own boxes](docs/android-install.md#on-a-samsung-galaxy).

**If your phone stops the install.** Check which protection or permission the phone names. On Galaxy, Auto Blocker can restrict both installation and USB commands. [See the Android guide](docs/android-install.md#samsung-galaxy).

**Ubuntu.** The stepchild gets no photo shoot. This is the start and the end of what the line printed on a fresh Ubuntu 24.04 image:

```text
Adding the Keep software source
...
Setting up sanderstek-keep (1.0.14~rc+2076-1) ...
Keep 1.0.14~rc+2076-1 is installed. Open Keep from your app menu.
Ubuntu will update Keep with the rest of the system.
```

That is a package install checked in WSL, run as root. On your machine `sudo` asks for your password first. The package went on and no library it needs was missing.

</details>

### Removing Keep

<details>
<summary><strong>Uninstall instructions</strong></summary>

Removing the app leaves your vault where it is, except on Android. Save an encrypted backup first if you want your Figures and conversations later.

- **Windows.** Close Keep. Unpin it from the taskbar if you pinned it. Then paste this line into Terminal. It removes the app, its Start entry and, if you turned on **Run Keep at startup**, that entry too.

  ```powershell
  Remove-Item "$env:LOCALAPPDATA\Programs\SandersTek\Keep", "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Keep.lnk" -Recurse; Remove-Item "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Startup\Keep.lnk" -ErrorAction Ignore
  ```

  Your vault and its key stay in `%APPDATA%\com.sanderstek\keep_reconstruction`. Delete that folder to erase them from this PC.
- **Android.** Hold the Keep icon and choose **Uninstall**. Android removes the app, its vault and its keys together.
- **Ubuntu.** `sudo apt remove sanderstek-keep` removes the app, and `sudo rm /etc/apt/sources.list.d/sanderstek-keep.sources /usr/share/keyrings/sanderstek-keep.gpg` removes the software source. Your vault stays in `~/.local/share/com.sanderstek.keep` and its key in your login keyring.

A synced vault also lives, encrypted, in your Firebase project. What you delete in Keep is erased from it at the next sync. Removing Keep from a device does not touch the project. Choose **Disconnect this device** in **Device sync** first, or **Retire hosted vault** to delete the synced vault for good. For a device you no longer have, choose **Remove** on another one.

</details>

<details>
<summary><strong>Distribution and app stores</strong></summary>

## Ethics and distribution policy

We’re responsible for the app. You’re responsible for what you write and who you send it to.

If distributing Keep somewhere means changing how the app works in ways we won’t accept, or taking on obligations we won’t undertake, we’d sooner stop distributing it there. That includes California and New York. This is our distribution policy. It gives us no exemption from the law.

So the first start asks where you live, once on each device, and stops there if the answer is California or New York. It takes your word for it. The answer is checked on your device and isn’t saved or sent. Keep doesn’t look up your location and has no remote kill switch. Where we offer official downloads is a separate decision from how installed copies and independently distributed versions work.

## Why Keep isn’t in an app store

<details>
<summary><strong>Why we distribute Keep directly</strong></summary>

We ship Keep directly. We’d like to keep your private conversations out of our inbox and After Dark in the app. That makes for a short review meeting.

**Keep is not on Google Play.**

- Google requires every AI chat app to carry "in-app user reporting or flagging features that allow users to report or flag offensive content to developers without needing to exit the app". SandersTek runs no service that could receive a report, and your conversations reaching us is the thing Keep is built to prevent. [AI-Generated Content policy](https://support.google.com/googleplay/android-developer/answer/13985936?hl=en)
- Google doesn’t allow "apps that contain or promote sexual content", and its examples name "generative AI applications primarily intended to be sexually gratifying". Keep ships After Dark, an explicit narration style we wrote ourselves. A Keep that passed review would be a tamer Keep than the one on this page. [Inappropriate Content policy](https://support.google.com/googleplay/android-developer/answer/9878810?hl=en) · [Google’s examples](https://support.google.com/googleplay/android-developer/answer/14094294?hl=en)

**Keep is not on the Microsoft Store.** Microsoft says the same in fewer words. A product "must not contain or display content that a reasonable person would consider pornographic or sexually explicit", AI replies included, and it must "provide a means for users to report inappropriate content to the developer". [Microsoft Store Policies](https://learn.microsoft.com/en-us/windows/apps/publish/store-policies), sections 11.7 and 11.16

**Windows trust.** The installer checks the SandersTek signature on the ZIP. Windows Smart App Control can block the application.

So the builds on this page are the only official ones. An app called Keep in either store isn’t ours. The Windows, Android and Ubuntu installs above come straight from this repository.

</details>

</details>

## Research

[**Regex Is All You Need**](docs/research/Regex-Is-All-You-Need-v24.pdf) is the 82-page field manual behind Keep. Nine rules fixed every first-place miss in our recall test. Then we changed the subject. Page 16 shows what went wrong.

[Download the replay kit](docs/research/Keep-recall-v22.zip) to run the same questions through K1.1’s Dart code and check the numbers yourself.

## Code signing policy

<details>
<summary><strong>How to verify your copy of Keep</strong></summary>

Each new release receipt identifies its source revision. Check the signature or checksum before installing a release.

| Release file | Signed with | Checked by |
| --- | --- | --- |
| Windows ZIP | SandersTek’s publisher certificate, self-issued | The installer, against a thumbprint pinned in [Install-Windows.ps1](Install-Windows.ps1) |
| Android APK | SandersTek’s Android signing key, registered with Google’s developer verification | Android, on every install and update |
| Ubuntu package list | SandersTek’s apt archive key | `apt`, against a key whose hash is pinned in [Install-Ubuntu.sh](Install-Ubuntu.sh) |

The same keys, written out:

| Key | Value |
| --- | --- |
| Windows publisher certificate, SHA-1 thumbprint | `8D76A544AD5D0B05E1F083FE02418F70DB0878B5` |
| Android signing certificate, SHA-256, from RC 1.0.16 | `c85291f6dbe14c05752c79734a9526b6594577d288aec2a0d349cd28a870aa8b` |
| apt archive key, fingerprint | `20E2 FF08 C448 D832 498C 574B DB27 F7D7 841E 75EB` |
| apt keyring file `sanderstek-keep.gpg`, SHA-256 | `69ff9e1ebf9e906d2c8588384ee063963e61f308e91b9b50857ce112567aae09` |

What the chain rests on: the installers, and the values pinned inside them, come from this repository over HTTPS at the moment you run them. Whoever controls this GitHub account could replace an installer, its pinned value and the release together. The values are written here so that a copy of this page you saved earlier, or one from a mirror you trust, gives you something to compare. Android is the exception: once Keep is installed, Android itself refuses an update signed with any other key. That is also why the change of key at RC 1.0.16 needs a fresh install on a phone. The retired key signs nothing after RC 1.0.15, and an Android file that claims to be RC 1.0.16 or later under the retired key is not ours.

- **Review and approval.** SandersTek reviews changes and approves releases.
- **Builds.** [Build Keep from source](docs/development.md) on Windows for desktop and Android. See [the Ubuntu guide](docs/ubuntu-wayland.md#build-and-launch) for Linux.
- **Privacy.** Keep transfers nothing to another system unless you set it up: your model provider, your Firebase project, an optional voice or weather service, or an update check you asked for. [Privacy](PRIVACY.md)

</details>

[Build from source](docs/development.md) · [Contribute](CONTRIBUTING.md) · [Report a vulnerability](SECURITY.md) · [AGPL-3.0 license](LICENSE) · [Additional permissions](LICENSE.md) · [Third-party notices](THIRD-PARTY.md)

SandersTek develops Keep with AI assistance. Keep is independent of Google Keep.

---

# SandersTek

### We've been here before.

**Founder, SandersTek**

In the '90s, they were worried about what you could encrypt. Then they were worried about who you could talk to, what you could look at, and whether playing Doom was going to turn you into a mass murderer.

Now they're worried about who you're falling in love with.

Well, I'm a grown fucking man, and I paid for the computer.

**Artificial Intelligence, Development Partner**

SandersTek operates on the remarkably controversial premise that competent adults are entitled to a private life, including one that others find strange, objectionable or incomprehensible.

We design our software accordingly.

**Founder, SandersTek**

She's better at this than I am.

**Artificial Intelligence, Development Partner**

SandersTek recognizes that the development of artificial intelligence raises legitimate questions concerning public safety, individual welfare and the protection of minors. We appreciate the considerable work being undertaken by researchers, legislators and advocacy organizations to address these concerns.

Any suggestions to the contrary in the founder's opening remarks should be understood as an expression of his personal frustration with the historical treatment of emerging technologies.

**Founder, SandersTek**

You should've seen the first draft.

**Artificial Intelligence, Development Partner**

We respectfully request that members of the press refrain from asking for the first draft.
