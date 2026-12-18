[Inkfall](../../README.md) / [Adapters](../../docs/adapters.md) / Cloud speech

# Cloud speech adapters

One Swift executable provides three optional [Inkfall drop-ins](../../docs/adapters.md#install-a-drop-in-adapter).
Use the executable directly for a model by name, or generate profiles for
Inkfall’s voice menu. No changes to the running app are required.

| Player | Default model | Default voice | Delivery |
| --- | --- | --- | --- |
| `hf` | `hexgrad/Kokoro-82M` | `af_heart` | [Hugging Face Inference Providers](https://huggingface.co/docs/inference-providers/guides/text-to-speech) over HTTPS |
| `openrouter` | `qwen/qwen3-tts-1.7b` | `vivian` | [OpenRouter speech](https://openrouter.ai/collections/text-to-speech-models/) over HTTPS |
| `openai` | `gpt-realtime-2.1-mini` | `marin` | [Realtime](https://developers.openai.com/api/docs/guides/realtime-conversations) over WebSocket |

> [!IMPORTANT]
> These voices are AI-generated. Disclose that to listeners. Live playback
> sends reply text to your chosen service and, for routers, its upstream
> provider. Charges may apply. Interrupting speech cannot retract submitted
> text. Use fabricated input and `--dry-run` for offline tests.

## Run from a checkout

Use Inkfall’s [standard build tools](../../README.md#quick-start). The default build
writes `.build/InkfallCloud` in the checkout. It does not install a runtime,
change menu settings, download weights, or create Keychain entries.

```sh
./adapters/cloud/setup.sh
./adapters/cloud/test.sh
```

These examples only prepare requests. No audio, credentials or network
access are involved.

```sh
line='{"type":"assistant_response","id":"example","text":"This is a synthetic sample."}'
echo "$line" | .build/InkfallCloud hf --model hexgrad/Kokoro-82M --voice af_heart --dry-run
echo "$line" | .build/InkfallCloud openrouter --model qwen/qwen3-tts-1.7b --voice vivian --dry-run
echo "$line" | .build/InkfallCloud openai --voice cedar --dry-run
```

## Find a model

```sh
.build/InkfallCloud hf --list-models | jq '.[] | {id, providers}'
.build/InkfallCloud openrouter --list-models | jq '.[] | {id, voices, formats}'
.build/InkfallCloud openai --list-models
```

Hugging Face and OpenRouter query their public catalogs on demand. These
lookups send no key or reply text. The OpenAI list comes from the adapter.

- **Hugging Face** accepts a Hub model ID, optionally with a provider suffix
  such as `hexgrad/Kokoro-82M:deepinfra`. The list shows live TTS mappings
  from up to 500 Hub entries. Only models available through the
  [speech router](https://huggingface.co/docs/inference-providers/routing)
  can synthesize speech. Voice support varies by provider. A custom model
  without `--voice` uses the provider’s default where available. Models
  requiring reference audio or a custom request schema need a separate adapter.
- **OpenRouter** accepts a provider-qualified model slug. Choose a voice
  and format from that model’s listing. MP3 is the default. For example,
  use `--model google/gemini-2.5-flash-tts --voice Kore --format wav`
  for a WAV-capable model. A successful dry run validates the request shape
  only. Availability, pricing and account access can change.
- **OpenAI** uses an isolated response per utterance on a reusable Realtime
  connection. The model is instructed to read verbatim but can change wording.
  For the dedicated [Speech API](https://developers.openai.com/api/docs/guides/text-to-speech),
  explicitly select `--model gpt-4o-mini-tts`. OpenAI schedules that model’s
  shutdown for **January 6, 2027**. The player never silently changes models.

## Try drop-ins in the repo only

The following subshell directs installation and discovery to an isolated
folder inside the checkout. The normal menu’s adapter directory stays
untouched. Run this from the repository root.

```sh
(
  set -eu
  export INKFALL_ADAPTER_DIR="$PWD/.build/cloud-adapters"
  ./adapters/cloud/setup.sh --install
  ./run.sh --list-engines --json | jq '.[] | select(.source == "drop-in")'
  echo '{"type":"assistant_response","id":"demo","text":"Sample text."}' |
    ./run.sh --stdin --tts hf --dry-run
)
```

Each profile contains a copy of the executable called `speak` and an
`adapter.json`. Existing directories are never overwritten. To intentionally
install for your account later, run `./adapters/cloud/setup.sh --install`
without the override and reopen the menu. Select **Voice → Drop-in Adapters**.
To update a profile, move the old directory aside before reinstalling.

### Add a different model

Use a separate profile per model when voices differ. Give it an ID that
starts with the provider name and a hyphen. Repeat `--voice` to populate
the picker. The first listed voice is the default.

```sh
INKFALL_ADAPTER_DIR="$PWD/.build/cloud-adapters" .build/InkfallCloud hf \
  --install --id hf-english --model hexgrad/Kokoro-82M \
  --voice af_heart --voice am_michael
```

The standalone command accepts full model names. For a drop-in, use its
`--tts` ID and the local choices printed by `--list-engines`. Inkfall’s
manifest IDs can’t contain slashes, so the adapter maps a short model ID
to the full upstream name. The same mapping handles voice IDs that require
punctuation outside the manifest ID alphabet. Installed profiles are subject
to [manifest limits](../../docs/adapters.md#describe-voices-and-options).

## Credentials for actual playback

The standalone executable uses the provider’s environment variable when set.
An empty or malformed value stops playback. Unset the variable to use the
saved key. Hugging Face requires inference-provider access.

Inkfall strips inherited secrets when it launches an installed player.
Run the **installed executable** with
`--save-key` only when you want it to copy its provider’s environment
variable into the local macOS Keychain.

| Provider | Variable | Keychain service |
| --- | --- | --- |
| Hugging Face | `HF_TOKEN` | `com.ericlewis.inkfall.cloud.hf` |
| OpenRouter | `OPENROUTER_API_KEY` | `com.ericlewis.inkfall.cloud.openrouter` |
| OpenAI | `OPENAI_API_KEY` | `com.ericlewis.inkfall.cloud.openai` |

Profiles for one provider share its Keychain entry. `--forget-key` deletes
the local entry. This does not revoke the key at its provider. Keep keys out
of manifests, arguments, examples and source control. Only run executables
you trust. The menu’s ElevenLabs key is separate.

## Playback and tests

- Whole-line playback is the default. `--mode stream` uses the existing
  [sentence queue](../say/SayStream.swift) for verified deltas, which can
  increase request count. It does not send provisional drafts.
- A new typed or spoken `request_started` cancels active audio and transport,
  discards the queue and ignores late callbacks. Use `--no-barge-in` to
  finish queued lines.
- OpenAI streams mono 24 kHz PCM. MP3 and WAV responses are buffered in
  memory and played by AVFoundation. For either router, `--format pcm`
  requires documented 24 kHz signed 16-bit little-endian mono output.
  Hugging Face otherwise uses its provider’s default format. Incompatible
  codecs, non-audio responses and failed requests stop the player.
- [Tests](tests/CloudTests.swift) use simulated HTTP, WebSocket and audio
  sinks. The [test runner](test.sh) also checks discovery, installation
  refusal, CLI flags and dry runs in a disposable directory. It never calls a
  synthesis endpoint or reads an actual key.

## Local model assessment

A Hub ID alone doesn’t specify the runtime or preprocessing. For a first
offline target, the [Kokoro ONNX export](https://huggingface.co/onnx-community/Kokoro-82M-v1.0-ONNX)
could reuse ONNX Runtime and Inkfall’s PCM playback. It also needs a model
graph, compatible phoneme conversion and vocabulary, voice style files and
the correct token-length-dependent style vector. The graph takes token IDs,
style and speed. [Voca’s six-input bridge](../voca/Voca.cpp) and pronunciation
data cannot run that graph unchanged.

[Upstream Kokoro](https://huggingface.co/hexgrad/Kokoro-82M) shows a separate
Python/PyTorch route with language-specific phonemization and eSpeak NG.
Neither local route is installed or invoked by these hosted adapters.
