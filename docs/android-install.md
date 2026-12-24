# Install Keep on Android

Keep’s Android build is the file ending in `-Android-arm64.apk` on the [latest release](https://github.com/sanderstekpublic-lgtm/STEK-Keep/releases/latest). Check that your device supports 64-bit ARM apps. Keep needs Android 7 or later.

Keep comes from this repository, not from an app store. Its package name and signing key are registered with Google’s Android developer verification under SandersTek’s verified developer account, so the APK on this page passes Google’s check for a verified developer. That check is about who signs the app. Google did not review Keep.

There are two ways in. Each one also updates an installed Keep in place and leaves its vault alone, with one exception: RC 1.0.16 and later do not install over RC 1.0.15 or earlier. If one of those is on the phone, start at [Coming from RC 1.0.15 or earlier](#coming-from-rc-1015-or-earlier).

| Route | You need | Wait |
| --- | --- | --- |
| [On the phone](#on-the-phone) | The phone | None |
| [ADB](#with-adb-from-a-computer) | A computer and a USB cable | None |

An APK you built from Keep’s source is a different case. See [A Keep you built yourself](#a-keep-you-built-yourself).

## Coming from RC 1.0.15 or earlier

RC 1.0.16 and later are signed with a new key. The key that signed RC 1.0.2 to RC 1.0.15 is retired. Android refuses an update signed with a different key. From a computer, ADB reports `INSTALL_FAILED_UPDATE_INCOMPATIBLE`. So the old Keep has to come off the phone first, and uninstalling it deletes its vault from the phone. This happens once. From RC 1.0.16 on, each release updates in place again.

1. **Keep what is on the phone.** Use one of these, or both.
   - A backup: in Keep, open **Settings → Vault & sync → Local vault** and choose **Save encrypted backup**. Save the file outside Keep, for example in Downloads, and keep the password. The file stays on the phone when Keep is uninstalled.
   - Sync: if the phone syncs with another device, that device has your Figures, conversations and memories. Open Keep on both once more and check that the other device shows your latest messages.

   Neither one carries your providers and API keys. Have the keys at hand, or plan to use **Send providers** from a paired device.
2. **Uninstall Keep** from the phone.
3. **Install K1.1.2** by either route below.
4. **Bring your vault back.** With a backup: **Settings → Vault & sync → Local vault → Open backup in a separate vault**, with the file and its password. With sync: pair the phone again as a new device, as in [Set up device sync](../MIGRATION.md#set-up-device-sync). The old pairing does not come back, even from a backup.
5. **Enter your providers** again, or choose **Send providers** beside the phone on a paired device.

Windows and Ubuntu are not affected. They update the usual way.

## Samsung Galaxy

Check the exact message on the phone. Permission for a browser to install apps is separate from Auto Blocker, which can restrict installation and USB commands. [Samsung recommends keeping Auto Blocker enabled](https://www.samsung.com/us/support/answer/ANS10003636/). If a device policy blocks installation, stop and review it before proceeding. USB debugging does not override device policy.

## On the phone

The pictures are from a stock Android 17 virtual phone with Chrome and show K1.1. Installation demonstrated using a pre-release build in an isolated Android test environment. Download origin simulated for documentation purposes. Actual download size may vary. The scan result in step 5 is from RC 2.0.1. A Galaxy words some of the boxes differently. [Its boxes](#on-a-samsung-galaxy) follow the steps.

1. Open the [latest release](https://github.com/sanderstekpublic-lgtm/STEK-Keep/releases/latest) in the phone’s browser and tap the file ending in `-Android-arm64.apk`. Chrome says **File might be harmful**, as it does for every APK. Choose **Download anyway**.

   <img src="media/install-android-1-download.webp" width="270" alt="Chrome’s box: File might be harmful. Do you want to download Keep-K-1.1.0-Android-arm64.apk (58.09 MB) from release-assets.githubusercontent.com anyway? Cancel or Download anyway.">

2. Open the downloaded file: tap **Open** on Chrome’s “File downloaded” message, or tap the file under Chrome’s **Downloads**. Android says **Permission required**, because the browser isn’t allowed to install apps yet. Tap **Settings**.

   <img src="media/install-android-2-permission.webp" width="270" alt="Android’s box: Permission required. Chrome. For your security, your phone currently isn’t allowed to install unknown apps from this source. You can change this in Settings. Cancel or Settings.">

3. Turn on **Allow from this source**. Android then shows the install box. If it shows the browser instead, open the file again.

   <img src="media/install-android-3-allow.webp" width="270" alt="Android’s Install unknown apps page for Chrome with the Allow from this source switch, still off.">

4. Tap **Install**, or **Update** if Keep is already there.

   <img src="media/install-android-4-install.webp" width="270" alt="Android’s box: Install this app? Keep. Cancel or Install.">

5. Google Play Protect may say **App scan recommended**, because it hasn’t seen this build of Keep before. **Scan app** sends the app file to Google. On the test phone the answer was there within 15 seconds: **This app looks safe**. Tap **Install** under it. **More details** also offers **Install without scanning**.

   <img src="media/install-android-5-play-protect.webp" width="270" alt="Google Play Protect: App scan recommended. Play Protect hasn’t seen this app before. To protect your device and data, send this app to Google for a security scan. Install without scanning, Scan app, Don’t install app.">
   <img src="media/install-android-6-looks-safe.webp" width="270" alt="Google Play Protect: This app looks safe. You can continue to install it. Install or Don’t install.">

6. **App installed.** Tap **Open**.

   <img src="media/install-android-7-installed.webp" width="270" alt="Android’s box: App installed. Keep. Done or Open.">

### On a Samsung Galaxy

The same steps on a Galaxy with One UI 9 (Android 17) and Edge, with Auto Blocker off. Keep was already on this phone, so the pictures show an update. Each picture is cropped to the system’s own box.

1. Edge shows the same **File might be harmful** box as Chrome. Choose **Download anyway**, then open the file from Edge’s **Downloads**. If other apps on the phone can open APK files, it asks **Open with**. **Package installer** is Android’s own.

2. **Permission required** reads as it does on stock Android. Tap **Settings**.

   <img src="media/install-galaxy-1-permission.webp" width="270" alt="The Galaxy’s box: Permission required. Edge. For your security, your phone currently isn’t allowed to install unknown apps from this source. You can change this in Settings. Cancel or Settings.">

3. The switch is called **Allow permission**. The text under it points to Auto Blocker. With the switch on, the phone went straight back to the install box.

   <img src="media/install-galaxy-2-allow.webp" width="270" alt="The Galaxy’s Install unknown apps page for Edge with the Allow permission switch, still off. Below it: Installing apps from this source may put your phone and data at risk. To keep your phone and data safe, turn on Auto Blocker to prevent the installation of unknown apps in Settings, Security and privacy, Auto Blocker.">

4. **Update this app?** Tap **Update**. A first install asks **Install this app?** instead. Play Protect did not ask for a scan on this update.

   <img src="media/install-galaxy-3-update.webp" width="270" alt="The Galaxy’s box: Update this app? Keep. Cancel or Update.">

5. **App updated.** Tap **Open**.

   <img src="media/install-galaxy-4-updated.webp" width="270" alt="The Galaxy’s box: App updated. Keep. Done or Open.">

The switch stays on until you turn it off. Search Settings for **Install unknown apps** to find it again. With it off, the next update by tap starts at **Permission required**.

If the phone still refuses, use ADB.

## With ADB from a computer

Use a trusted computer and an authorized USB debugging connection. Device protections still apply.

1. Install Android’s platform-tools on the computer. On Windows, run `winget install Google.PlatformTools`. On macOS, run `brew install android-platform-tools`. On Ubuntu or Debian, run `sudo apt install adb`. Google also offers a [direct download](https://developer.android.com/tools/releases/platform-tools).
2. On the phone, open **Settings → About phone** and tap **Build number** seven times. On a Galaxy it is under **Software information**. That turns on **Developer options**.
3. Open **Settings → System → Developer options** (on a Galaxy, **Settings → Developer options**) and turn on **USB debugging**.
4. Connect the phone by USB and accept the debugging prompt that appears on the phone.
5. Download the APK to the computer, open a terminal in that folder and run the command below with the file name you downloaded.

```sh
adb install -r Keep-K-1.1.2-Android-arm64.apk
```

`Success` means Keep is installed. You can turn **USB debugging** off again afterward.

## A Keep you built yourself

A registration covers one package name signed with one key. An APK you build from the source carries your own key, and a phone that checks for a verified developer treats it as unverified. ADB installs it. So does Google’s one-time setup for installing apps from unverified developers by tap, which takes a day because Google makes you wait.

1. Turn on **Developer options** as in step 2 above.
2. Open **Settings → System → Developer options** and turn on **Allow apps from unverified developers**.
3. Confirm that nobody is coaching you through it, then restart the phone and unlock it when asked.
4. Come back after 24 hours and confirm with your fingerprint, face or PIN.
5. Choose **indefinitely** if you want your later builds to install by tap. Seven days is the other choice, and updates fail once it lapses.
6. Install the APK as described under [On the phone](#on-the-phone). Android still shows a warning. Tap **Install anyway**.

You can turn **Developer options** off again once the setting is on. If the setting is missing, Google has not delivered it to your phone yet, and ADB is the route that works. [Google’s instructions](https://support.google.com/android/answer/17588095) · [Google’s developer verification FAQ](https://developer.android.com/developer-verification/guides/faq)

## What Google is changing

As of December 2026, Google’s FAQ says the checks apply to certified Android devices on Android 8 or later, that they began on September 30, 2026 for named app stores in a few countries, and that APKs downloaded directly are not checked until a worldwide rollout in 2027. Until your phone starts enforcing them, the tap install works as it always has.

Keep’s registration was accepted in December 2026, ahead of that rollout. We have not yet had a phone that enforces the check to install Keep on.
