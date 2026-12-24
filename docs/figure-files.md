# Figure files

**Export editable Figure** writes an unencrypted ZIP. Anyone with the file can read the card, including filled After Dark fields even when After Dark is off. Check the original photos and documents too. The conversation is left out unless you switch it on for this export.

> **Never send a vault backup or its password to share a Figure.** K1.1 can suggest this when an export is too large. Anyone with both can open the whole vault, including other Figures, private chats, diaries, photos and your date of birth.

```text
Ada-Bell.zip
├── Keep Figure.yaml
├── photos/
│   └── 0.jpg
└── Conversation transcript.txt     only if you turned it on
```

To see a real one, open [Ada Bell](examples/Ada-Bell.zip).

## What goes in and what stays home

| In the ZIP | Not in the ZIP |
| --- | --- |
| Everything you wrote about the Figure | The conversation, unless you switch it on for this export |
| Its After Dark fields, if they hold text | The After Dark switch itself |
| Photos and documents in the album | Portrait crops and the voice sample |
| Reply rules | Memories, the diary, favorites |
| Model choices for this Figure | Your providers and API keys |
| | The compiled Soul Engine sheet |
| | Your profile and your birthday |

If the export is too large, try again without the transcript. Save originals somewhere private before reducing album files or shortening the card. Use an [encrypted backup](../MIGRATION.md#restore-or-transfer-a-current-vault) for your own recovery or transfer.

## The card

`Keep Figure.yaml` is YAML with comments that name each field. This is part of Ada’s:

```yaml
format: 1

# === Identity ===
# Figure name
name: "Ada Bell"
# Sex for the prompt: "male", "female" or ""
sex: "female"
# Story
soul: "I run the night desk at the Hotel Orpheum. I know who lies about smoking, who needs a wake-up call, and which of our dead guests still tip."
# Relative height
heightRelation: "taller"

# Album: files in this ZIP. At most one photo is the portrait.
photos:
  - file: "photos/0.jpg"
    kind: "photo"
    name: "ada.jpg"
    portrait: true
```

Longer text goes under a vertical bar, indented two spaces:

```yaml
scene: |
  Midnight. A guest has come to check in.

  The ghost in room fourteen has taken an interest.
```

### Fields

`name` needs text and `soul` has to be there. The rest can be empty or missing. The order doesn’t matter.

| Key | In the editor |
| --- | --- |
| `name`, `sex` | Name, and `male`, `female` or empty |
| `soul` | Story |
| `instincts` | Personality |
| `appearance` | Appearance |
| `heightRelation` | `taller`, `same`, `shorter` or empty |
| `attractionRelation` | `hotter`, `same`, `uglier` or empty |
| `narrationStyle` | Narration style |
| `narration` | Response directive |
| `knowledge` | Key knowledge |
| `revisionDirection` | Revision direction for Soul Engine |
| `scene`, `lore` | Scene, World lore |
| `relationship`, `partner`, `interaction` | Your relationship, what the Figure calls you, how you interact |
| `style`, `voiceExample`, `thoughtVoice` | Speaking voice, dialogue examples, Wandering Thought voice |
| `replyRules` | One rule per line: `match / replacement, another` |
| `darkBody`, `darkActs`, `darkRoles`, `darkKinks`, `darkTalk` | The five After Dark fields |

A few keys have names from the early days. `soul` is the Story and `narration` is the Response directive. Renaming them would break every card already out there.

### Models

`route` is the Actor, `director` the Director and `soulModel` the Soul model. Leave them out and the Figure uses the defaults of whoever imports it.

```yaml
route:
  model: "example/some-model"
  endpoint: "provider:openrouter"
  pin: ""
  effort: "default"
  budget: 4096
  capacity: 65536
  temperature: null
```

`endpoint` names a provider by its ID. The person who imports the card needs that provider and their own key. A private address never leaves your vault in a card.

### Album

Every file in the ZIP has to be listed, and everything listed has to be there. `file` is its path in the ZIP. `name` is what the album calls it. `kind` is `photo` for pictures.

## Putting it back together

1. Select `Keep Figure.yaml` and `photos`, and zip those. Don’t zip the folder around them.
2. In Keep, choose **Figures → Import Figure**. You see the text and the files before anything is saved.
3. A mistake is reported with its line number. Nothing is imported halfway.

**Limits:** 512 MiB for the ZIP, 32 MiB for each file, 8 MiB for the card, 4,096 entries.

Keep doesn’t read other apps’ character cards. It does open its own older exports, which held a `Keep Figure.json`.
