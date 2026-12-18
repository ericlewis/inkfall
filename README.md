<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/inkfall-dark.webp">
    <source media="(prefers-color-scheme: light)" srcset="assets/inkfall-light.webp">
    <img src="assets/inkfall-light.webp" alt="Inkfall" width="100%">
  </picture>
</h1>

<p align="center">
  <strong>Skydive replies, out loud or on <code>stdout</code>.</strong>
</p>

<p align="center">
  <a href="#quick-start">Quick start</a> ·
  <a href="#use-the-pipe">Use the pipe</a> ·
  <a href="#realtime-voice">Realtime voice</a> ·
  <a href="#how-it-works">How it works</a>
</p>

Tucked between Skydive’s pens and eraser is an ink tool called `text1`.
That’s how Skydive writes a reply on your screen.

Inkfall reads the string in that drawing command before it becomes pixels.
By default, your Mac reads it aloud. Add `--pipe` and you get JSON Lines.
No screenshots, OCR, or changes to Skydive.app.

```console
$ ./run.sh --unsafe-live --pipe
listening to Skydive PID 59267
{"type": "assistant_response", "id": "…-s1-c1", "text": "The landing zone is clear."}
```

*Example with the ID shortened. Only the JSON goes to stdout.*

## Quick start

You’ll need an **Apple silicon Mac**, **full Xcode** selected with
`xcode-select`, and **Skydive 26.1214.1002552**. Local speech uses the
built-in macOS `say` command.

> [!WARNING]
> Live capture is experimental. Inkfall uses an LLDB breakpoint that pauses
> Skydive while it copies each event. An independent watchdog terminates the
> tap if Skydive remains stopped for five seconds. A stalled debugger can
> still interrupt the app until that safeguard acts.

Open Skydive, then run this from the repository root.

```sh
./run.sh --unsafe-live
```

When you see `listening to Skydive PID …`, ask Skydive a question.
**Ctrl-C** stops Inkfall and detaches the debugger. Speaking over a reply
does not stop playback at the first syllable. When Skydive registers a new
typed or spoken request, the local `say` adapter stops its active utterance
and clears queued speech. This is a request-submission boundary, not
microphone-onset detection; the Realtime adapter does not yet interrupt.
Inkfall also suppresses drawing commands already active at that boundary.
A command that begins afterward has no task ID, so late text from the old
request could still be spoken.

| Task | Command |
| --- | --- |
| List installed voices | `say -v '?'` |
| Pick a voice | `./run.sh --unsafe-live --voice Samantha` |
| Count utterances silently | `./run.sh --unsafe-live --dry-run` |
| Find running Skydive processes | `pgrep -x Skydive` |
| Select one process by its ID | `./run.sh --unsafe-live --pid PID` |

<details>
<summary><strong>Try the speaker without opening Skydive</strong></summary>

Send one sample event straight to [the local speaker](speak.py).

```sh
echo '{"type":"assistant_response","id":"demo","text":"The landing zone is clear."}' |
  /usr/bin/python3 speak.py --dry-run
```

This counts one utterance without attaching a debugger or playing audio.
Remove `--dry-run` to hear it. A dry run through `run.sh` still attaches to Skydive.

</details>

## Use the pipe

**One answer can span several drawing commands.** Inkfall can pass the first
completed line to a speaker while Skydive draws the rest. Skydive also uses
`text1` for labels, so those come through too.

To see just the words in your terminal, filter the stream with `jq`.

```sh
./run.sh --unsafe-live --pipe |
  jq --unbuffered -r 'select(.type == "assistant_response") | .text'
```

To build your own voice adapter, start with the launcher’s local pipeline.

```sh
set -o pipefail
./run.sh --unsafe-live --pipe | /usr/bin/python3 speak.py --mode complete
```

Replace the right side with any program that reads stdin. You’ll get one
JSON object per line, with newlines in `text` escaped. Diagnostics go to stderr.

| Event | How to use it |
| --- | --- |
| `assistant_response` | Read `text` once per `id`. It contains the full string for one completed command. Most adapters only need this event. |
| `assistant_delta` | Optionally accumulate fragments for the same `id`. The final string includes that prefix, so avoid speaking it twice. |
| `request_started` | Text-free control event with `id` and `source` (`typed` or `spoken_summary`). Stop older playback and clear its queue. |

Treat IDs as opaque. Each run gets a fresh random prefix. Keep reading while
audio plays. If the queue fills, Inkfall can drop deltas and will report
the count on exit. It exits with an error if it loses a completed response
or the pipe breaks.

### When does speech start?

Skydive sends early `append` chunks, but in a live trace they didn’t match
the start of the displayed line. Inkfall waits for `ready` and only emits
deltas when the joined fragments match a prefix of the completed text.

Local `--mode stream` can split those verified fragments into sentences.
It doesn’t make text arrive earlier. The default `--mode complete` speaks
each completed command as one utterance.

## Realtime voice

The optional [Realtime adapter](adapters/realtime/RealtimeSpeaker.swift)
sends completed text, **including matching labels**, to OpenAI. It uses
`OPENAI_API_KEY` from your environment. [API usage is billed separately](https://developers.openai.com/api/docs/quickstart).

```sh
./run.sh --unsafe-live --tts realtime --voice marin
```

The launcher builds the Swift adapter into `.build/` on first use.
It supports complete mode only and streams audio from `gpt-realtime-2.1-mini`.
The adapter checks the [generated transcript](https://developers.openai.com/api/docs/guides/realtime-conversations)
for wording changes, though a match can’t guarantee verbatim playback.
It does not currently stop playback on `request_started`.

Add `--dry-run` to prepare requests without a key, API calls, or sound.
The launcher still attaches to Skydive. Live Realtime playback is unverified.

## How it works

```mermaid
flowchart LR
    A["text1 command"] --> B["Skydive draws the line"]
    A --> C["Inkfall reads the string"]
    C --> D["JSON Lines"]
    D --> E["Local speaker"]
    D --> F["Your program"]
    D --> G["Realtime adapter"]
```

[Inkfall](inkfall.py) reads incoming WebRTC messages at
`TransceiverPeer.dataChannel:didReceiveMessageWithBuffer:`. Inside a
`computer.commands` event, it looks for an entry like this in the `updates` array.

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

That `text` field is the string you saw in the terminal. Inkfall keeps no
reply log by default.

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
