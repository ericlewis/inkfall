[Inkfall](../README.md) / How it works

# How Inkfall reads a reply

Skydive sends a drawing command for each line of text. The part Inkfall
needs is a string inside a `computer.commands` update. Here’s a shortened
example.

```json
{
  "command_id": "demo",
  "op": "ready",
  "command": {
    "type": "computer.ink",
    "tool": "text1",
    "text": "Open System Settings."
  }
}
```

[The event processor](../Sources/InkfallCaptureCore/Events.swift) normally waits for `ready` and sends
`command.text` to the [adapter](adapters.md). If Skydive draws an annotation
with the same command, Inkfall can’t distinguish it from a line of the
answer. It has no view of the underlying screen.

## Check a build without attaching

```sh
./run.sh --discover /Applications/ChatGPT.app/Contents/Resources/Skydive.app
```

The report includes file hashes, image UUIDs and two offsets. The
`getter_offset` is relative to LiveKitWebRTC and `caller_offset` is
relative to Skydive. Inkfall resolves each against its loaded image.
Look for `signatures_verified` and `hooks_verified`. The separate
`voice_meter_verified` field reports whether the optional orb pattern
matched. A missing match leaves request-based stops available. Offline
discovery leaves `runtime_events` set to `unchecked`. An app version
number alone tells you very little about compatibility.

