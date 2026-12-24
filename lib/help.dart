import 'dart:io' show Platform;
import 'package:material_ui/material_ui.dart';
import 'appearance.dart';
import 'keyboard_shortcuts.dart';
import 'search.dart';
import 'search_words.dart' show aboutTheOwner;

// This guide ships in the package so a new installation can explain model
// setup, offline recovery and credential ownership before it has an account or
// a working connection.
const _topics = {
  'Getting started': {
    'Your profile':
        'The first start asks where you live, and for your date of birth if you have not given it. Where you live is not saved or sent. Your full date of birth is included in encrypted vault backups and excluded from device sync. Open Settings → Profile to set your name and the facts you want Figures to know. Write those facts in second person, using “you” and “your”. Select a symbol beside your name to share your sex. Select it again to clear it. A nickname in Figure editor changes what that Figure calls you. In Identity, Share my birthday gives that Figure the month and day from the date you entered in this vault. Your profile stays in your vault when you export an editable Figure.',
    'Search and room layout':
        'Use Search Keep or Ctrl+K to find settings, commands and Figures. Type a name or what you want to do, such as dark mode or clear chat. Use the arrow keys and press Enter. The best match comes first. “My” means you: my name finds Your profile, Figure name the Figure’s. Keep corrects one typing mistake in a word and says so. The search here and in Settings works the same way. The label under a command tells you whether it changes the current Figure or a default. Ctrl+/ opens keyboard shortcuts from the room.\n\nUse the sidebar or phone drawer for Figures, Memory, Diary and history. Each Figure’s portrait is there: select one to return to its last room. Right-click or hold a portrait to pin it and to move a pinned one; with a mouse you can also drag a pinned portrait. With a keyboard, move the focus to a portrait and press the menu key or Shift+F10 for the same menu. Pinned portraits stay in your order and the rest follow by name. Create and import a Figure from Figures. Tap the Figure name to edit.\n\nThe + under your draft opens attachments, Director mode, narrator asides, After Dark and What If. The three dots at the top right open what belongs to the whole chat: Go to a date, Favorites, Scene & narration, Actor model, Read replies aloud, Suggest a memory and Reflect now. Those two requests go to the Director’s provider and may cost money. Actor model, under the three dots, changes the model. Hover or press and hold to see the full model ID.\n\nOn an upright phone, Compact, Balanced and Large scale the same picture above the chat. Tall photos start with a square from the top. A saved crop keeps its shape at every size. The keyboard tucks the portrait away while you write. On wide layouts, Auto puts 16:9 and wider portraits or crops in a banner when there is room. Narrower portraits sit beside the conversation. Settings → Appearance → Portrait placement lets you override Auto with Top or Side. Fit entire top portrait shows the complete image in the banner. On a phone, drag the small handle at the bottom of the portrait to resize it. On desktop, drag the divider or tap it for sizes. Settings can bring back a hidden portrait. Portrait size, placement and fit stay on each device, so your phone and computer can differ.',
    'Windows startup, taskbar and window size':
        'Open Settings → System → Run Keep at startup to launch Keep when you sign in. Pin Keep from Start or its taskbar button. The pin opens the current installed version after updates. Resize and close Keep to remember its size and position. Keep restores the same share of the monitor’s usable width and height. A maximized window reopens maximized. If you disconnect that monitor, Keep uses the primary monitor.',
    'Appearance and message actions':
        'Open Settings → Appearance. Background starts on Midnight, near-black with a soft glow of your color scheme at the edges. Glow makes that light fainter or brighter. Choose Solid for flat near-black. Color scheme changes your message bubbles, the accent and that glow. Choose Keep (purple), Fuji, Robot, Electric Sheep or Voldemort. These choices apply across paired devices.\n\nText size makes all text in Keep smaller or larger, on top of the size set in your system. The line under the slider shows the size while you drag, and Keep changes when you let go. Each device keeps its own.\n\nHold a message on a phone, or right-click it on a computer, for actions such as Copy, Revise or Regenerate. With a keyboard, press Tab to reach the messages, use the arrow keys to choose one and press the Menu key or Shift+F10. The arrow at the bottom right returns to the newest message, and so does End.',
    'Go to a date':
        'Choose Go to a date from the three dots, or select a day above the messages. The calendar offers the days on which this chat has messages. Keep opens the chat at the first message of the day you choose. It searches the branch you have open. Other branches are in Conversation history.',
    'Favorites':
        'Open a message’s actions and choose Add to favorites. A star marks it in the chat. Favorites, under the three dots, lists everything you marked in that Figure’s chats. Select one to go back to it, also on another branch. Favorites sync to your paired devices and are in your vault backup. Deleting a message or erasing the history removes its mark.',
    'Portraits and the album':
        'Use Add portrait under Portrait & album when you create or edit a Figure. Save adds the image to the Album and uses it as the portrait. Choose Crop portrait after selecting a photo, or open the room portrait and tap Crop portrait. Drag the image to position it. Zoom with the mouse wheel on desktop or pinch on mobile. The image fills the crop frame at every zoom level. Each photo can have one crop for Desktop, Mobile portrait and Mobile landscape. Mobile portrait starts with a square at the top of a tall photo. Pick Tall, Medium or Square to change the frame on Desktop or Mobile portrait. On Desktop, Original keeps the photo’s own shape. Reset restores automatic framing for that view. Keep retains the original image and syncs saved crop coordinates with the encrypted vault. Use the Album to add more photos or select a different portrait.',
  },
  'Figures': {
    'Opening and editing Figures':
        'Each Figure has one card. Choose the name or portrait to resume its last room on this device. The gallery pencil edits the original Figure. Phones and narrow windows show one Figure per row. Wider windows show the full photos side by side, with as many as fit in each row. Use the pencil to edit a Figure. Save or Cancel returns you to the gallery without switching chats.\n\nKeep remembers the last Figure or What If chat you visited on this device, separately for each vault. If that chat is deleted, you return to the most recent one that still exists. A restored vault starts with its latest conversation until you visit a chat yourself.',
    'First message':
        'When creating or importing a Figure, choose Write it myself or Draft with Soul Engine. Switch between drafts to compare them. Write as the Figure, using double quotes for speech and single asterisks for actions. Draft with Soul Engine sends the Figure, your profile, the scene, the response directive and any shared birthday month and day to the Soul provider. Review up to 750 characters, then choose Start conversation to save the selected text. If saving fails, leave the editor open and try Start conversation again. This does not ask Soul to write again. Back discards the drafts.\n\nIn an empty room, choose Write first message as Figure or type in the composer to speak first yourself. Erase history keeps the opening reply. Use Edit reply to change it, which starts a new branch. The editable card omits the first message.',
    'Figure identity':
        'Prompt colors distinguish completed cues such as [quiet], {{variables}}, asides and emphasis as you write. Start with a name. The text you save in Figure editor is the identity used for replies, daily reflection and new What If rooms. Identity holds Story, Personality, Appearance, Narration style, Response directive, Key knowledge and After Dark. Use the symbol beside the name to set or clear sex. Describe the voice in Personality. Scene & world holds current circumstances and triggered lore. Prompt shows the exact Figure portion of the next request using your current edits. Your profile is shared across Figures. A Figure’s knowledge, relationships, scene and writing voices belong to that Figure.\n\nEnter lore as keywords separated by commas, a vertical bar and a passage. A keyword also matches inside a longer word, so ring matches bring. For a regex use regex:pattern | passage. To match a whole word only, use regex:\\bring\\b | passage. Try it in the editor. The current message participates immediately, including when you revise a turn or retake a reply.\n\nChoose Figures → Import Figure to open an editable Keep export in this vault. Review the Identity text and the included files, then choose Import and open. A name collision offers a separate copy.\n\nFigure editor → Conversation → Export editable Figure saves a ZIP holding Keep Figure.yaml, a text card you can read and edit in any text editor, with its pictures, documents and provider and model selection. Album files keep their file type, such as photos/0.png. Conversation-derived records stay in encrypted backups. Each export asks whether to include the current conversation as a readable transcript. Leave it off to omit the transcript. The ZIP is unencrypted. Check the card, including any filled After Dark fields even when After Dark is off, and the original photos and documents before sharing. If the export is too large, try smaller files. Never send a vault backup or its password to share one Figure. Turn it on to add a private, readable transcript. The transcript does not restore the conversation. It is the file Conversation transcript.txt in the ZIP: what you and the Figure wrote in the chat that is open, readable by anyone who has the ZIP. Other branches, attachments, reply directions, exchanges left out of future replies, memories and the diary are not in it. Import Figure never reads that file, and Keep RC 1.0.13 and earlier will not import a ZIP that holds it until the file is deleted from the ZIP. Import Figure also opens exports made before the YAML card.\n\nTo delete a Figure, choose Figure editor → Conversation → Delete Figure. This also deletes its What If rooms, here and on every paired device. Erase history, in the same place, keeps the Figure, its opening message and pinned memories.',
    'Memory, recollection and diaries':
        'New memories you write start pinned. System-written memories start unpinned. The Director chooses Weekly for short-lived circumstances, Season for an ongoing chapter such as grief or recovery, and Lifetime for enduring facts and relationships. Memories never expire. When matches tie, older Weekly and Season memories lose priority after 7 and 90 days respectively. Lifetime, pins and explicit triggers keep their priority.\n\nNo date means Keep does not know when it happened. The memory can still match and receives no age penalty. Open it to set or clear the date. Learned shows when the last supporting message was written. Use the pin in the upper-right of a memory card to change it without changing its horizon.\n\nErase history keeps pinned memories, removes their old transcript links and clears unpinned memories. Deleting a memory removes it permanently, even when it was pinned.\n\nRecollection compresses older exchanges for the model while the transcript stays readable. Keep writes it in the background after a reply. If you send while it is being written and your account has no free request, Keep sets it aside so your reply goes first, then writes it after a later reply. If writing it fails, Keep waits more replies before each new attempt.\n\nIn Memory & diary, keep facts, impressions, promises and corrections distinct. Search ignores case and accents. Promise and correction searches also include linked original wording. Set a retrieval regex to control when an unpinned memory matches. Pins remain eligible across turns on the same eligible branch. Close a chapter to move its memories to Lifetime. Retire a memory to keep it in the library but stop using it in replies. The Actor can recall dated diary impressions even with proactive memories off. Only passages eligible on this branch compete for context. Last Request lists what the Actor received.',
    'What If':
        'Choose + → Create What If or search for Create What If. Once a Figure has a What If, the + menu shows What If instead, with Create What If inside it. Enter a scene premise. Leave the room name blank for What If, What If 2 and so on. Each room starts with a snapshot of the current Figure and model. After Dark, birthday sharing and Real date and time start off, and the room uses the Figure’s own fields, not a compiled Figure. Creating one from another What If puts them side by side under the same Figure.\n\nChoose + → What If to switch between Main and this Figure’s What Ifs. A checkmark marks the open room. Search Keep (Ctrl+K) lists the same rooms first. Search by Figure or room name to jump to another conversation. A teal split icon, Send button and outline identify a What If. Director mode keeps the gold outline. Hover or hold the room heading to read a long name.\n\nIn a What If, choose + → What If → Rename What If, search for it, or edit the name in Identity. Clear the room name to use an automatic name. A room cannot be named “What if · ” followed by its Figure’s name, the form older versions of Keep used, because Keep would replace that name. For the same reason Keep refuses to rename a Figure when the new name would make one of its rooms read that way; rename the What If first. Delete What If, in the same menu, removes the current scenario permanently. The original Figure and its other rooms stay. Its events, memories, and selected branch belong to that room. Choose + → Director mode to guide successive turns from outside the scene. Turn it off to write as your character. With the cursor in your What If draft, Shift+Tab switches modes and keeps your text in place. The premise and events decide who is present. You can direct a scene while your character is there or while the Figure is alone. Each What If remembers its composer mode on every paired device. Keep reopens the last Figure or What If chat you visited in this vault.',
  },
  'Conversation': {
    'Sending and changing a turn':
        'Shift+X inserts one asterisk at the cursor. Shift+Tab switches the draft between writing as your character and directing the scene. Each chat remembers your choice on every paired device. With a keyboard, Ctrl+Enter sends from your draft. On Windows, Enter also sends. Shift+Enter adds a line. On a touch keyboard, use the send button.\n\nA box that asks for one thing, such as Regenerate, Revise, Edit reply or a What If premise, opens with the cursor in its field, and the same keys send it. Once you have changed its text, Esc, a click outside the box or Back asks Discard your changes? first; Cancel closes it at once. Your profile, the memory editor and a cloud voice’s settings ask the same before closing when you have changed them. Messages that arrive while you type in Regenerate, Revise or Edit reply stay in the chat, and the box works from the chat as it is then. If it cannot, the box stays open with your text and the reason.\n\nA reply starts typing as soon as its first text arrives and keeps to the pace the provider sends it. If a reply grows too tall, the room stops following so you can start at the opening and scroll down when ready. Standalone narration has a left rule. When a reply leaves an asterisk without its partner, the narration runs to the end of that line, or back to its start when the opening one is missing. Spoken dialogue appears without its surrounding quotation marks, and words a reply quotes inside its narration read as speech. Last Request keeps the provider’s text.\n\nPut a direction in double parentheses to attach it to the current question for one reply. To correct an invented event, choose Regenerate and describe what actually happened. The pending reply takes the old reply’s place while it arrives. If the attempt fails, the saved conversation returns. Edit reply lets you supply the exact correction. Both start a new branch at that reply, and Revise does the same from one of your own messages. On an earlier message, the box says how many later messages will leave the chat before you save. They are not deleted. Conversation history marks the row where each other branch ends, and choosing that row brings its whole chat back.\n\nWhile a reply is on its way, the send button becomes Stop. Esc does the same with a keyboard. Stop ends the request and discards the partial reply. Your message stays in the chat, so you can change the Actor model and choose Retry, or Unsay it. Stopping a regeneration leaves the saved reply in place. Unsay withdraws an unanswered turn into the composer. Select a reply to regenerate, edit it or leave it out of future requests. Conversation history reopens an earlier path.',
    'Reply language and phrase rules':
        'Settings → Conversation → Reply language applies to every Figure. Choose Automatic to leave the language to the conversation. Figure editor → Reply rules applies to that Figure. Throat-clearing removes selected lead-ins from new replies. Presets leave a phrase alone when it appears in your message or the conversation context sent to the Actor, so a quotation can survive. Custom rules still apply. Questions, “Now listen” and “Listen carefully” are optional. Manufactured gravitas and Body language are off by default. Expand a group to select phrases. The pencil moves a phrase into Custom rules for editing. Save to use the cleaned wording in the conversation and future requests. Earlier messages and authored openings stay unchanged. In every new reply Keep also corrects asterisks and quotation marks the model dropped or misplaced, so the next request shows it the corrected text. Last Request keeps what the model sent. Write one rule per line, such as very cold / freezing, icy. Put the word, phrase or regex before the slash. Separate your replacement choices with commas. Keep shuffles the choices before using them again. Leave the slash last to remove the matched text, as in literally /. If a pattern contains a slash or a replacement contains a comma, put double quotes around that pattern or replacement. Inside quotes, write a literal double quote twice. Patterns ignore capitalization and match next to punctuation. Use \\b at the edges for whole words. Character classes, alternatives and exact repeats are supported. Each alternative can match up to 55 characters, with up to 64 alternatives. Keep holds a short tail of incoming text to finish checking phrases, so a reply with rules can start typing a little later. The edited prose goes into chat, speech and history. Last Request keeps the provider’s original text. Update both paired apps before using reply language or rules in a synced vault.',
    'Documents and images':
        'When your Actor accepts images, choose + → Attach a picture in the composer. Send the picture by itself or with a message. Keep tells the Figure you are showing them the picture and includes its pixels. Choose + → Attach a document for UTF-8 text or Markdown up to 128 KiB per file. One turn holds four documents and one picture. Text and Markdown stay with their message in the active conversation and are available to recollection when older exchanges are condensed. Keep redraws the picture before sending it. A compatible model receives the picture directly. Pick an image-capable model to send a picture. Keep turns on Model accepts images by itself when the provider’s model list says the model takes them. When the list does not say, or for a manual model, turn it on yourself in the model’s settings. Last Request shows the actual destination and payload.',
    'After Dark':
        'Figure editor → Identity → After Dark changes how the Figure takes the lead in intimate scenes. Describe individual tastes in Personality. Earlier Figures retain any separate preferences they already have. Turn the switch off to return to the ordinary prompt.',
    'Soul Engine':
        'Set the default in Settings → Models & providers → Default Soul model. Figure editor → Soul Engine shows the effective model, where it comes from, and the Actor size. Tap the model to override it or return to the default. With a Soul model selected, Save prepares a compact first-person sheet before you choose the opening.\n\nWrite the source in any mix of perspectives. Names and third person help clarify roles. Story and Personality share 2,500 characters. Appearance allows 750. Below Appearance, choose how the Figure compares with you in height or attractiveness. Both default to Off. Each choice goes into the next reply and opening draft without recompiling. These settings travel with the Figure in sync, backups and editable exports. Narration style allows 1,000 characters for movement, sensory detail and pacing between spoken lines. Soul Engine gives it a separate How I narrate section when filled in. Without a compiled Figure the Actor reads it directly. Key knowledge (1,000) and Response directive (250) change immediately.\n\nRevision direction guides the voice of the entire manuscript. Save stores the direction and any manual edits. Save & revise sends the manuscript on screen, including manual edits, together with the current source notes to the Soul model. Save & recompile uses the notes and direction alone and asks before replacing manual edits. Both actions incorporate changes to Story, Personality, Appearance and Narration style and replace the manuscript for the current mode on success. To use the original fields, choose Remove compiled Figure, then Save. You can undo removal until you save.\n\nKeep holds one compiled Figure with After Dark on and one with it off. Choose Light when the Actor is a small local model. A compile is one request to the Soul model’s provider and a full Figure can take a few minutes. Give the Soul model a large output budget. Last Request shows the request and the answer.',
    'Wandering Thoughts':
        'Turn on Prepare wandering thoughts in Settings → Automation to let Keep use the Actor automatically. It applies to every paired device. When the room is open, a thought can be prepared after 1, 3, 6, 10, 15 and 21 hours since the last reply. Opening the room later picks up the latest eligible time, up to a day after the last reply. Quiet hours follow local time. Set both times alike to allow thoughts at any hour. Tap the small bubble by the portrait to read. Tap outside it or use × to close it. Reopening shows the same words until a newer thought is ready. The bubble is hidden during quiet hours and once a day has passed since the last reply. The bookmark saves the thought to Memory as a Figure interpretation. Pin it there to keep it through an erase.',
    'Voice and dictation':
        'Open Figure editor → Speech & audio → Speech voice for the current Figure. Pick a system voice, xAI or Google Cloud, or choose a WAV of one speaker. Use Preview voice to listen. For a new sample, use Preview sample, then Use sample to save it. Keep takes the first 20 seconds. Use sample selects that voice on paired devices too. A Figure’s voice applies across paired devices. A system voice another device does not have is read there with the automatic one. Install Pocket TTS once on each device. Local speed and Read new replies aloud sync across the vault. When two devices had different settings before RC 2.1.3, Keep asks once which device’s settings stay. Ubuntu supports samples and cloud voices. Local speed applies to system voices and samples. Set cloud speed with the voice. Turn on Read new replies aloud to hear new replies in the open room. For one message, choose Read aloud. Stop playback appears beside the draft while Keep is speaking. Esc stops a reply first, then playback.',
    'Dictation on Windows':
        'Press the microphone to start and press it again to finish. To jump to the controls, press Ctrl+K and search for dictation. Your words go into the draft. You decide when to send. Under Settings → Dictation, choose a microphone and refinement. No refinement keeps the transcript. Tidy up corrects grammar and punctuation. Fully refine makes the wording clearer and shorter. Both edits send just the transcript and editing instructions to the Figure’s Actor. If the edit fails, you get the original words. On Android, use your keyboard’s microphone.',
    'Local speech models':
        'For speech, open Speech voice → Pocket TTS and choose Download or Choose package. For dictation on Windows, open Settings → Dictation → Parakeet and choose Download or Choose folder. Use the original Pocket TTS .tar.bz2 archive or the Parakeet folder containing tokens.txt, encoder.int8.onnx, decoder.int8.onnx and joiner.int8.onnx. Keep checks the files before installing them. Removing a model leaves your saved samples and original files alone.',
    'Weather':
        'In Figure editor → Conversation → Weather choose the town and units for the open Figure. On Android, choose Use approximate location to take a rounded position from the phone. The forecast provider receives rounded coordinates. Current temperature and conditions can reach the Actor.',
    'Date and time':
        'A Figure is told nothing about the real date or time unless you turn on Real date and time in Figure editor → Scene & world. It is off for every Figure until you do. With it on, Keep marks your messages with the date and time you sent them, like a chat log: the oldest message the Actor still reads, and after that a message sent in a later half hour than your one before it. The mark uses this device’s clock and time zone. It is sent to the Actor’s provider with the conversation, and Last Request shows it. Most replies are written without a new mark, so the Figure can be up to half an hour behind. A reply to a freshly marked message is the one most likely to remark on the hour. What If rooms never get the real date or time.',
  },
  'Models & data': {
    'Models, providers and charges':
        'In Settings → Models & providers, choose the Actor for replies and a Director for reflection. Each has its own provider, model, context, output budget and supported generation controls. Figure editor → Models sets overrides for one Figure. Use Apply to draft and then Save, or Use default to return to the shared model.\n\nIn Providers choose Export Provider Template. Ask a web-enabled AI to fill it out for your service, then Import Provider Configuration. Check where the API key will be sent, enter it and select your account limits.\n\nKeep cannot tell which service writes adult fiction without refusing, so you say. Turn on Permissive for a provider you know is permissive. Keep shows that note where you choose a model. On a router, a service that passes your request on to other companies, the switch is Permissive hosts only: choose the serving hosts you trust, and Keep sends requests only to those hosts and lists only the models they serve. The hosts offered come from the provider file, which lists the zero-retention hosts each model may use. The file can mark hosts its author found permissive. Keep lists those first and selects them when you first turn the switch on, and you keep the ones that write for you. Keep sends to one eligible host at a time. NanoGPT bills explicit host selection as pay-as-you-go and may not confirm which host answered. Refreshing a catalog cannot add hosts to the reviewed list. Import a newer router file to change that list.\n\nOpen Browse models to search across accounts by model, category, provider or serving host. Group by Model family, Creator or Host. Family uses the model name and available fine-tune information. Creator uses the ID prefix or the catalog owner if there is no prefix. Host shows eligible companies. Changing groups never pins a host. Expand a model to compare accounts. Filter by reported availability, capabilities, eligible host, context, output price or measured speed. List prices are USD per million tokens where mapped. Popular uses reported 48-hour token counts. Shortlist uses the current role and account.\n\nServing hosts lets you pin a single host or block a company for this model, this account or everywhere in this vault. These choices apply immediately to every role and sync to your paired devices. A blocked pin stops the request until you change it. Previously assigned connections are shown for reassignment until you choose a replacement.\n\nAPI keys and provider connections stay on each device. On a phone, localhost refers to the phone.',
    'Understanding sync status':
        'The last successful exchange tells you when this device matched the hosted vault. Another device may still be offline. Open Keep there and check the latest writing before retiring a device. If an exchange fails, check the diagnostic in Device sync. Local changes stay saved.',
    'Vault and sync':
        'Vault saves a password-protected backup. Enter a password of at least eight characters, then enter it again to confirm; Keep rejects common or trivially guessable choices. Restoring opens a separate local vault and accepts the backup’s original password, whatever its strength. Keep switches vaults only while no Figure or profile editor is open, so save or close it first. If Keep stops during a restore, the next start removes the unfinished vault. If your vault cannot open when Keep starts, the start screen says why and offers Try again, each other vault on this device, and Open backup in a separate vault with the backup’s password. Nothing opens until you choose. You can move a backup between Windows, Android and Ubuntu.\n\nIn Device sync, enter your Firebase project and choose Save project. Keep signs in to it and reads the database the way pairing will, and says which console step is missing if one is. Then create a synced vault. Save the offline recovery code privately with the project settings. Choose Show pairing QR on a paired device and Scan pairing QR on a new Android device. On any device you can instead open a QR image or paste an invitation. Choose Request access, compare the fingerprint on both devices, then approve the matching device. On the new device check approval and confirm the merge. Where both have the same item, the vault’s version is kept. Items only the new device has are added to the vault. If the device was paired with this vault before, what has been deleted from the vault since is deleted there too. Paired devices then exchange changes without being asked. On Windows and Ubuntu that goes on for as long as Keep is running, with its window minimized too. On Android it happens while Keep is open and now and then in the background. Only the open vault syncs. Another paired vault on the device syncs when you open it.\n\nAn invitation expires after about 14 minutes. Removing a device rotates the key for future changes. The removed device keeps what it already downloaded, and its ID stays in the signed list of devices. Disconnect this device sends the last changes, keeps the vault here and stops syncing. Without a connection Keep goes on trying until your project has all of it, deletions included. Retire hosted vault deletes the hosted vault for every device, and Keep repeats that until your project no longer holds it, also when you open another vault or delete this one from the device. If the Firebase project itself is gone, choose Stop trying in Device sync. Each device keeps its local contents. Recovery makes the recovering device the only member and issues a replacement offline code.\n\nWhat you delete or erase leaves your project at the next sync. The encrypted record is removed, and no note that it existed stays there. Each paired device drops it when it next syncs. While one device writes a Figure’s diary or memories, a note in the project tells the others so. It is deleted when the work ends, and ten minutes is its limit. If Device sync says the database rules need an update, replace them with Keep’s rules file in the Firebase console, because older rules refuse some deletions. Your project holds what exists now and a short list of recent changes, not a history. Keep all paired devices on the same version. Replace synced vault with this device makes your project hold this device’s vault and nothing else. What was deleted on another device stays deleted.',
    'Providers on a new device':
        'A provider’s connection and API key are saved on the device where you entered them, and sync does not carry them. To give a paired device the providers you already set up, open Device sync on the device that has them and choose Send providers beside the other device. Its ID is the one Device sync shows as This device on the receiving device. Keep seals your providers and their API keys so that only that device can open them, and leaves them in your sync project. On the receiving device, open Device sync and choose Add to this device, or Discard. A provider that device already has keeps its own settings and key. Either choice removes the copy you reviewed. A newer delivery stays available. A copy nobody collects ends after 24 hours. Removing a device removes a copy it has not collected.',
    'Updates':
        'Settings → System shows the version you are running. Check for a new version asks GitHub which Keep release is current and, when there is a newer one, shows the line to paste on Windows or Ubuntu, or opens the download on Android. Check when Keep opens does the same each time Keep starts and is off until you turn it on. The check sends no vault content or account credentials. GitHub sees an address and a time, as with any download. On Ubuntu, a Keep installed with its one-line installer is also updated by Ubuntu with the rest of the system, whatever this switch says.',
    'Remove Keep':
        'To keep your conversations, save a backup in Vault first and store it outside Keep’s folders. If this device is paired, choose Disconnect this device in Device sync, then Remove on one of your other devices.\n\nWindows: turn off Run Keep at startup, unpin Keep from the taskbar and close it. Right-click Keep in Start, choose Open file location and delete the Keep shortcut. Then delete the folder %LOCALAPPDATA%\\Programs\\SandersTek\\Keep. Your vaults, provider keys and speech models stay in %APPDATA%\\com.sanderstek\\keep_reconstruction until you delete that folder. The window’s size and position are in the registry, under HKEY_CURRENT_USER\\Software\\SandersTek\\Keep.\n\nUbuntu: run sudo apt remove sanderstek-keep. Your vaults stay in ~/.local/share/com.sanderstek.keep until you delete that folder, and their keys stay in your login keyring. This line removes Keep’s update source too:\nsudo rm /etc/apt/sources.list.d/sanderstek-keep.sources /usr/share/keyrings/sanderstek-keep.gpg\n\nAndroid: uninstalling Keep deletes its vaults and keys.',
    'Enthusiast stats':
        'Settings → Diagnostics → Enthusiast stats measures completed conversation replies on this device, including regenerated replies. Each provider’s speed divides all readable reply tokens by all elapsed time for its completed replies, including preparation, queueing, first-token latency, mid-reply pauses and saving. A slow reply counts for every second you waited. Keep uses the provider’s separate text count when available for the delivered prose. An ≈ marks a rate that includes estimates from the final reply text. A block holds 30 replies and restarts at reply 31. Lifetime starts with the new measurement history on this device. Other model operations, failures and cancellations appear in the request totals. Each field has a copy button.\n\nFirst readable text marks when Keep could show dialogue. Longest text gap is the longest wait between two pieces of reply text. An em dash means the measurement was unavailable. Open a model for host measurements. The median is the midpoint and P95 shows the wait near the slowest five percent. Cost per success divides reported charges, including billed failures, by successful replies. Partial means some charges are unknown.\n\nBalanced allows 10 seconds to first text and expects 35 readable tokens per second and 1,500 effective tokens per minute. Host timing starts at dispatch and ends with the last byte. Stream pace needs 50 tokens. Effective speed includes the initial wait and uses up to five substantial replies, at least three and 500 tokens. A slow stream, slow current and rolling speed, or late text costs one point. More than twice the wait, a broken reply or an unavailable route costs two. A timeout, or over a minute without text, costs three. If your own wait limit is longer than a minute, that limit counts instead. Only the largest applies. Generic gateway errors, cancellations, invalid requests and local connection failures earn no points.\n\nRequested means the service did not confirm which host ran the request. Reported name (unrecognized) in Last Request, or Reported name · not the requested host in the chat, means the service named a host that matches none Keep asked for. It is shown and never scored or blocked. Not sent in the chat means the request ended before it left Keep.\n\nOne point lowers priority. Two, three and four pause routing for 15 minutes, one hour and six hours. Five points in 20 scored attempts within 30 days blocks this model and host for 24 hours by default. Set a lower ceiling, change the duration or unblock to reset the window. Availability failures on three models within a day pause the host across this account for one hour. Automatic routing favors recent successful, responsive hosts. Retry with a named host applies only to that turn. Keep never retries automatically.\n\nBenchmark hosts sends a paid fictional prompt once per selected host after you press Start. A host that fails shows its own failure and the rest still run. Only Stop ends the run. Measurements can guide routing for hosts with little history. They never add points or lift blocks.',
    'Last Request':
        'The receipt button opens the latest operation. Prompt shows the assembled request. When a request ended before it left Keep, it is titled Prepared request · not sent, and Trace shows Prepared dispatch · not sent. Reply shows completed prose and its raw response, which can include reasoning and private appendices. Trace shows routing, timing, usage, edits and which ranked memories fit the request. A model can overlook a fact it received. Open Request history for other operations. Choose Evidence options → Clear session evidence to remove the records.',
    'When a request fails':
        'Keep shows what it could establish and how to recover. Expand Technical details for available status, field and error codes. If a reasoning level is rejected, open Actor settings to review the choice. Keep does not switch models or lower reasoning for you. A stopped or interrupted request may already have incurred charges. Review it before retrying.',
  },
  'Memory & diary': {
    'Reflect now and automatic writing':
        'Choose a Director model, then open Diary to reflect manually. Under Automatic daily reflection, Away-time diary and Proactive memories start off. Enable either or both to assign this device. Keep prefers your quiet hours and can catch up when next idle. The Director starts with the oldest outstanding exchange and stops at the context limit. If the host refuses a reflection as too long, the next one fits fewer exchanges. A diary and memory due together share a call. Coverage shows what each output has examined. A failed or cancelled call leaves the exchanges outstanding. A valid empty memory list completes the examined exchanges. Increase the Director context or reduce its output budget if the first exchange cannot fit.',
  },
};

