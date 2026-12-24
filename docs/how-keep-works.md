# How Keep works

What happens between **Send** and the first word of the reply, what the model is told, and who gets billed. No code needed. If you want code, the [architecture page](../DISPOSITION.md) points at it, and every claim here can be checked there or in **Last Request**.

**On this page:** [One message](#one-message-start-to-finish) · [What the Actor reads](#what-the-actor-reads) · [What Keep adds](#what-keep-adds-to-your-words) · [When it doesn’t fit](#when-the-conversation-doesnt-fit) · [Choosing memories](#how-a-memory-gets-in) · [Choosing a host](#how-a-host-is-chosen) · [Cleaning a reply](#what-happens-to-the-reply) · [Money](#when-keep-spends-your-money) · [What it won’t do](#what-keep-wont-do)

## One message, start to finish

```mermaid
sequenceDiagram
    participant You
    participant Vault as Vault on your device
    participant Keep
    participant Model as Your model provider
    You->>Vault: Your message is saved first
    Vault->>Keep: The branch you are on, eligible memories
    Keep->>Keep: Fit it all into the model's limit
    Keep->>Model: One request
    Model-->>Keep: The reply, as it is written
    Keep-->>You: Text on screen from the first word
    Keep->>Vault: The finished reply is saved to the turn it answers
```

Your message is safe before anything is sent. If the provider falls over, it is still there, and **Retry** works. You can walk off to another Figure while a reply is coming. It is saved where it belongs.

There is no server of ours in that picture. We’d have drawn it.

## What the Actor reads

For a Main room, in this order:

| Part | Where it comes from |
| --- | --- |
| 1. The Figure | The compiled Soul Engine sheet, or your notes if there isn’t one |
| 2. You and the Figure | Your profile, what it calls you, how you compare, your birthday if you share it |
| 3. What it knows, and the scene | Key knowledge, Scene |
| 4. Direction | After Dark if it is on, Response directive, reply language |
| 5. How to write | Keep’s own rules, [below](#what-keep-adds-to-your-words) |
| 6. The conversation | The branch you are on, from the oldest message that still fits |
| 7. This moment | Weather if it is on, a recollection, memories, diary passages, matching lore |
| 8. Your message | With any `((direction))` for this reply |

Parts 1 to 5 stay the same from turn to turn, and the things that change sit near the end. Models follow that order well, and a provider that caches prompts can reuse the front. Whether it did is in **Last Request**, if the provider says.

**Prompt** in the Figure editor shows your part before you send. **Last Request** shows the whole thing after.

## What Keep adds to your words

Keep doesn’t hide a personality in there, but it does add instructions. All of them show in **Last Request**:

- A statement that you and the Figure are adults. It opens every Main room request and can’t be edited away.
- How to format: speech in double quotes, narration in single asterisks, a stressed word in two.
- How to behave: have a life, follow through, give the scene its space, and leave your words, choices and reactions to you.
- Which pronouns mean whom. The Figure is “I”. You are “you”.
- One short line by James M. Cain or Henry Miller as an example of plain prose.

What If rooms get their own version, because there you may be directing and not in the scene at all.

**What is not in there:** your date of birth, your API key, where you live, the town behind the weather, and anything about your other Figures. The date and time of your messages stay out unless you turn on **Real date and time**. Two things do give away the calendar: a recalled diary passage carries the day it was written, and a Wandering Thought is told about how many hours have passed.

## When the conversation doesn’t fit

Every model has a limit, and part of it is reserved for the answer. Keep measures the request before it sends it. When the chat outgrows it:

1. The Actor writes a **recollection** of the oldest exchanges in the background, after a reply. It is a few hundred words at most.
2. The next request carries the recollection in place of those messages.
3. If you send while it is being written, your reply goes first when the account has no room for both.

The transcript is untouched. Each recollection is written from the original messages, never from an earlier recollection, so mistakes don’t get copied from summary to summary. Switch to a branch it doesn’t describe and it isn’t used.

Recollections take at most a sixth of the space for input, and no more than 2,000 tokens.

## How a memory gets in

No second model and no embedding service is involved. Your device does this:

1. It takes the memories and diary passages that belong to the branch you are on.
2. Pinned memories go first.
3. The rest are ranked by the words they share with your message. Singular and plural count. If your message is only “Tell me more”, the exchange before it decides.
4. A memory with a retrieval regex ignores all that and answers to its regex.
5. Equal matches are settled by date and by **Weekly**, **Season** or **Lifetime**.
6. Up to 16 matches, and every pin, are added while they fit in a quarter of the space for input.

This is plain matching, and you can predict it. The price is that “the thing with the boat” won’t find a memory that only says “ferry”. Put both words in.

## How a host is chosen

A direct provider runs the model itself. There is nothing to choose.

A **router** passes your request to one of several companies. Left alone, it can pick a different one for each reply. Keep doesn’t leave it alone:

1. It starts from the hosts the provider file lists for that exact model. All of them are listed as keeping no data.
2. It removes hosts you blocked and, with **Permissive hosts only**, every host you didn’t choose.
3. A pin wins. Otherwise hosts that recently answered you well come first.
4. The request names the host, requires zero retention and forbids falling back to another.

If nobody is left, nothing is sent. Keep would rather show you an error than quietly send your evening to a stranger.

A slow or broken host collects points and gets a rest. Five points in 20 attempts block it for a day. You can change that, or unblock it.

## What happens to the reply

The text appears as it arrives. When it is complete, Keep:

- removes hidden reasoning and other private appendices some models leak into the answer,
- repairs asterisks and quotation marks the model dropped or misplaced,
- applies your **Reply rules**.

What you read is what is saved and what the next request sends. **Last Request → Reply** has the original.

## When Keep spends your money

You pay your provider directly. These are all the requests Keep can make:

| Request | Model | When |
| --- | --- | --- |
| A reply, a retry, a regeneration | Actor | You ask |
| Recollection | Actor | By itself, when a long chat needs it |
| Wandering Thought | Actor | By itself, only after you turn it on |
| Dictation cleanup | Actor | After each dictation, unless you chose **No refinement** |
| Diary and memories | Director | **Reflect now**, **Suggest a memory**, or by itself after you turn on **Away-time diary** or **Proactive memories** |
| Compiling a Figure | Soul model | On the first save of a new Figure, then only when you ask |
| Drafting a first message | Soul model | You ask |
| Benchmark | The model and hosts you pick | You press Start |
| Cloud voice | Google Cloud or xAI | When something is read aloud or previewed in that voice |

A request you stop, or that breaks off, may still be billed. Keep never retries by itself and never switches to another model behind your back.

**Settings → Diagnostics → Enthusiast stats** has the speeds, and the charges your provider reports. The provider’s bill is the one that counts.

## What Keep won’t do

- Look anything up for the model. It has no web search and no tools.
- Move to a cheaper or tamer model when yours fails.
- Send a private conversation to a host nobody named.
- Tell us anything. [Every address it can contact](../PRIVACY.md#external-services).
