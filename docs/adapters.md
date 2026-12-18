[Inkfall](../README.md) / Build an adapter

# Build an adapter

A voice adapter is a program that reads JSON Lines from standard input.
You can write one in any language. The smallest useful adapter handles just
`assistant_response` and prints each line once.

## Try a line without Skydive

Run the examples from the repository root. This one checks the local speech
adapter without playing audio or attaching to anything.

```sh
echo '{"type":"assistant_response","id":"c1","text":"Select Sound in the sidebar."}' |
  ./run.sh --stdin --dry-run
```

The diagnostic should show `accepted 1 utterance`. Remove `--dry-run` to
hear the line, or add `--tts elevenlabs` to test cloud request preparation.
These dry runs skip playback and API calls.

To test the optional [Voca engine](../adapters/voca/README.md) after
installation, run the following. Its dry run synthesizes speech locally
and reports how many chunks it produced without playing them.

```sh
./run.sh --list-engines
echo '{"type":"assistant_response","id":"c1","text":"Select Sound in the sidebar."}' |
  ./run.sh --stdin --tts voca --model tiny --voice a000 --speed 1.1 --dry-run
```

## Install a drop-in adapter

For ready-made profiles, see the [OpenAI, OpenRouter and Hugging Face
adapters](../adapters/cloud/README.md). Their guide covers the standalone
player, installation in a temporary directory and provider-specific keys.

Choose **Voice → Open Adapters Folder…** to create and open the folder.
The CLI prints its path with `./run.sh --adapter-dir`. Put each adapter
in its own directory with a JSON manifest and an executable named `speak`.
Inkfall reads the directory when you open the menu, list engines, or
select an adapter.

```text
~/Library/Application Support/Inkfall/Adapters/
└── studio/
    ├── adapter.json
    └── speak
```

Discovery reads metadata without launching third-party programs. Inkfall
remembers the selected adapter and its options across launches. If you
enable **Auto-connect**, an unchanged player can start automatically
when Inkfall reconnects to Skydive.

The CLI and menu use the adapter’s ID for lookup. For example, the built-in
voice labeled **macOS** has the ID `say`. Use `--tts say` on the command line.
When you omit `--model` or `--voice`, a catalog-backed player receives the
first entry in that list. If it declares no voices, Inkfall omits `--voice`.

To uninstall an adapter, move its folder out and reopen the menu. A change
to the install location, manifest or `speak` file metadata invalidates the
saved selection. Check the updated player and reselect it under **Voice**.

> [!IMPORTANT]
> Only select adapters you trust. A player is an executable running under
> your account. It receives your reply text and could store or transmit it.
> Inkfall passes a minimal environment and never provides its ElevenLabs
> credentials to drop-ins. A dry run still executes the selected player.

### Try discovery without speech

This example creates a disposable adapter that prints its arguments and
copies its input to the terminal. The environment override lasts only
inside the subshell. The example leaves your installed players alone.

```sh
(
  set -eu
  export INKFALL_ADAPTER_DIR="$(mktemp -d)"
  dir="$INKFALL_ADAPTER_DIR/echo-test"
  mkdir "$dir"
  echo '{"version":1,"id":"echo-test","name":"Echo Test","voices":[{"id":"one","name":"One"}]}' > "$dir/adapter.json"
  printf '%s\n' '#!/bin/sh' 'echo "$@"' 'cat' > "$dir/speak"
  chmod +x "$dir/speak"
  ./run.sh --list-engines
  echo '{"type":"assistant_response","id":"c1","text":"Hello."}' |
    ./run.sh --stdin --tts echo-test
)
```

You should see `--voice one` followed by the unchanged JSON line.
For your own player, use a compiled executable or a script with an
absolute interpreter path. Inkfall supplies `PATH=/usr/bin:/bin:/usr/sbin:/sbin`
and passes through `HOME`, `LANG` and `TMPDIR` when available. Resolve
resources relative to the executable. The menu discards player stdout.

### Describe voices and options

A minimal `adapter.json` needs `version`, `id` and `name`. The ID must match
the folder. Use up to 48 lowercase ASCII letters, digits or hyphens, starting
with a letter. Inkfall reserves built-in IDs and `none`. Keep the manifest
within 128 KiB. Use regular files and directories without symlinks.
Unknown top-level keys cause Inkfall to skip the adapter.

```json
{
  "version": 1,
  "id": "studio",
  "name": "Studio",
  "models": [{"id": "small", "name": "Small"}],
  "voices": [{"id": "riley", "name": "Riley"}, {"id": "kai", "name": "Kai"}],
  "speed": {"min": 0.8, "max": 1.5},
  "features": ["dry-run", "barge-in", "stream"],
  "options": [
    {"id": "tone", "name": "Tone", "choices": [
      {"id": "warm", "name": "Warm"}, {"id": "clear", "name": "Clear"}
    ]}
  ]
}
```