// What people ask, for the article that answers it (search_words.dart).
const _asked = {
  'Keyboard shortcuts': 'hotkeys|keys|key bindings|keyboard bindings|Ctrl+/',
  'Your profile':
      'my profile|name|my name|user name|rename myself|birthday|my birthday|age|sex|gender|personal info|about me|nickname',
  'Search and room layout':
      'search|find|layout|sidebar|navigation|pin figure|omni menu|three dots|portrait size|avatar size|hide portrait',
  'Windows startup, taskbar and window size':
      'autostart|launch at login|start with Windows|pin to taskbar|window position',
  'Appearance and message actions':
      'dark mode|light mode|night mode|night theme|theme|colors|background|text size|font|font size|bigger text|copy message|glow',
  'Go to a date': 'calendar|find a day|jump to date|search messages',
  'Favorites': 'starred|starred messages|bookmarks|saved messages',
  'Portraits and the album':
      'avatar|change avatar|profile picture|picture|change picture|photo|photos|gallery|crop|pfp',
  'Opening and editing Figures':
      'edit character|characters|switch figure|new chat|new character|create figure',
  'First message': 'greeting|opening message|start a conversation',
  'Figure identity':
      'personality|character description|lorebook|world info|lore|system prompt|delete figure|delete character|erase history|delete chat|clear chat|clear history|delete messages|wipe conversation|start over',
  'Memory, recollection and diaries':
      'memories|remember|forget|forgetting|delete memory|journal|summary|summarize',
  'What If':
      'branch|branch chat|alternate timeline|scenario|fork|alternate universe|group',
  'Sending and changing a turn':
      'reroll|retry|swipe|undo|edit message|revise|regenerate|edit reply|delete last message|director mode|out of character',
  'Reply language and phrase rules':
      'translate|language|banned phrases|repetition|repeating|cliches|stop saying',
  'Documents and images':
      'attachments|attach|upload|send picture|send photo|send file|send pdf|vision',
  'After Dark': 'nsfw|adult|explicit|uncensored|intimate|sex scenes',
  'Soul Engine': 'compile|recompile|character sheet',
  'Wandering Thoughts':
      'quiet hours|automatic messages|messages while away|thought bubble|do not disturb|proactive',
  'Voice and dictation':
      'read aloud|text to speech|TTS|speech|speak replies|clone voice|voice cloning|audio|voice speed',
  'Dictation on Windows':
      'mic|microphone|voice typing|speech to text|STT|dictate|transcription',
  'Local speech models': 'offline voice|download voice|Parakeet|Pocket TTS',
  'Weather': 'forecast|city|location|celsius|fahrenheit',
  'Date and time': 'clock|current time|time awareness',
  'Models, providers and charges':
      'API key|price|pricing|cost|billing|change model|temperature|context|tokens|reasoning|OpenRouter|NanoGPT|Arli|local model|serving hosts',
  'Understanding sync status': 'sync failed|not syncing|last sync',
  'Vault and sync':
      'backup|back up|restore|pair devices|pairing|QR|QR code|Firebase|recovery code|password|encryption|move to new phone|new phone|unpair',
  'Providers on a new device': 'copy API key|send providers|share API key',
  'Updates': 'new version|upgrade|version|release',
  'Remove Keep': 'uninstall|remove app|delete app|delete Keep',
  'Enthusiast stats':
      'statistics|usage|speed|slow replies|tokens per second|benchmark|blocked hosts|host reliability',
  'Last Request':
      'request log|logs|debug|what was sent|prompt|trace|raw response|evidence',
  'When a request fails':
      'error|errors|failed|not working|no reply|not replying|won’t reply|troubleshooting|rate limit',
  'Reflect now and automatic writing':
      'write diary|automatic diary|automatic memory|suggest a memory',
  figureWritingTitle:
      'writing tips|character tips|how to write a character|examples|make a good character',
};

