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
A dry run skips both audio and API calls.

## Write a caption adapter

Start with a terminal that prints complete lines. Save this as
`captions.py` in a scratch directory. You can replace `print` with
your own display or speech queue later.

```python
import json
import sys

seen = set()
for line in sys.stdin:
    event = json.loads(line)
    if event["type"] != "assistant_response" or event["id"] in seen:
        continue
    seen.add(event["id"])
    print(event["text"], flush=True)
```

Try this in the same directory. The fragment and completed line share an
ID, and the last event repeats the completion. You should see just
`Open System Settings.` once.

```sh
/usr/bin/python3 captions.py <<'JSONL'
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
./run.sh --unsafe-live --pipe | /usr/bin/python3 /path/to/captions.py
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
| `assistant_delta` | Optional fragment of the completed line. All fragments together form a prefix of the final text. | Ignore these for whole-line playback. If you use them, speak only the remaining suffix at completion. |

Treat IDs as opaque. Each run has a new random prefix. Task IDs and line IDs
are separate. A line carries no reference to a task, so you can’t group an
entire answer reliably by its ID.

### What streams, and when

Skydive can send fragments before a line is ready. In live tests those
fragments sometimes differed from the words it drew. Inkfall buffers them
until the completed command confirms a matching prefix.

- **Whole lines** are the default. The first can play while the next is
  still being drawn.
- **Sentence chunks** are available with `--tts say --mode stream`.
  Splitting a verified line changes phrasing and queueing. It doesn’t make
  the text available sooner.
- **ElevenLabs** receives a whole line and [streams audio](https://elevenlabs.io/docs/api-reference/text-to-speech/stream)
  back as it’s generated.

### Interruption and backpressure

Keep reading events during playback. Otherwise a new request has to wait
behind the speech it was supposed to interrupt. Both adapters enable
barge-in by default. A custom adapter can ignore `request_started`.

The capture helper always discards unfinished commands when Skydive registers
a new request. Turning off barge-in preserves active and queued speech. It
can’t recover a discarded draft. A command first seen after the new request
could still belong to the previous answer.

If the output queue fills, Inkfall may drop optional fragments and reports
the count on exit. Check the received prefix against the final text before
removing it. Inkfall exits with an error if it loses a completed line or
a request event, or if the output pipe breaks.

See the [macOS adapter](../adapters/say/speak.py) for sentence buffering and
the [ElevenLabs adapter](../adapters/elevenlabs/ElevenLabsStream.swift) for
streamed PCM playback and cancellation.