Inkfall reads the lists in order and uses the first choice as the default.
Omit lists that don’t apply. Each list of models, voices or option choices
can contain up to 512 entries. Each ID must be unique within its list and
contain up to 96 ASCII letters, digits, dots, hyphens or underscores,
starting with a letter or digit. Names must be nonblank, contain no control
characters and fit within 64 characters.

| Declaration | Arguments passed to `speak` |
| --- | --- |
| `models`, `voices` | `--model ID` and `--voice ID` for declared lists. All models share the same voices. |
| `speed` | `--speed RATE` when requested. Use distinct lower and upper bounds in tenths within 0.1–5.0. The range must include 1.0. |
| `options` | One `--option ID=VALUE` per setting, including defaults. Declare up to eight uniquely named IDs using the adapter ID rules. Each option needs at least one choice. |
| `stream` | `--mode complete` by default, or `--mode stream` to use validated fragments. |
| `barge-in` | Interrupt on `request_started` unless given `--no-barge-in`. |
| `dry-run` | Accept `--dry-run` to skip playback and remote API calls. |

With the Studio manifest above and a compatible executable installed,
choose **Voice → Drop-in Adapters → Studio (studio) → Small → Kai (kai)**,
then **Options → Configure → Tone**. The equivalent CLI example follows.
Inkfall rejects unsupported choices before launching the player.

```sh
./run.sh --list-engines
./run.sh --list-engines --json
echo '{"type":"assistant_response","id":"one","text":"Hello."}' |
  ./run.sh --stdin --tts studio --voice kai --option tone=clear --dry-run
```

The JSON listing includes `installed`, `source` and `manifest` for each
engine. Inspect a built-in player directly with `.build/SaySpeaker --describe`,
`.build/ElevenLabsSpeaker --describe` or, after setup, `.build/voca/speak --describe`.
Inkfall never calls a drop-in to ask for metadata.
To test outside your usual folder, set `INKFALL_ADAPTER_DIR` to an absolute
path before launching the CLI or app. Inkfall rechecks each adapter in
the same folder where it discovered it, including when the caller supplies
a custom catalog. A changed revision or missing helper fails the check.

## Write a caption adapter

Start with a terminal that prints complete lines. Save this as
`captions.swift` in a scratch directory. You can replace the output with
your own display or speech queue later.

```swift
import Foundation

struct Event: Decodable {
    let type: String
    let id: String
    let text: String?
}

let decoder = JSONDecoder()
var seen = Set<String>()
while let line = readLine() {
    guard let event = try? decoder.decode(Event.self, from: Data(line.utf8)),
          event.type == "assistant_response", let text = event.text,
          seen.insert(event.id).inserted else { continue }
    try FileHandle.standardOutput.write(contentsOf: Data((text + "\n").utf8))
}
```

Try this in the same directory. The fragment and completed line share an
ID, and the last event repeats the completion. You should see just
`Open System Settings.` once.

```sh
xcrun swiftc captions.swift -o captions
./captions <<'JSONL'
{"type":"request_started","id":"q1","source":"typed"}
{"type":"assistant_delta","id":"c1","text":"Open "}
{"type":"assistant_response","id":"c1","text":"Open System Settings."}
{"type":"assistant_response","id":"c1","text":"Open System Settings."}
JSONL
```