typedef _Article = ({
  String group,
  String title,
  String body,
  String? id,
  void Function(BuildContext) open,
});

// The guide does not change while Keep runs, so its words are read once.
final _articles = <Findable<_Article>>[
  for (final (:group, :title, :body, :id, :open) in _pages())
    Findable(
      (group: group, title: title, body: body, id: id, open: open),
      name: title,
      also: _asked[title] ?? '',
      path: group,
      body: body,
      mine: aboutTheOwner.contains(title),
    ),
];

@visibleForTesting
List<String> articlesFor(String query) => [
  for (final hit in searchFor(_articles, query).found) hit.item.title,
];

Iterable<_Article> _pages() sync* {
  yield (
    group: 'Getting started',
    title: 'Keyboard shortcuts',
    body: 'Press Ctrl+/ in a chat to open this list.',
    id: 'keep.help.shortcuts',
    open: (context) => openPage<void>(
      context,
      const KeyboardShortcutsPage(),
      name: 'keyboard-shortcuts',
    ),
  );
  for (final group in _topics.entries) {
    if (group.key == 'Figures') {
      yield (
        group: group.key,
        title: figureWritingTitle,
        body: [
          _writingIntro,
          for (final (title, tip, before, after) in _writingTips) ...[
            title,
            tip,
            before,
            after,
          ],
          _writingCheck,
        ].join(' '),
        id: 'keep.help.figure-writing',
        open: openFigureWritingGuide,
      );
    }
    for (final a in group.value.entries) {
      yield (
        group: group.key,
        title: a.key,
        body: a.value,
        id: null,
        open: (context) => openPage<void>(
          context,
          ReadingPage(
            appBar: PageBar(title: Text(group.key)),
            body: ListView(
              padding: const EdgeInsets.all(24),
              children: [
                Semantics(
                  header: true,
                  child: Text(a.key, style: heading.copyWith(fontSize: 28)),
                ),
                const SizedBox(height: 16),
                SelectableText(a.value, style: reading),
              ],
            ),
          ),
          name: 'help.article',
        ),
      );
    }
  }
}