To compare an update, run `--discover` on both copies of `Skydive.app`.
Compare the app hashes to confirm the builds differ. Offsets can move
between builds. If ChatGPT runs Skydive from a separate folder, check that
copy after the update too. The [LiveKit fixture](#verification) can test
the new framework with synthetic replies before you install the update.

### What happens when you connect

1. **Before attachment**, [verification](../Sources/InkfallCaptureCore/Verification.swift) checks the
   Developer ID signatures, OpenAI team ID and identifiers of Skydive and
   LiveKitWebRTC. [Discovery](../Sources/InkfallCaptureCore/Discovery.swift) inspects the arm64 code
   and Objective-C metadata using `xcrun dyld_info`. Inkfall requires
   one matching receive call and one matching dispatch site in
   `-[LKRTCDataBuffer data]`. It checks that the selected process maps
   those same files. Any failure here prevents attachment.
2. **Before the first breakpoint**, Inkfall checks the loaded image
   paths and UUIDs against the inspected files.
3. **Before the first output**, the [event validator](../Sources/InkfallCaptureCore/Events.swift)
   requires a recognized task or a complete `text1` command. Inkfall
   detaches with an error if neither arrives within 120 seconds or 256
   messages. It validates subsequent batches too. One malformed update
   rejects the whole batch and ends capture.

### Why the debugger pauses

> [!WARNING]
> An early prototype froze Skydive. LLDB can still stall. A separate
> [watchdog](../Sources/InkfallWatchdog/StallWatch.swift) intervenes after five seconds of
> suspension or missing debugger progress. Shorter pauses are possible.

When Skydive asks LiveKit for an incoming WebRTC buffer, LiveKit prepares
the pointer and length for `+[NSData dataWithBytes:length:]`. At that
specific call site, Inkfall checks the return address against Skydive’s
receive path. It skips other callers and messages larger than 256 KiB.

While Skydive is stopped, Inkfall copies the bytes in one read and requests
resume. An ordered worker then parses the JSON and assembles lines. If the
worker queue overflows or fails to drain, capture ends with an error.
[Validation results](../RELEASE_NOTES.md#live-capture-after-a-skydive-update)
cover offline discovery and live reply capture on two signed Skydive builds.

macOS can suspend a task for a breakpoint without flagging the process as
stopped. The debugger loop signals the watchdog after resuming and during
idle periods when the target is running. If progress stops, the watchdog
asks the capture helper to detach. If the helper remains stuck for another
second, the watchdog terminates the helper. It never signals Skydive.

## What runs on your Mac

The [Swift CLI](../Sources/InkfallCLI/CLI.swift) launches a separate Swift helper.
It calls LLDB’s public SB API directly through Swift C++ interoperability.
The [headers](../vendor/lldb/README.md) are build inputs. Apple’s developer
tools supply the LLDB framework, which loads its own Python runtime. Inkfall ships no
Python scripts and needs no separate Python installation.

In terminal mode, an anonymous pipe connects the capture helper
directly to the selected speech adapter. `--pipe` exposes that same output
on stdout.

The [menu app](../Sources/InkfallMenu/InkfallApp.swift) uses the
[workspace monitor](../Sources/InkfallMenu/SkydiveMonitor.swift) to detect when Skydive
opens or quits. When you first connect with a restored ElevenLabs voice,
the menu retrieves the key from Keychain before starting capture. It
reuses that key in memory while ElevenLabs stays selected. If Keychain
access fails, Inkfall uses the configured macOS fallback or stays
disconnected if fallback is off.
Once the player is ready to configure, the app starts a private [Swift service](../Sources/InkfallCLI/Session.swift)
for the selected PID. The app sends settings over stdin and receives status
over stdout. No listening port, login item or system service is installed.

Built-in players report when playback starts and stops. Inkfall uses these
signals to prevent voice previews from overlapping replies. The service
discards drop-in stdout, so a drop-in cannot report playback over that
channel.

For [Voice barge-in](mic-barge-in.md), the service checks that the player
is using verified headphones. The macOS player includes its `say` child’s
PID in the private start message so the service checks the process that
produces sound. Other built-ins play directly. The service sends a playback
token over a private pipe to the existing capture helper. The helper checks
Skydive’s speaking flag and sends a confirmed stop back in order with
ordinary requests. The service consumes this message locally. The public
JSON Lines stream and voice adapters receive no activity data.

Each command on the private pipe is a 64-bit little-endian value. A
nonzero value is the arming time in monotonic nanoseconds. Zero
disarms the meter. At each debugger stop, the helper applies the newest
queued command before reading the flag. An invalid stream or more than
32 pending commands disables the meter. The menu receives
`voice_unavailable` and continues using request events.

A confirmed stop has type `voice_stop`, a `playback` token and a `time`
on the same monotonic clock. The service checks the token and the output
route again and rejects stops at least 500 ms old. If the queue is full the helper can
drop this hint. A new request still interrupts through the normal path.

Changing voices replaces only the speech process. Changing barge-in controls
whether new requests reach the player. **Stop Speaking** stops the player
and skips lines until the next request. Closing the control pipe tells the
service to stop audio and detach.

If the selected player fails, the service can start a fallback macOS
voice on the existing capture connection. It drops pending audio and
never forwards the cloud key to the fallback. This does not retry a
failed capture or bypass any attachment checks.

## Developer tools

Install Apple’s [Command Line Tools](https://developer.apple.com/documentation/xcode/installing-the-command-line-tools)
with `xcode-select --install` or use full Xcode. Live capture needs
`LLDB.framework`, its matching `debugserver`, and `dyld_info` for offline
discovery. Inkfall doesn’t bundle those components. Only the capture
helper links LLDB. You can run the prebuilt CLI’s `--stdin` and
`--list-engines` modes without installing developer tools. Building the
menu app from source requires full Xcode.

The v0.2.0 ZIP targets macOS 27 on Apple silicon. Its capture helper looks
for LLDB in `/Applications/Xcode.app/Contents/SharedFrameworks` first and
`/Library/Developer/CommandLineTools/Library/PrivateFrameworks` second.
The v0.1.1 ZIP checks the same locations in reverse order.

Source builds from `main` target macOS 26.0 on Apple silicon.
[Package.swift](../Package.swift) puts the selected toolchain first.
A build made with a custom Xcode location uses that location for its
Xcode path. Xcode can build an Intel slice of a package dependency even
when building an Apple silicon app. Only the ARM64 slice imports
[`LLDBPublic`](../Sources/InkfallCaptureLLDB/module.modulemap) and links
LLDB. Inkfall packages only that slice. Intel Macs remain unsupported.

Check `xcode-select -p`, `xcrun --find dyld_info` and `xcrun lldb --version`
if capture fails to start. The original v0.1.0 release predates the second
search path.

## Measure early sentences

This opt-in experiment compares three ways of reading a draft without
starting a player. **Raw** uses only the appended fragments. **After colon**
uses the portion after the first `:`. **Reconstructed** starts at
`begin.preview.text` and adds each subsequent `delta.append` for the text
field. It uses the same sentence detector as [early playback](adapters.md#experimental-early-sentences).

Disconnect the menu app first. The same LLDB pause warning applies.
Run from the repository root. The command writes **only measurement
records** to stdout. It launches no voice adapter.

```sh
./run.sh --unsafe-live --study-sentences > sentence-study.jsonl
```

Ask Skydive for 30–50 varied replies. Include short answers, paragraphs,
numbered instructions, times and decimals, quotations, URLs and a few
interrupted requests. Keep a separate count of actual replies. Skydive
can emit several commands per answer or several tasks per spoken request.
Press **Ctrl-C** to detach and write the summary. Inspect it with `jq`.

```sh
jq 'select(.type == "sentence_study_summary")' sentence-study.jsonl
```

Each `sentence_study_command` row has run-local numbers, the outcome, and
separate `raw`, `after_colon` and `reconstructed` measurements. The study keeps bounded
draft prefixes in memory. Output omits prompts, text, headers, wire IDs and
content hashes.

| Field | How to read it |
| --- | --- |
| `early_matches` | A complete candidate sentence was an exact UTF-8 prefix of the finished line. |
| `reconstructed.draft_matches` | The entire draft, including any unfinished sentence, matched the start of the final line. |
| `reconstructed.released_matches` | All detected sentences together matched the start of the final line. Absent when there was no sentence to compare. |
| `reconstructed.sentences` | Number of sentence boundaries. The summary counts the first candidate once per command. |
| `lead_ms` | Time from observing the candidate boundary to observing `ready`. Timestamps come from the debugger thread after resume. Updates in one stop share a timestamp and provide no measured lead. |
| `early_corrections`, `early_other_tool` | A candidate differed from the finished line or came from a non-reply command. Both would risk speaking the wrong words. |
| `cancelled`, `superseded`, `restarted`, `unfinished` | A candidate existed but could not be confirmed against a final line. |
| `truncated_commands`, `skipped_updates` | Measurement limits were reached. Treat those samples as incomplete. |

The detector requires following whitespace after ASCII sentence punctuation
and checks common abbreviations. It can still misidentify sentence boundaries.
Mean and maximum lead cover early matches only. The study measures text
availability. Measuring time to first playable audio requires a separate
renderer test. The menu and default CLI playback still wait for `ready`.

## Troubleshooting

| Symptom | What to check |
| --- | --- |
| Connect is unavailable | Open Skydive first. If several copies are running, choose the matching PID. In Terminal, use `pgrep -x Skydive` and `--pid PID`. |
| The build can’t find LLDB | Check the [developer tools](#developer-tools). If you switched toolchains, quit Inkfall and rebuild with `./menu.sh --build` or the [Inkfall App scheme](../CONTRIBUTING.md#open-in-xcode). |
| Connection fails after an update | Run the offline check above. If it passes, disconnect the menu and try `./run.sh --unsafe-live --dry-run` for diagnostics. Live capture still attaches in this mode. |
| Listening ends before a reply | Reconnect and ask a question right away. Background messages count toward the 256-message startup limit, which can arrive before the two-minute deadline. An unsupported event format can also end capture. |
| A voice stays silent | Check the selected voice with `say -v '?'` and try the [offline sample](adapters.md#try-a-line-without-skydive). A muted session waits for the next request. |
| Rebuilding the menu app fails | Quit Inkfall first, then run `./menu.sh --build`. The script protects a running or unverified bundle from replacement. |

<details>
<summary>Inspect event timing without printing replies</summary>

```sh
./run.sh --help > /dev/null  # Stage the capture helper without attaching.
.build/InkfallCapture --unsafe-live --trace-updates > /dev/null
```

The trace writes up to 512 entries to stderr, including timestamps, command
states, text lengths, and prefix checks. Press **Ctrl-C** when done. If
the trace exceeds that limit, the helper reports truncation and returns
a nonzero exit status on shutdown.
Use `--diagnose` for event names or `--diagnose-schema` for command fields.
The `--marker` option can locate a known test phrase. The phrase is visible
in process arguments, so use only non-sensitive test text.

</details>

## Verification

Run the [offline checks](../CONTRIBUTING.md#build-and-test) from the
repository root with Command Line Tools or Xcode selected.

```sh
swift test
./adapters/cloud/test.sh
```

With full Xcode selected, you can also verify the signed menu app.

```sh
./menu.sh --build
/usr/bin/codesign --verify --deep --strict .build/Inkfall.app
```

Run the debugger fixtures separately in the default debug configuration.
Release builds omit the test hooks. The first command starts a small test
program and checks capture, resume, backpressure and detach. It deliberately
stalls that test process for five seconds to verify recovery. The second
uses the LiveKit framework inside `/Applications/ChatGPT.app` by default.

```sh
swift run InkfallDebuggerTests
swift run InkfallDebuggerTests livekit
```

To test another signed bundle, pass the path to the inner `Skydive.app`.

```sh
swift run InkfallDebuggerTests livekit --app "/path/to/Skydive.app"
```

The runner verifies the app and framework before loading LiveKit in a
disposable child. LLDB attaches only to that child. The fixture checks
synthetic replies, caller filtering, payload limits and resume after
detach. It never launches Skydive or plays audio. Only a live request
can confirm the installed version still sends compatible reply events.
