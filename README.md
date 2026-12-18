<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/inkfall-dark.webp">
    <source media="(prefers-color-scheme: light)" srcset="assets/inkfall-light.webp">
    <img src="assets/inkfall-light.webp" alt="Inkfall" width="100%">
  </picture>
</h1>

<p align="center">
  <a href="#quick-start">Quick start</a> ·
  <a href="#voices">Voices</a> ·
  <a href="#build-an-adapter">Build an adapter</a> ·
  <a href="#how-it-works">How it works</a>
</p>

**Inkfall gives Skydive a voice.** It reads replies aloud as they appear on
your Mac. You can use an installed voice, choose a speech service, or pipe
the text into your own app.

Inkfall gets the text directly from Skydive. It takes no screenshots, uses
no OCR, and leaves Skydive.app untouched.

## Quick start

Try a sample from the repository root. This uses your Mac’s built-in voice,
so you can leave Skydive closed.

```sh
echo '{"type":"assistant_response","id":"demo","text":"The landing zone is clear."}' |
  ./run.sh --stdin
```

**Listen to Skydive.** You’ll need an Apple silicon Mac, full Xcode selected
with `xcode-select`, and Skydive **26.1214.1002552** running.

> [!WARNING]
> Live capture is experimental. Inkfall uses an LLDB breakpoint that pauses
> Skydive while it copies each event. A stalled debugger can freeze the app.
> An independent watchdog terminates the tap if Skydive stays stopped for
> five seconds.

```sh
./run.sh --unsafe-live
```

When you see `listening to Skydive PID …`, ask Skydive a question.
**Ctrl-C** stops Inkfall and detaches the debugger. If several copies are
running, use `pgrep -x Skydive` and select one with `--pid PID`.

## Voices

| Adapter | Example | Where speech is generated |
| --- | --- | --- |
| [macOS `say`](adapters/say/speak.py) · default | `./run.sh --unsafe-live --tts say --voice Samantha` | On your Mac |
| [ElevenLabs](adapters/elevenlabs/ElevenLabsStream.swift) | `./run.sh --unsafe-live --tts elevenlabs --voice VOICE_ID` | ElevenLabs |
| [OpenAI Realtime](adapters/realtime/RealtimeSpeaker.swift) | `./run.sh --unsafe-live --tts realtime --voice marin` | OpenAI |

For **local speech**, run `say -v '?'` to list installed voices. Omit
`--voice` to use the system default.

The **cloud adapters** send each completed line, including any on-screen
labels Inkfall picks up, to the selected provider. API charges may apply.
The launcher builds each Swift adapter in `.build/` on first use. Keep
keys in your environment. We’ve tested the cloud adapters offline, including
a simulated ElevenLabs audio stream. Live cloud playback is unverified.