const figureWritingTitle = 'Writing a compelling Figure';
const _writingIntro =
    'Start with what feels ordinary to this person. In small Keep trials, a memory often brought a habit to life, while a few plain words worked well for a preference. Try these edits and see what sounds right for your Figure. Different models can read the same words differently.';

const _writingTips = [
  (
    'Give a habit a past',
    'In Story, a small experience can explain several traits. Pick a moment that still shapes a choice today.',
    'Nell is generous, practical and loyal.',
    'When Nell broke her wrist, the neighbors took turns cooking. She still returns a borrowed dish full.',
  ),
  (
    'Say what they enjoy',
    'In Personality, simple tastes can stand on their own. Include dislikes too.',
    'Nell values opportunities for meaningful recreation.',
    'Nell loves loud bass, hot baths and a game of cards. She hates sitting through the rules.',
  ),
  (
    'Separate a desire from a promise',
    'Name the people involved. A commitment becomes interesting when keeping it costs something.',
    'Nell is reliable.',
    'Nell misses working nights. She promised Sam they’d have supper together on Fridays.',
  ),
  (
    'Show what feels normal',
    'A place or era gives a starting point. Show one custom the Figure expects other people to understand.',
    'Nell grew up in a fishing village.',
    'Back home, whoever landed the first catch fed the widows. Nell still wonders who does that here.',
  ),
  (
    'Let the words carry the voice',
    'Third person works well for the notes. You can still hear the Figure’s humor in the words you choose.',
    'Nell is blunt and has a dry sense of humor.',
    'Nell calls a leaking boat a long swim with somewhere to put your coat.',
  ),
  (
    'Give a habit room to vary',
    'A memorable line can turn into a refrain. If it keeps coming back, keep the impulse and drop the script.',
    'Whenever Sam looks worried, Nell says “Put the kettle on.”',
    'When Sam looks worried, Nell finds something useful to do with her hands.',
  ),
  (
    'Leave the next choice open',
    'Two competing wants give the Figure something to decide when the moment comes.',
    'Nell always turns down a night out.',
    'Nell likes early mornings. She also hates finding out she missed a good story.',
  ),
  (
    'Let shared history grow',
    'Use Story to establish how you know each other. Put what is happening now in Scene. Leave a little for the two of you to discover in conversation.',
    'Nell and Sam become best friends and open a shop together.',
    'Nell and Sam share a workshop. Today the landlord offered them the place next door.',
  ),
];

