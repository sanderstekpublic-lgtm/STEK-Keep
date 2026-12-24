# Provider files

A provider file tells Keep how to talk to a model service: where it is, which protocol it speaks and which controls it really has. It is JSON, it holds no key, and you can share it. Its name ends in `.keep-provider.json`.

You may not need to write one. [OpenRouter](openrouter.keep-provider.json), [NanoGPT](nanogpt.keep-provider.json) and [Arli AI](arliai.keep-provider.json) are ready to import. For a plain Chat Completions address, **Add custom endpoint** in Keep is quicker.

**The lazy way works too.** In **Providers**, choose **Export Provider Template**, hand the file to an AI with web access and name the service. The [template](../assets/provider-research.txt) tells it what to look up and what not to guess. Then read the result before you import it. Check **endpoint** most of all, because that is where your key will go.

## The smallest file that works

```json
{
  "version": 3,
  "id": "local-demo",
  "name": "Local chat server",
  "researched": "2026-12-03",
  "sources": ["https://example.org/docs/chat"],
  "endpoint": "http://127.0.0.1:8080/v1/chat/completions",
  "protocol": "chat-completions",
  "auth": "none",
  "parameters": ["max_tokens", "temperature"],
  "stream": "sse",
  "discovery": { "path": "/v1/models", "auth": "none", "rows": "data", "id": "id" }
}
```

Without `discovery` you type the model’s name yourself. Everything else in there is required.

## Required fields

| Field | Value |
| --- | --- |
| `version` | `3`. Keep also reads 1 and 2. |
| `id` | 1 to 48 lowercase letters, digits or hyphens, starting with a letter. Keep it the same when you update the file. Your model choices hang on it. |
| `name` | What people see. |
| `researched` | The date you checked the documentation, `YYYY-MM-DD`. |
| `sources` | 1 to 12 public HTTPS pages that back it up. |
| `endpoint` | The full address requests go to. |
| `protocol` | See below. |
| `auth` | `bearer`, `api-key` or `none`. |
| `parameters` | The request fields the service accepts. |
| `stream` | `sse`, `sse-usage` or `none`. |

**Addresses.** A public service needs HTTPS on port 443, with no query and no name or password in the address. Plain HTTP is for `localhost` and numeric private addresses: `10.x.x.x`, `172.16.x.x` to `172.31.x.x`, `192.168.x.x` and the IPv6 equivalents. A computer’s name on your network doesn’t count. Use its number. Keep sends a key over HTTPS or to the same device and nowhere else.

| `protocol` | `auth` | Output budget in `parameters` | Notes |
| --- | --- | --- | --- |
| `chat-completions` | `bearer` or `none` | `max_tokens` or `max_completion_tokens`, or neither | The only one that can be a router. `sse-usage` is for services that document `stream_options.include_usage`. |
| `responses` | `bearer` or `none` | `max_output_tokens`, required | Keep asks the service not to store the response. |
| `anthropic-messages` | `api-key` or `none` | `max_tokens`, required | Can use `"cache": "ephemeral"`. |
| `gemini-content` | `api-key` or `none` | `maxOutputTokens`, required | `endpoint` is the model collection and ends in `/models`. |

Add `temperature` to `parameters` if the service takes it. For Chat Completions, list it only if the service takes `top_p` too. Keep sends what a model’s maker recommends for both.

## Optional fields

| Field | Value |
| --- | --- |
| `discovery` | Where the model list is and what its columns are called. |
| `status` | A second, public list on the same server with live availability or timing. |
| `reasoning` | `field` is `reasoning_effort` or `reasoning.effort`. `values` is any of `none`, `minimal`, `low`, `medium`, `high`, `xhigh`, `max` the service documents. Not for Anthropic or Gemini. |
| `plans` | Up to 20 account tiers with a `name` and, if known, `context`, `parallel` and `priority`. |
| `billing` | `subscription`, `metered` or `unknown`. |
| `cache` | `automatic`, `ephemeral`, `unsupported` or `unknown`. |
| `router` | Only for services that pass requests on to other companies. |
| `notes` | One line of plain text, up to 4,096 characters. Say what you couldn’t confirm. |

A field Keep doesn’t know is an error, not a shrug. A typo can’t turn into a setting that does nothing.

## Model lists

`discovery` and `status` share one shape. `path` starts at the root of the same server and may end in one documented switch, such as `?detailed=true`. `rows` names the field that holds the list. Leave it out if the answer is the list itself. The rest say where to find each value in a row, as a name or a dotted path of up to four:

| Key | Holds |
| --- | --- |
| `id` | The model’s ID. Required. |
| `context` | Its context length in tokens. |
| `vision`, `thinking` | Whether it takes images, whether it reasons. |
| `available`, `group`, `category` | Whether it is up, which family it is in, what it is for. |
| `inputPrice`, `outputPrice`, `priceUnit` | All three or none. The unit is `usdPerToken` or `usdPerMillion`. |
| `hourlyTokens`, `firstTokenMs`, `totalMs` | Published use and timing. |

`vision` and `thinking` can also mean “this list contains this word”:

```json
"vision": { "field": "architecture.input_modalities", "has": "image" }
```

Map `vision` only to something the service publishes. Keep switches image input on because of it.

## Routers

A router can send each request to a different company. The `router` object is how you say which ones are allowed.

```json
"router": {
  "fields": ["allow_fallbacks", "require_parameters", "zdr", "data_collection"],
  "tiers": ["us", "eu"],
  "hosts": {
    "example/some-model": ["hosta/fp8", "hostb-us"]
  },
  "permissive": ["hosta"]
}
```

| Key | Meaning |
| --- | --- |
| `fields` | The routing fields the service documents, from `allow_fallbacks`, `require_parameters`, `zdr`, `data_collection`, `service_tier` and `session_id`. `allow_fallbacks` and one of `zdr` or `data_collection` are required. |
| `tiers` | Region or speed words the service adds to a company’s name with a hyphen, so `hostb-us` counts as `hostb`. |
| `hosts` | For each exact model ID, the hosts a request may name. Up to 4,000 models with 64 hosts each. |
| `permissive` | Companies you have evidence for. Keep suggests them first. The owner still chooses. |

This list is the whole of where Keep will send. A model that isn’t in it can’t be used, and Keep adds no hosts of its own. List a host only where the service itself calls it zero retention for that model.

Keep refuses a file that lists CoreWeave, Featherless, Parasail, AionLabs, Z.ai or a flex tier.

## Before you share it

- The file fits in 256 KiB.
- There is no key in it, and no account name.
- The [importer](../lib/providers.dart) is the last word. If this page and the importer ever disagree, the importer is right and this page is a bug.
