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

**Hear Skydive’s replies on your Mac as they appear.**

Inkfall can start reading the first line while Skydive draws the rest.
Choose a built-in macOS voice for local playback, stream audio from
[ElevenLabs](#elevenlabs), or [connect your own speech engine](#build-an-adapter).
Both included adapters stop speaking and clear the queue when Skydive
registers a new spoken or typed request.

Skydive sends the words to a drawing tool called `text1`. Inkfall reads
that text directly and exposes it, along with interruption events, as
JSON Lines. It works without screenshots, OCR, or changes to Skydive.app.

## Quick start

You’ll need an Apple silicon Mac with full Xcode selected in `xcode-select`.
Open Skydive, then run Inkfall from the repository root. It
[checks compatibility](#check-a-skydive-build) automatically and uses
your Mac’s system voice by default. No API key is required for local speech.

> [!WARNING]
> Live capture is experimental. Inkfall uses an LLDB breakpoint that pauses
> Skydive while it copies each event. A stalled debugger can freeze the app.
> An independent watchdog terminates the tap if Skydive stays stopped for
> five seconds.

```sh
./run.sh --unsafe-live
```

When you see `listening to Skydive PID …`, ask Skydive a question within
two minutes. Inkfall checks the first task or completed line before
sending it to the speaker.

**Ctrl-C** stops Inkfall and detaches the debugger. If several copies are
running, use `pgrep -x Skydive` and select one with `--pid PID`.

## Voices

### macOS `say`

Inkfall uses [`say`](adapters/say/speak.py) by default. Speech runs locally
with your Mac’s system voice. Run `say -v '?'` to list installed voices,
then pick one by name.

```sh
./run.sh --unsafe-live --tts say --voice Samantha
```

### ElevenLabs

Set `ELEVENLABS_API_KEY` in your environment. Pass a voice ID with
`--voice` or set `ELEVENLABS_VOICE_ID`.

```sh
./run.sh --unsafe-live --tts elevenlabs --voice VOICE_ID
```

The [ElevenLabs adapter](adapters/elevenlabs/ElevenLabsStream.swift) sends
each completed line to ElevenLabs, including any labels Inkfall picks up.
API charges may apply. It uses `eleven_flash_v2_5` and plays
[streamed audio](https://elevenlabs.io/docs/api-reference/text-to-speech/stream)
as it arrives. The launcher builds the Swift adapter in `.build/` on first use.

To try either adapter without sound or API calls, add `--dry-run`.

### Changing your request

Both adapters stop playback and discard queued lines when Skydive registers
a new request. If you speak, that happens after Skydive processes what you said.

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

To test a voice with Skydive closed, send a sample line to the adapter.

```sh
echo '{"type":"assistant_response","id":"demo","text":"The landing zone is clear."}' |
  ./run.sh --stdin
```

A live request and reply look like this.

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
option doesn’t make text arrive earlier. ElevenLabs streams **audio** from
completed lines.

## How it works

Skydive draws each reply with the same tools it uses to annotate your screen.
One of them, `text1`, draws a line of text. That’s why Inkfall can read the
words before they become pixels, and why it sometimes reads a label too.

[Inkfall](inkfall.py) reads a WebRTC message when Skydive asks LiveKit for
the contents of an incoming data buffer. It looks for an entry like this
in the `updates` array of a `computer.commands` event.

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

[Discovery](discovery.py) runs before LLDB attaches. It uses Xcode’s
`dyld_info` and the arm64 instructions in the two binaries to locate the
receive path’s call to `data` and the final dispatch inside
`-[LKRTCDataBuffer data]`. If either site is missing or ambiguous, Inkfall
stops before attaching.

At the getter breakpoint, Inkfall checks the return address against the
receive path before reading any bytes. LiveKit has already prepared the
pointer and length for `+[NSData dataWithBytes:length:]`. Inkfall copies
up to 256 KiB in one read and resumes Skydive. It skips oversized messages
and other callers. An ordered worker parses the JSON after resume. If its
queue overflows or fails to drain, capture exits with an error.

### Check a Skydive build

Inkfall checks compatibility on every launch. A version number alone
neither enables nor blocks capture.

1. **Before attaching**, Inkfall verifies both Developer ID signatures,
   including OpenAI’s team ID and the expected app and framework identifiers.
   It checks for the event names it needs and resolves both call sites.
   It verifies the running PID and confirms that the process has those
   same files mapped. If any check fails, LLDB never attaches.
2. **Before setting the breakpoint**, Inkfall compares the loaded image
   paths and UUIDs with the files it just inspected.
3. **Before writing to the pipe**, Inkfall validates a typed or spoken
   task, or a completed `text1` command. It detaches with an error if it
   can’t confirm the stream within 120 seconds or 256 messages. It keeps
   validating later batches and rejects a malformed batch as a whole.

You can check the signatures and hook locations offline without launching
Skydive. This works with the copy bundled in ChatGPT.

```sh
/usr/bin/python3 inkfall.py --discover /Applications/ChatGPT.app/Contents/Resources/Skydive.app
```

The report includes the discovered addresses and file fingerprints.
`signatures_verified` and `hooks_verified` cover the checks on disk.
`runtime_events` stays `unchecked` in this mode. Live testing so far covers
Skydive 26.1214.1002552. A changed instruction sequence or message format
can still require an Inkfall update.

<details>
<summary><strong>Can Inkfall use Connection Log instead?</strong></summary>

The Connection Log window exposes formatted `text1` commands through
Accessibility, even when the drawing itself has no accessible text.
Minimizing the window emptied the accessible list in our test. We found no
equivalent reply stream in macOS unified logs.

In the inspected build, the only code path we found that starts Skydive’s
session JSONL writer requires **Save task recordings** and also sets up a
movie recorder. The log schema keeps command text but omits the tool name
and the task updates Inkfall uses for interruptions.

To save replies and interruption events without a movie, redirect Inkfall’s
own stream to a file. This still uses LLDB. The file contains reply text
and any matching labels. This example prints the path before capture starts.

```sh
if log_dir=$(mktemp -d)
then
  echo "$log_dir/replies.jsonl"
  ./run.sh --unsafe-live --pipe > "$log_dir/replies.jsonl"
fi
```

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

The ElevenLabs tests simulate streamed audio, interruptions, and service
errors. Live ElevenLabs playback remains unverified.

The second command exercises LLDB against a small test process. To check
caller filtering and message size limits using the installed LiveKit
framework, run `/usr/bin/python3 tests/test_getter_integration.py`. Both
tests attach only to their own synthetic processes.

An early prototype froze Skydive. In a live trial with the revised loop,
the captured text matched the on-screen reply, the local dry run counted one utterance,
and LLDB detached cleanly. A controlled voice steer produced two distinct
`spoken_summary` tasks before the shorter drawing. A separate live voice
request emitted `request_started` followed by response events.

In a live test with macOS `say`, the listener interrupted a story and asked
for “blue lantern.” Skydive registered the stop and the replacement as
separate spoken tasks. Inkfall stopped the active utterance and cleared
three queued lines. The listener heard “blue lantern” and the story stayed
silent.

The mock completed its callbacks with the parser blocked and with both
output streams blocked. In one live getter test, Inkfall received a spoken
request event and emitted “silver comet” once. Across 56 breakpoint stops,
the maximum measured time was 5.368 ms and the p95 upper bound was 1 ms.
Timing starts when Inkfall handles the stop and ends when `Continue()`
returns. It excludes LLDB event delivery and the time until the app actually
runs again.