const _writingCheck =
    'Open Prompt to see what the Actor will receive. If you use Soul Engine, compare the first-person sheet with your notes. Check names, dates, promises and who feels what. If a reply surprises you, Last Request shows what the model actually saw.';

void openFigureWritingGuide(BuildContext context) {
  openPage<void>(
    context,
    ReadingPage(
      appBar: const PageBar(title: Text('Figures')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Semantics(
            header: true,
            child: Text(
              figureWritingTitle,
              style: heading.copyWith(fontSize: 28),
            ),
          ),
          const SizedBox(height: 16),
          SelectableText(_writingIntro, style: reading),
          for (final (title, tip, before, after) in _writingTips) ...[
            const SizedBox(height: 24),
            Semantics(
              header: true,
              child: Text(title, style: heading.copyWith(fontSize: 21)),
            ),
            const SizedBox(height: 8),
            SelectableText(tip, style: reading),
            for (final (label, text) in [
              ('First draft', before),
              ('Try', after),
            ]) ...[
              const SizedBox(height: 12),
              Text(
                label,
                style: Theme.of(context).textTheme.labelLarge?.copyWith(
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
              SelectableText(text, style: reading),
            ],
          ],
          const SizedBox(height: 24),
          Semantics(
            header: true,
            child: Text(
              'Check what came through',
              style: heading.copyWith(fontSize: 21),
            ),
          ),
          const SizedBox(height: 8),
          SelectableText(_writingCheck, style: reading),
        ],
      ),
    ),
    name: 'help.article',
  );
}

class HelpPage extends StatefulWidget {
  const HelpPage({super.key});
  @override
  State<HelpPage> createState() => _HelpPageState();
}

class _HelpPageState extends State<HelpPage> {
  final search = TextEditingController();
  String? section;
  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final query = search.text.trim();
    final (:found, :corrected) = searchFor([
      for (final a in _articles)
        if (section == null || section == a.item.group) a,
    ], query);
    // Without a query the guide reads from front to back under its headings.
    // With one, the best answer comes first wherever it stands.
    final lists = <String, List<Found<_Article>>>{};
    for (final hit in found) {
      (lists[query.isEmpty ? hit.item.group : ''] ??= []).add(hit);
    }
    Widget article(Found<_Article> hit) {
      final (:group, :title, :body, :id, :open) = hit.item;
      return identifiedControl(
        id,
        ListTile(
          title: Text(title),
          subtitle: Text(
            query.isEmpty ? body : '$group · ${hit.sentence ?? body}',
            maxLines: query.isEmpty ? 2 : 3,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => open(context),
        ),
      );
    }

    return ReadingPage(
      appBar: const PageBar(title: Text('Keep field guide')),
      body: SingleChildScrollView(
        padding: pageInset,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            identifiedControl(
              'keep.help.search',
              TextField(
                controller: search,
                textInputAction: TextInputAction.search,
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) {
                  if (query.isNotEmpty && found.isNotEmpty) {
                    found.first.item.open(context);
                  }
                },
                decoration: searchDecoration(
                  'Search help articles',
                  clear: search.text.isEmpty
                      ? null
                      : actionIcon(
                          'Clear search',
                          Icons.close,
                          () => setState(search.clear),
                        ),
                ),
              ),
            ),
            choiceBand<String?>(
              [null, ..._topics.keys],
              section,
              (id) => id ?? 'All',
              (v) => setState(() => section = v),
            ),
            if (corrected != null) correctedNote(corrected),
            if (found.isEmpty) const Text('No matching articles.'),
            for (final entry in lists.entries) ...[
              if (entry.key.isNotEmpty)
                Semantics(header: true, child: Text(entry.key, style: heading)),
              LayoutBuilder(
                builder: (_, box) => Wrap(
                  children: [
                    for (final item in entry.value)
                      SizedBox(
                        // Results read down one column, best first.
                        width: query.isEmpty && box.maxWidth >= 660
                            ? box.maxWidth / 2
                            : box.maxWidth,
                        child: article(item),
                      ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class KeyboardShortcutsPage extends StatelessWidget {
  const KeyboardShortcutsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    Widget caps(KeepShortcut shortcut) => Wrap(
      spacing: 4,
      runSpacing: 4,
      alignment: WrapAlignment.end,
      children: [
        for (final key in shortcut.keys)
          Container(
            constraints: const BoxConstraints(minWidth: 28),
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
            decoration: BoxDecoration(
              color: colors.surfaceContainerHighest,
              borderRadius: Corners.small,
              border: Border(
                bottom: BorderSide(color: colors.outlineVariant, width: 2),
              ),
            ),
            child: Text(
              key,
              textAlign: TextAlign.center,
              style: technical.copyWith(color: colors.onSurface),
            ),
          ),
      ],
    );
    Widget group(String title, List<KeepShortcut> shortcuts) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(title, style: heading.copyWith(fontSize: 21)),
        ),
        const SizedBox(height: 8),
        for (final shortcut in shortcuts)
          Semantics(
            label:
                '${shortcut.label}, ${shortcut.keys.join(' plus ').replaceAll('←', 'left arrow')}',
            excludeSemantics: true,
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 9),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: colors.outline)),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Flexible(
                    flex: 3,
                    child: Text(shortcut.label, style: reading),
                  ),
                  const SizedBox(width: 8),
                  Flexible(flex: 2, child: caps(shortcut)),
                ],
              ),
            ),
          ),
      ],
    );
    final writing = group('In your draft', [
      KeepShortcut.asterisk,
      KeepShortcut.director,
      KeepShortcut.line,
      KeepShortcut.send,
      if (Platform.isWindows) KeepShortcut.enter,
    ]);
    final room = group('From a chat', [
      KeepShortcut.tools,
      KeepShortcut.compose,
      KeepShortcut.sidebar,
      KeepShortcut.portraitMenu,
      KeepShortcut.latest,
      KeepShortcut.stop,
      KeepShortcut.figures,
      KeepShortcut.create,
      KeepShortcut.settings,
      KeepShortcut.help,
      KeepShortcut.guide,
    ]);
    final other = group('On other screens', [
      KeepShortcut.save,
      KeepShortcut.back,
    ]);
    final page = ReadingPage(
      appBar: PageBar(title: const Text('Keyboard shortcuts')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
        children: [
          Card(
            margin: EdgeInsets.zero,
            color: colors.primaryContainer,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '*leans closer*',
                    style: reading.copyWith(
                      fontStyle: FontStyle.italic,
                      color: colors.onPrimaryContainer,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    'Press Shift+X before and after an action. Press Shift+Tab in your draft to switch between playing your character and directing the scene. These keys work on desktop and with a keyboard attached to your phone.',
                    style: TextStyle(color: colors.onPrimaryContainer),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),
          LayoutBuilder(
            builder: (_, box) {
              final editing = Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [writing, const SizedBox(height: 22), other],
              );
              if (box.maxWidth < 680 ||
                  MediaQuery.textScalerOf(context).scale(16) > 21) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [editing, const SizedBox(height: 22), room],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: editing),
                  const SizedBox(width: 32),
                  Expanded(child: room),
                ],
              );
            },
          ),
        ],
      ),
    );
    return CallbackShortcuts(
      bindings: {KeepShortcut.guide.binding: () => Navigator.maybePop(context)},
      child: Focus(autofocus: true, skipTraversal: true, child: page),
    );
  }
}
