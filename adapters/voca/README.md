[Inkfall](../../README.md) / [Adapters](../../docs/adapters.md) / Voca

# Voca · Local English speech

Turn Inkfall’s JSON Lines into speech with [Tiny Voca English](https://huggingface.co/oddadmix/tiny-voca-english)
or [Micro Voca English](https://huggingface.co/oddadmix/micro-voca-english).
Both models run on the CPU. The adapter keeps one model loaded for the whole session.
Setup fetches the models from Hugging Face and dependencies from GitHub
and the npm registry. Your replies stay on your Mac.

## Get started

Run these commands from the Inkfall checkout on an Apple silicon Mac with Xcode.
Setup downloads both models and their dependencies, checks the files against
[SHA256SUMS](SHA256SUMS), builds the adapter, and runs a silent synthesis check.
The installation uses about 86 MiB in `.build/voca/`. Ordinary builds skip
the download.

```sh
./adapters/voca/setup.sh
./run.sh --list-engines
```

### Menu bar

Quit Inkfall and run `./menu.sh` to build and open a signed copy with the
installed engine. Under **Voice → Local Models**, pick **Tiny Voca** or
**Micro Voca**, then a voice. The **Speed** control appears for engines
that support it. Inkfall remembers the model, voice and speed locally.
Switching any of them replaces the player while keeping capture connected.

The app includes a copy of the models. Rebuild it after changing the local
installation. A build without Voca still offers macOS and ElevenLabs.

### Command line

Try a synthetic voice with Skydive closed.

```sh
echo '{"type":"assistant_response","id":"demo","text":"Hello from Inkfall. The meeting moved to 3:30 pm."}' |
  ./run.sh --stdin --tts voca --voice a000
```

For live replies, disconnect any other Inkfall session first. The capture
command attaches LLDB and [can pause or freeze Skydive](../../docs/capture.md).
The voice adapter itself never attaches.

```sh
./run.sh --unsafe-live --tts voca --model micro --voice sm3 --speed 1.1
```

To pipe the output to another audio program, the standalone helper also
accepts `--pcm`. For example, the following writes raw audio for a test line.

```sh
echo '{"type":"assistant_response","id":"demo","text":"Hello from Inkfall."}' |
  .build/voca/speak --model micro --voice sm3 --pcm > example.pcm
```

## Choose a voice

| Style | Female | Male |
| --- | --- | --- |
| Assistant | `a000` (default) | `am6` |
| News | `nf2` | `nm2` |
| Story | `sf1` | `sm3` |
| Promo | `pf4` | `pm2` |

- `--model tiny` selects Tiny Voca by default. `--model micro` selects the smaller model.
- `--speed 1.1` speaks 10% faster. Supported rates range from 0.8 to 1.5.
- `--no-barge-in` lets active and queued speech finish across new requests.
- `--dry-run` performs real inference and reports a chunk count on stderr without opening an audio device.
- Standalone `--pcm` sends raw mono 24 kHz signed 16-bit little-endian audio to stdout.
  This also disables playback. Audio already sent to another program can’t be recalled.

Use `--no-barge-in` for replaying saved events. A file can deliver the next
request before the first line has finished rendering.

## Timing and limits

The adapter reads `assistant_response` events, ignores deltas and skips
duplicate IDs within a 2,048-line window. Each line is split into sentences
and bounded chunks. It prepares the next chunk while the previous one plays.
A typed or spoken `request_started` event stops the player, clears the queue,
and discards any synthesis result still in flight. The model stays loaded.
Input lines above 64 KiB of reply text or more than 128 queued replies stop
the adapter with an error.

The models share a phoneme inventory and six ONNX inputs. Other Hugging Face
models may require different tokenizers, vocoders, or sample rates. Only these
two English checkpoints are supported. Names and unusual abbreviations can be
mispronounced. Text with nothing to pronounce, such as emoji alone, is skipped.

## Adding another engine

The [shared catalog](../../shared/SpeechEngine.swift) defines the fixed helper
path, models, voices and speed range. Register a local engine there and add
its installation and packaging step. The CLI, menu and private service derive
their options and voice selection from the catalog. The menu does not load
arbitrary executable paths from configuration. The player reads the
[standard JSON Lines stream](../../docs/adapters.md) and receives its
selection through `--model`, `--voice` and `--speed` when applicable.
For an independent player, the `--pipe` interface requires no registration.

## Implementation and tests

[Swift](VocaStream.swift) handles the input stream and interruption logic.
The [pronunciation frontend](frontend.js) uses the upstream
[Dizione JavaScript port](https://github.com/n4ze3m/tiny-voca/tree/8ecb8f250ef9a7fea00a885662b80053e9de81ed/js)
with Oddadmix’s pronunciation data. Setup bundles it using esbuild.
JavaScriptCore runs it locally. The [C++ bridge](Voca.cpp) calls
[ONNX Runtime](https://github.com/microsoft/onnxruntime/releases/tag/v1.32.0).
Playback reuses Inkfall’s [PCM player](../elevenlabs/PCMPlayer.swift).
No Python, Node, API key or model server is needed. Third-party license
files are installed in `.build/voca/licenses/`.

```sh
./adapters/voca/test.sh
```

The silent interruption tests work without downloads. After setup the same
command exercises every voice on both models, dry runs and invalid flags.