For a long-running player, bound the history of completed IDs and
keep audio work off the input loop. For interruption support, handle
[request events](#interruption-and-backpressure) as well.

## Read live replies

> [!WARNING]
> `--unsafe-live` attaches LLDB and can freeze Skydive, even with
> `--dry-run`. Read the [capture notes](capture.md) first.

From the Inkfall repository, replace the path below with the path to your
adapter. `--pipe` writes one event per line to stdout. Diagnostics go to stderr.

```sh
./run.sh --unsafe-live --pipe | /path/to/captions
```

For a quick look at completed lines with `jq`, use this filter.

```sh
./run.sh --unsafe-live --pipe |
  jq --unbuffered -r 'select(.type == "assistant_response") | .text'
```

To hear the same feed, replace the filter with a voice adapter. Put
`--no-barge-in` on the **receiving** side to let queued lines finish.

```sh
set -o pipefail
./run.sh --unsafe-live --pipe | ./run.sh --stdin --no-barge-in
```

### Save a session

Redirect stdout to keep the text and request events without recording a
movie. This example creates a private temporary directory and prints the file
path. Anyone who can read that file can read the captured text.

```sh
if log_dir=$(mktemp -d)
then
  echo "$log_dir/replies.jsonl"
  ./run.sh --unsafe-live --pipe > "$log_dir/replies.jsonl"
fi
```

Press **Ctrl-C** to stop. Replay the file in the same shell with
`./run.sh --stdin --no-barge-in < "$log_dir/replies.jsonl"`. The file
preserves event order. Replay sends the events immediately, so keeping
barge-in on could skip most of the recording.

## Event reference

```jsonl
{"type":"request_started","id":"demo-q1","source":"typed"}
{"type":"assistant_delta","id":"demo-c1","text":"Open System Settings. "}
{"type":"assistant_response","id":"demo-c1","text":"Open System Settings. Choose Sound."}
```

| Event | Meaning | Player behavior |
| --- | --- | --- |
| `request_started` | Skydive registered a new `typed` or `spoken_summary` task. The event omits prompt text. | If barge-in is on, stop the current utterance and clear pending audio. |
| `assistant_response` | One completed drawing command. A reply can span several commands. | Speak `text` once per `id`. |
| `assistant_delta` | By default, a verified fragment of the completed line. [Early mode](#experimental-early-sentences) marks drafts with `"phase":"provisional"`. | Ignore fragments for whole-line playback. Otherwise, speak only the remaining suffix at completion. |
| `assistant_cancelled` | Early mode withdrew a provisional line. | Stop that ID, remove its queued speech and ignore late completions for it. |

Treat IDs as opaque. Each run has a new random prefix. Task IDs and line IDs
are separate. A line carries no reference to a task, so you can’t group an
entire answer reliably by its ID.

### What streams, and when

Skydive can send fragments before a line is ready. An append can start in
the middle of a word. By default, Inkfall buffers fragments until the
completed command confirms a matching prefix.

- **Whole lines** are the default. The first can play while the next is
  still being drawn.
- **Sentence chunks** are available with `--tts say --mode stream`.
  The adapter queues complete sentences from verified `assistant_delta`
  fragments, then speaks any remaining text from `assistant_response`.
  A line that arrives without fragments plays whole, even in stream mode.
- **ElevenLabs** receives a whole line and [streams audio](https://elevenlabs.io/docs/api-reference/text-to-speech/stream)
  back as it’s generated.
- **Voca** splits a completed line into chunks and synthesizes each one on
  your Mac. The model stays loaded between lines.
- **[Optional cloud players](../adapters/cloud/README.md#playback-and-tests)**
  accept whole lines or verified sentence chunks. Each chunk can incur
  a separate request. They ignore provisional deltas.

### Experimental early sentences

The CLI can send complete sentences before Skydive finalizes a line.
Use `./run.sh --unsafe-live --mode early` for local macOS speech, or add
`--pipe` for JSON Lines. To measure without playback or text output, run
the [silent study](capture.md#measure-early-sentences) instead.

This mode starts with the `text1` preview on a `begin` update. It joins
subsequent text deltas by command ID. It waits for whitespace after ASCII
sentence punctuation so a fragment ending in `3.` can still become `3.14`.
The menu's **Stream chunks** setting and regular `--mode stream` keep their
verified-line behavior.

```jsonl
{"type":"assistant_delta","phase":"provisional","id":"demo-c1","text":"The bell rang."}
{"type":"assistant_response","id":"demo-c1","text":"The bell rang. A boat appeared."}
```

Queue each provisional sentence once. The final response contains the
whole line, so speak only the suffix after the queued prefix. If Skydive
cancels or changes a released sentence, Inkfall sends
`{"type":"assistant_cancelled","id":"demo-c1"}`. Stop playback for that ID
and discard its queue. A correction gets a fresh ID. A new request still
uses `request_started`. Words already heard cannot be recalled.

This mode is available to macOS `say` and explicit JSONL consumers only.
For a two-process pipeline, select `--mode early` on both the capture and
`--stdin` sides. Treat provisional text as sensitive.

### Interruption and backpressure

Keep reading events during playback. Otherwise a new request has to wait
behind the speech it was supposed to interrupt. The built-in adapters enable
barge-in by default. A custom adapter can ignore `request_started`.

In the menu, Inkfall filters out request events when barge-in is disabled
or unsupported. In a CLI pipeline, the player receives the events and
must honor `--no-barge-in` if it advertises barge-in. The player also
receives optional deltas in complete mode and should ignore them.

**Voice barge-in** is available to built-in menu players on verified
headphones. The service handles the orb signal itself. Speakers, drop-ins
and unknown outputs use ordinary `request_started` events.

The capture helper always discards unfinished commands when Skydive registers
a new request. Turning off barge-in preserves active and queued speech. It
can’t recover a discarded draft. A command first seen after the new request
could still belong to the previous answer.

If the output queue fills, Inkfall may drop optional fragments and reports
the count on exit. Check the received prefix against the final text before
removing it. Inkfall exits with an error if it loses a completed line or
a request event, or if the output pipe breaks.

See the [macOS adapter](../adapters/say/SayStream.swift) for sentence buffering,
[Voca](../adapters/voca/VocaStream.swift) for discarding synthesis results
after an interruption, and [ElevenLabs](../adapters/elevenlabs/ElevenLabsStream.swift)
for streamed PCM playback and cancellation.