- **ElevenLabs** needs `ELEVENLABS_API_KEY`. Pass a voice ID with `--voice` or
  set `ELEVENLABS_VOICE_ID`. It uses `eleven_flash_v2_5` and starts playing
  [streamed audio](https://elevenlabs.io/docs/api-reference/text-to-speech/stream)
  as it arrives.
- **Realtime** needs `OPENAI_API_KEY`. It uses `gpt-realtime-2.1-mini` and
  defaults to `marin`. The adapter compares the
  [generated transcript](https://developers.openai.com/api/docs/guides/realtime-conversations)
  with the captured words and warns if they differ. A match can’t guarantee
  verbatim playback.

Use `--dry-run` with any voice to skip audio and API calls. For a keyless
test without the debugger, replace `--unsafe-live` with `--stdin` and pipe in
a sample as in [Quick start](#quick-start). With `--unsafe-live`, a dry run still
attaches to Skydive.

### Changing your request

When Skydive registers a new typed or spoken request, `say` and ElevenLabs
stop playback and discard queued lines. For speech, that happens after
Skydive processes what you said. Realtime currently keeps playing.

Inkfall discards lines that were still being drawn when the new request
arrived. Lines that start afterward have no task ID, so a late line from
the old request could still be spoken.

## Build an adapter

Use `--pipe` to get one JSON object per line on stdout. Diagnostics go to
stderr. To see just the words in your terminal, filter with `jq`.

```sh
./run.sh --unsafe-live --pipe |
  jq --unbuffered -r 'select(.type == "assistant_response") | .text'
```

Each voice runs as a separate process. Replace the right side of this pipe
with any program that reads JSON Lines from stdin.

```sh
set -o pipefail
./run.sh --unsafe-live --pipe | ./run.sh --stdin --tts say
```

```jsonl
{"type":"request_started","id":"demo-q1","source":"spoken_summary"}
{"type":"assistant_response","id":"demo-c1","text":"The landing zone is clear."}
```

| Event | How to use it |
| --- | --- |
| `request_started` | Stop older playback and clear its queue. The source is `typed` or `spoken_summary`. No prompt text is included. |
| `assistant_response` | Read `text` once per `id`. One answer can span several lines, each with its own ID. |
| `assistant_delta` | Optional fragments of the same line. The final text includes this prefix, so avoid speaking it twice. |

Treat IDs as opaque. Each run gets a fresh random prefix. Keep reading while
audio plays. If the output queue fills, Inkfall can drop deltas and reports
the count on exit. It exits with an error if it loses a completed line or
the pipe breaks.

### Speech timing

A long answer can start playing while Skydive draws the next line. Inkfall
waits for each line to be complete because the early fragments in a live
trace didn’t match the start of the displayed text. It emits deltas only
when they match a prefix of the finished line.

The default `--mode complete` speaks each line once. Only `say` supports
`--mode stream`, which can split verified fragments into sentences. That
option doesn’t make text arrive earlier. Both cloud adapters stream
**audio** from completed lines.

## How it works

Skydive draws each reply with the same tools it uses to annotate your screen.
One of them, `text1`, draws a line of text. That’s why Inkfall can read the
words before they become pixels, and why it sometimes reads a label too.

[The capture code](inkfall.py) reads incoming WebRTC messages at
`TransceiverPeer.dataChannel:didReceiveMessageWithBuffer:`. It looks for an
entry like this in the `updates` array of a `computer.commands` event.

```json
{
  "command_id": "demo",
  "op": "ready",
  "command": {
    "type": "computer.ink",
    "tool": "text1",
    "text": "The landing zone is clear."
  }
}
```

Inkfall sends `command.text` to the adapter. It keeps no reply log by default.

At a breakpoint, Inkfall copies at most 256 KiB of event bytes and resumes
Skydive before parsing JSON or writing to an adapter. A bounded, ordered
worker handles parsing and output. Raw-queue overflow or a failed drain makes
capture exit nonzero; malformed or unrelated packets can be ignored. The
watchdog confirms it is armed before LLDB attaches and exits when the tap ends.

<details>
<summary><strong>Why only one Skydive build?</strong></summary>

An app update can move the breakpoint or change the buffer layout. Before
attaching, Inkfall checks the build, Skydive commit
`9e02b9abfd07fe04508ab8e1376fb203496cfede`, and SHA-256 hashes of both
Skydive and LiveKitWebRTC. It checks the loaded image UUIDs before setting
the breakpoint. Selecting a PID still runs all of these checks.

</details>

<details>
<summary><strong>Inspect event timing without printing replies</strong></summary>

```sh
/usr/bin/python3 inkfall.py --unsafe-live --trace-updates > /dev/null
```

The trace writes up to 512 entries to stderr, including timestamps,
command states, text lengths, and prefix checks. Redirecting stdout discards
the normal reply stream. Press **Ctrl-C** when you’re done.

Use `--diagnose` for event names, `--diagnose-schema` for command fields,
or `--marker 'test phrase'` to find which fields contain a known phrase.
The marker itself is visible in process arguments.

</details>

## Verification

```sh
/usr/bin/python3 -m unittest discover -s tests
/usr/bin/python3 tests/test_mock.py
```

The second command exercises LLDB against a small test process. An early
prototype froze Skydive. In a live trial with the revised loop, the captured
text matched the on-screen reply, the local dry run counted one utterance,
and LLDB detached cleanly. A controlled voice steer produced two distinct
`spoken_summary` tasks before the shorter drawing. A separate live voice
request emitted `request_started` followed by response events. Local speech
cancellation passes silent fake-process tests; audible interruption during a
live Skydive session remains unverified.

For the pause-reduction path, a mock target completed nine events even when
JSON parsing or both output sinks were stalled. Its measured breakpoint
handling maximum was below 6 ms in each case. One bounded Skydive run handled
51 events with a 5.733 ms maximum and a 1 ms p95 histogram upper bound;
the attach-to-initial-resume lower bound was 15.130 ms. These are host-side
measurements from event handling through `Continue()` returning. They exclude
LLDB event-delivery delay and do not measure full app latency. The user
reported no noticeable slowdown in that run.
