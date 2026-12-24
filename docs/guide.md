# The Keep guide

This is the whole app, in the order you are likely to need it. New here? [Get a conversation going first](../README.md#getting-started), then come back when something makes you curious.

**On this page:** [Six words](#six-words) · [The room](#the-room) · [Changing your mind](#changing-your-mind) · [Figures](#figures) · [What If](#what-if) · [Memory](#memory-diary-and-recollection) · [Soul Engine](#soul-engine) · [After Dark](#after-dark) · [Models and hosts](#models-and-hosts) · [Voice](#voice-and-dictation) · [Life outside the chat](#life-outside-the-chat) · [Your vault](#your-vault) · [Settings](#where-everything-is-in-settings) · [Keyboard](#keyboard)

## Six words

| Word | Meaning |
| --- | --- |
| **Figure** | A character you write. It has a card, an album and a history with you. |
| **Actor** | The model that plays the Figure and writes the replies. |
| **Director** | A second model that keeps the diary and suggests memories. Optional. |
| **Soul model** | A third model that rewrites your notes as a first-person sheet for the Actor. Optional. |
| **Room** | One conversation. A Figure has a **Main** room and as many **What If** rooms as you like. |
| **Vault** | The encrypted database on your device that holds all of it. |

The three roles can be the same model, three models at three companies, or a server under your desk. Each Figure can override each one.

## The room

Type in the composer and send. On Windows, **Enter** sends and **Shift+Enter** starts a new line. **Ctrl+Enter** sends everywhere. On a touch keyboard, use the arrow.

**Write like this:**

| You type | It means |
| --- | --- |
| `Did you hear that?` | Your character says it. |
| `*I put the key down.*` | Your character does it. |
| `((Keep this one short.))` | A direction for one reply. The Figure follows it and doesn’t hear it. |
| **Shift+Tab**, then `The lift stops at fourteen.` | Director mode. You are outside the scene, telling it what happens. |

The gold outline means you are directing. Each chat remembers which mode you left it in.

**While a reply is coming,** the send button turns into Stop. **Esc** does the same. A stopped reply is thrown away and your message stays, so you can change the Actor and choose **Retry**. **Unsay** takes the message back into the composer.

**The + menu** holds what belongs to the next message: a document, a picture, Director mode, After Dark and What If.

**The three dots** hold what belongs to the whole chat: Go to a date, Favorites, Scene & narration, the Actor model, reading aloud, **Suggest a memory** and **Reflect now**. The last two ask the Director, which may cost money.

**On a message,** hold it on a phone, right-click it on a computer, or press **Tab** and the arrow keys to reach it and **Menu** to open it.

| Action | What it does |
| --- | --- |
| Copy | Copies the text. |
| Add to favorites | Puts a star on it. **Favorites** lists them all and takes you back to each one, on whichever branch it was said. |
| Revise | Changes one of your messages and starts a new branch there. |
| Regenerate | Asks for another reply. You can say what should be different. |
| Edit reply | Lets you write the correction yourself. |
| Read aloud | Reads this one message. |
| Leave out of future replies | Keeps the exchange in the chat and stops sending it to the model. |

**Find a day.** Choose **Go to a date**, or select a day in the chat. Only days on which something was said can be picked.

**Attach something.** One turn holds one picture and up to four UTF-8 text or Markdown files of 128 KiB each. A picture needs an Actor that accepts images. Keep turns that on by itself when the provider’s model list says so. Otherwise it is a switch in the model’s settings.

## Changing your mind

Nothing you revise is overwritten. **Revise**, **Regenerate** and **Edit reply** each start a new branch, and **Conversation history** marks where the others end. Pick a marked row to bring its whole conversation back.

The next reply sees the branch you are on. Memories and diary passages that depend on another branch stay out of it.

Two things do delete, and both ask first:

- **Erase history** removes the conversation, the diary and unpinned memories. The Figure, its opening message and pinned memories stay.
- **Delete Figure** removes the Figure and its What If rooms, here and on every paired device.

Delete means delete. There is no trash can to look in afterwards. [Save a backup](#your-vault) if you might want it back.

## Figures

Open **Figures**, pick **Create Figure**, give it a name and save. Everything else can wait. The pencil on a card opens the editor.

| Editor page | What it holds |
| --- | --- |
| Identity | Name, sex, Story, Personality, Appearance, how you compare, Narration style, Response directive, Key knowledge, After Dark |
| Scene & world | What is happening now, triggered lore, Real date and time |
| Soul Engine | The compiled sheet, Revision direction, Actor size |
| Reply rules | Phrases to remove or replace in new replies |
| Models | Actor, Director and Soul model for this Figure alone |
| Portrait & album | Photos, the portrait and its crops |
| Speech & audio | This Figure’s voice |
| Conversation | Weather, export, Erase history, Delete Figure |
| Prompt | Exactly what your current edits would send |

**How much fits:**

| Field | Characters | Use it for |
| --- | --- | --- |
| Story and Personality, together | 2,500 | Who they are, what happened to them, what they like and can’t stand |
| Appearance | 750 | What a person in the room would see |
| Narration style | 1,000 | How closely to follow movement and sensation between spoken lines |
| Key knowledge | 1,000 | Facts, dates and who knows what |
| Response directive | 250 | One preference about how replies read |
| Revision direction | 1,000 | How the whole Soul Engine sheet should sound |

### Writing one that isn’t boring

Put the ordinary things in. They do more work than adjectives.

| First draft | Try |
| --- | --- |
| Nell is generous, practical and loyal. | When Nell broke her wrist, the neighbors took turns cooking. She still returns a borrowed dish full. |
| Nell values opportunities for meaningful recreation. | Nell loves loud bass, hot baths and a game of cards. She hates sitting through the rules. |
| Nell is reliable. | Nell misses working nights. She promised Sam they’d have supper together on Fridays. |
| Nell always turns down a night out. | Nell likes early mornings. She also hates finding out she missed a good story. |

Names and third person are fine in your notes. They help a model tell people apart. **Settings → Help → Writing a compelling Figure** has all eight tips.

When a reply surprises you, open **Prompt** or **Last Request** before you rewrite the character. Check whether anybody told them.

### The first message

Choose **Write it myself**, or let the Soul model draft one with **Draft with Soul Engine**. You see it before it goes in, up to 750 characters. In an empty room you can also just speak first.

### Lore

Lore is a fact that shows up when somebody mentions it. One per line, in **Scene & world**:

```text
greenhouse, glasshouse | The north door sticks in winter.
regex:\bring\b | The ring was her grandmother’s. Nobody else knows that.
```

Keywords also match inside longer words, so `ring` finds `bring`. The second line shows the way around that.

### Reply rules

Every model has a phrase it can’t leave alone. **Reply rules** has ready-made groups for throat-clearing and other habits, and room for your own:

```text
very cold / freezing, icy
literally /
```

The part before the slash is matched. The part after it is a list of replacements, and Keep shuffles them. Leave it empty to delete the match. The cleaned text is what the chat keeps and what the next request sends. **Last Request** keeps what the model wrote.

### Sharing one

**Export editable Figure** makes an unencrypted ZIP. Review the card, including any After Dark text, and the original photos and documents. The transcript starts off every time. Never send a vault backup to share one Figure. [What is in the file](figure-files.md).

## What If

**+ → Create What If**, type a premise, and the Figure gets a second room. It starts from a copy of the Figure as it is now. What happens there stays there: its own events, memories and branches.

- **+ → What If** switches between Main and the others. Teal marks a What If.
- **Rename** and **Delete What If** are in the same menu.
- After Dark, birthday sharing and the real date and time start off.
- A What If uses the Figure’s own fields and not the compiled sheet.

## Memory, diary and recollection

A long conversation doesn’t fit in a request forever. Keep has three ways to deal with that, and none of them changes the transcript.

| | Written by | What it is |
| --- | --- | --- |
| **Memory** | You, or the Director | One fact, impression, promise or correction |
| **Diary** | The Director | The Figure’s own account of what happened |
| **Recollection** | The Actor, in the background | A short summary of older exchanges, written when the chat is getting too long for a request |

**Memories.** The ones you write start pinned. A pinned memory always competes for a place. An unpinned one comes up when the talk touches it. Give it a **retrieval regex** if you want to decide when. **Weekly**, **Season** and **Lifetime** break ties between equal matches. Nothing expires.

**Retire** keeps a memory in the library and out of replies. **Delete** deletes it, pinned or not.

**The diary** can be written when you press **Reflect now**, or by itself. **Away-time diary** and **Proactive memories** are off until you turn them on, and the device where you do it is the one that writes.

**Did the model get the memory?** **Last Request → Trace** says which ones fitted. A model can still ignore a fact it was handed. They’re like that.

## Soul Engine

Your notes can be a mess: third person, second person, half a timeline. The Soul model turns them into one first-person sheet, and the Actor gets that instead.

1. Pick a model under **Settings → Models & providers → Default Soul model**. Give it a large output budget.
2. Save a new Figure. Keep compiles it before you choose the opening.
3. Read the sheet in **Figure editor → Soul Engine**. It is text. Edit it.

Later changes to Story, Personality, Appearance or Narration style don’t reach the Actor until you compile again:

- **Save & revise** sends the sheet on screen, with your edits, plus your current notes.
- **Save & recompile** starts over from the notes.

Scene, Key knowledge, Response directive and the comparisons with you apply at once. **Light** is the size for a small local Actor. There is one sheet for After Dark on and one for off. **Remove compiled Figure**, then **Save**, goes back to your own fields.

No Soul model? Skip all of it. The Actor reads your notes directly.

## After Dark

**Figure editor → Identity → After Dark** tells this Figure to show desire and take the lead when it fits. You could write smut without it. This is for when you’d like them to start.

Its five fields hold what you like with this Figure, in your words. The Actor gets them only while the switch is on. They travel in an editable export, so read the card before you hand it to a friend.

**If the model refuses,** that is the model or its host. Keep can’t argue it out of a policy. Mark a provider **Permissive** when you know it is, or pick **Permissive hosts only** on a router.

## Models and hosts

**Settings → Models & providers** has the defaults for the three roles. **Figure editor → Models** overrides them.

**Add a provider** with **Import Provider Configuration** ([OpenRouter](openrouter.keep-provider.json), [NanoGPT](nanogpt.keep-provider.json), [Arli AI](arliai.keep-provider.json)) or **Add custom endpoint** for anything that speaks Chat Completions. Read the address Keep shows before you type the key. That is where the key goes. [Writing your own file](provider-files.md) · [Running a model at home](closer-look.md#run-it-against-a-model-on-your-own-machine)

**Per model** you set reasoning, temperature, output budget and context. Leave temperature empty and Keep sends what the model’s maker recommends, or nothing if the maker recommends nothing.

**On a router,** the company that runs your model can change from one reply to the next. Keep names the hosts it will accept on every request, and never lets the router pick another.

- **Pin** one host, or **block** one for this model, this account or everywhere.
- Left alone, Keep prefers hosts that have recently answered you, and quickly.
- **Retry with** another host applies to that one turn.

**How patient are you?** The speed preset decides when a slow host loses priority.

| Preset | First text within | Readable tokens per second | Effective tokens per minute |
| --- | --- | --- | --- |
| Patient | 20 s | 15 | 600 |
| Balanced | 10 s | 35 | 1,500 |
| Enthusiast | 5 s | 60 | 2,400 |
| Insufferable bastard | 3 s | 100 | 3,600 |

**Benchmark hosts** sends a fictional prompt to each host you select and costs what those requests cost. It starts when you press Start.

[When Keep spends your money](how-keep-works.md#when-keep-spends-your-money) lists every request that isn’t a reply.

## Voice and dictation

| | Windows | Android | Ubuntu |
| --- | --- | --- | --- |
| System voice | Yes | Yes | No |
| Pocket TTS, from a sample you choose | Yes | Yes | Yes |
| Google Cloud and xAI voices, with your key | Yes | Yes | Yes |
| Dictation | In Keep, on the PC | Your keyboard’s microphone | No |

**A voice from a sample.** Open **Figure editor → Speech & audio → Speech voice**, set up Pocket TTS once on each device and choose a WAV of one speaker. Keep uses the first 20 seconds. The audio is made on your device. Use a voice you have the right to use.

**Read new replies aloud** reads them as they arrive in the open room.

**Dictation on Windows** runs on the PC and writes into your draft. **Tidy up** and **Fully refine** send the transcript to the Actor for editing. **No refinement** sends it nowhere.

## Life outside the chat

None of this happens until you turn it on.

| | Where | What happens |
| --- | --- | --- |
| Wandering Thoughts | Settings → Automation | After 1, 3, 6, 10, 15 and 21 hours without a word, the Actor may prepare a thought. A small bubble by the portrait holds it. |
| Quiet hours | Settings → Automation | No bubbles in between. |
| Weather | Figure editor → Conversation | The Figure knows the temperature where you say it is. |
| Real date and time | Figure editor → Scene & world | Some of your messages carry the time you sent them. |
| Share my birthday | Figure editor → Identity | This Figure gets the day and the month. Not the year. |

## Your vault

**Back up.** **Settings → Vault & sync → Local vault → Save encrypted backup**. Pick a real password and keep it. Nobody can reset it, including us. A backup opens on Windows, Android and Ubuntu.

**Restore.** **Open backup in a separate vault** never touches the one you have. Check the restored one, then decide.

**Sync** keeps devices together through a Firebase project of your own. [Set it up](../MIGRATION.md#set-up-device-sync). Save the recovery code somewhere that isn’t one of those devices. Sync is not a backup: what you delete is deleted everywhere.

**Update paired devices together.** An older Keep stops syncing with an error when it meets something it doesn’t know.

## Where everything is in Settings

| Category | In it |
| --- | --- |
| Profile | Your profile, Date of birth |
| Appearance | Background, Color scheme, Glow, Text size, Portrait placement, Portrait size, Fit entire top portrait |
| Conversation | Reply language |
| Automation | Wandering Thoughts, Quiet hours |
| Models & providers | Default Actor, Director and Soul models, Providers |
| Voice | Local speed, Read new replies aloud |
| Dictation (Windows) | Refinement, Microphone, Parakeet |
| Vault & sync | Local vault, Device sync |
| Diagnostics | Enthusiast stats, Last Request |
| System | Run Keep at startup (Windows), Check for a new version, Check when Keep opens |
| Help | Field guide, Keyboard shortcuts |

Settings follow you to every paired device. Device sync leaves out text size, portrait size, placement and fit, provider keys and your date of birth. Encrypted vault backups include your date of birth.

Can’t find it? **Ctrl+K**, or the magnifying glass, finds actions, settings, fields and Figures.

## Keyboard

These work on Windows and Ubuntu, and on Android with a keyboard attached.

| In your draft | |
| --- | --- |
| Shift+X | Insert an asterisk |
| Shift+Tab | Switch between your character and Director mode |
| Shift+Enter | New line |
| Ctrl+Enter | Send |
| Enter | Send, on Windows |

| From a chat | |
| --- | --- |
| Ctrl+K | Search Keep |
| Ctrl+L | Go to your draft |
| Ctrl+B | Toggle the sidebar |
| Shift+F10 or Menu | Open the menu of the focused message or portrait |
| End | Go to the newest message |
| Esc | Stop a reply, then playback |
| Ctrl+O | Figures |
| Ctrl+N | Create a Figure |
| Ctrl+, | Settings |
| F1 | Help |
| Ctrl+/ | This list, in Keep |

| On other screens | |
| --- | --- |
| Ctrl+S | Save |
| Alt+← | Back |
