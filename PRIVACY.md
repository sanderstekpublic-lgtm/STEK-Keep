# Privacy

Keep is built around a device-local vault. SandersTek operates no Keep account or model-inference service. You choose which providers and optional services receive data.

## Stored on your devices

Figures, conversations, diaries, memories, attachments and profile information live in the local vault. The database and its write-ahead log use SQLCipher with a key held by the platform credential store. Keep also stores provider credentials in device-local protected storage. Anyone with access to your unlocked app or exported unencrypted files may be able to read the content.

## External services

| Feature | Disclosure |
| --- | --- |
| Actor and Director | The model provider you configured receives readable instructions, selected conversation context, profile and Figure material, relevant memories and any supported attachments included in the request. |
| Soul | When you compile a Figure, the configured model provider receives the Figure’s name, sex, authored identity, voice and After Dark fields, with your profile name, pet name and optional sex. A generated opening message also sends the profile description, key knowledge, scene, reply settings and, if you share it with that Figure, your birthday’s month and day. |
| Host benchmarks | Each selected host receives a paid request with a fixed fictional writing prompt. Keep stores host timing, failures, costs and automatic blocks on this device. The hosts you pin or block yourself, and your host limits, sync encrypted to your paired devices. |
| Windows dictation | Parakeet transcribes locally. Tidy up and Fully refine send the transcript to the selected Actor for editing. No refinement keeps it local until you send it. |
| Voice samples | Keep saves up to 20 seconds in the vault. The sample travels with encrypted device sync and vault backups. Pocket TTS runs on each device. |
| Cloud speech | Google Cloud Text-to-Speech or xAI, whichever you select, receives the text to read aloud and your key for it. Local voice options are available. |
| Weather | Open-Meteo receives the place name you search for, then coordinates rounded to one decimal, about 11 km. It gets no account and no conversation. |
| Model lists and prices | Keep downloads the model list of each provider you add, with your key only if that provider asks for it. Before a benchmark on OpenRouter or NanoGPT it also asks the router’s public list for the prices of that model. |
| Speech model downloads | GitHub serves Pocket TTS and Hugging Face serves Parakeet, when you choose **Download**. Each sees your device’s address and the time. |
| Device sync | Your own Firebase project receives encrypted records and protocol metadata, including account/device identifiers, activity, encrypted object sizes and timing. |
| Update check | Off unless you ask. **Check for a new version**, or **Check when Keep opens** once you turn it on for your paired devices, downloads Keep’s public release record from GitHub. GitHub sees your device’s address and the time. Keep sends no account, installation or vault detail. |
| Ubuntu software source | Installed by the one-line Ubuntu installer. Ubuntu’s updater asks GitHub Pages for Keep’s package list whenever it looks for updates, and GitHub sees your device’s address and the time. Removing the source file stops it. |

Model and cloud-service retention depends on the provider and route you choose. A recalled diary passage tells the Actor the day it was written, and a Wandering Thought request says about how many hours have passed since your last exchange. Other dates and times stay out unless you turn on **Real date and time** for that Figure.

Last Request can contain private prompts, attachments and completed responses. Failed inference uses a limited diagnosis in place of the failed response body, which can echo input. Review the inspector before sharing screenshots or receipts.

## Backup, export and sharing

A password-encrypted `.keepvault` backup includes the contents of the vault, including private conversations, diaries, photos and your declared date of birth. Never send it or its password to share one Figure.

[Editable Figure ZIPs](docs/figure-files.md) are unencrypted. Check the card, including filled After Dark fields even when switched off, and the original photos and documents. The current conversation is included only if you request a transcript for that export.

Provider credentials are excluded from both backup and sync. **Send providers** copies your provider connections and API keys to one paired device, and only when you choose it. The copy passes through your Firebase project encrypted for that device and is deleted there once the device adds or discards it, or after 24 hours. Sync requires explicit pairing and owner approval. Removing a device prevents future epoch access but cannot erase its existing copies. The removed device’s ID stays in the signed list of devices. Android system backup is disabled by the app.

## Permissions and retention

Android uses network access, optional approximate location for weather, optional camera access for pairing and the system scheduler for sync. Permission prompts are controlled by Android. The Android APK also declares microphone access (RECORD_AUDIO) through its recording library. On Android, Keep accepts dictation from your selected keyboard, whose microphone access and data handling depend on that keyboard. On Windows, Keep uses the microphone for local dictation when you start recording. The application can use the platform's speech services and file pickers.

Local content stays until erased or removed from the vault. Erasing chat history retains pinned memories and the Figure. In a synced vault, what you delete or erase is also erased from your Firebase project at the next sync, with no marker of it left there, and from each paired device when that device syncs. Your project holds the encrypted records that exist and a short list of recent changes, not a history. Deleting a Figure also deletes its What If rooms. **Disconnect this device** removes its login from the project as soon as there is a connection. **Retire hosted vault** deletes the hosted vault. Backups, exported files and any content previously received by providers have their own retention and deletion boundaries. Clear those separately when required.

See [data protection](PROTECTION-AUDIT.md) for the exact storage and replication projections.

Keep is intended for adults aged 18 or older. The first start asks for your country and, in some countries, your state or province. Keep checks the answer on your device and neither saves nor sends it. Keep saves your declared date of birth in your vault and includes it in encrypted backups. Device sync excludes it. If you enable birthday sharing for a Figure, Keep sends the month and day to the models that use it. The year is left out.
