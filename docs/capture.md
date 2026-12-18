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

[The capture helper](../inkfall.py) waits for `ready` and sends
`command.text` to the [adapter](adapters.md). If Skydive draws an annotation
with the same command, Inkfall can’t distinguish it from a line of the
answer. It has no view of the underlying screen.

## Check a build without attaching

```sh
/usr/bin/python3 inkfall.py --discover /Applications/ChatGPT.app/Contents/Resources/Skydive.app
```

The report includes file hashes, image UUIDs, and the two discovered
addresses. Look for `signatures_verified` and `hooks_verified`. Offline
discovery leaves `runtime_events` set to `unchecked`. An app version
number alone tells you very little about compatibility.

### What happens when you connect

1. **Before attachment**, [verification](../verification.py) checks the
   Developer ID signatures, OpenAI team ID and identifiers of Skydive and
   LiveKitWebRTC. [Discovery](../discovery.py) inspects the arm64 code
   and Objective-C metadata using Xcode’s `dyld_info`. Inkfall requires
   one matching receive call and one matching dispatch site in
   `-[LKRTCDataBuffer data]`. It checks that the selected process maps
   those same files. Any failure here prevents attachment.
2. **Before the first breakpoint**, Inkfall checks the loaded image
   paths and UUIDs against the inspected files.
3. **Before the first output**, the [event validator](../event_validation.py)
   requires a recognized task or a complete `text1` command. Inkfall
   detaches with an error if neither arrives within 120 seconds or 256
   messages. It validates subsequent batches too. One malformed update
   rejects the whole batch and ends capture.

### Why the debugger pauses

> [!WARNING]
> An early prototype froze Skydive. LLDB can still stall. A separate
> [watchdog](../watchdog.py) intervenes after five seconds of continuous
> suspension. Shorter pauses are possible.

When Skydive asks LiveKit for an incoming WebRTC buffer, LiveKit prepares
the pointer and length for `+[NSData dataWithBytes:length:]`. At that
specific call site, Inkfall checks the return address against Skydive’s
receive path. It skips other callers and messages larger than 256 KiB.

While Skydive is stopped, Inkfall copies the bytes in one read and requests
resume. An ordered worker then parses the JSON and assembles lines. If the
worker queue overflows or fails to drain, capture ends with an error.
[Measurements and live test history](../RELEASE_NOTES.md#validation) cover
one Skydive build.

## What runs on your Mac

The [Swift CLI](../cmd/inkfall/Main.swift) launches the capture helper with
Xcode’s LLDB Python bindings. In terminal mode, an anonymous pipe connects it
directly to the selected speech adapter. `--pipe` exposes that same output
on stdout.

The [menu app](../menu/InkfallApp.swift) watches the list of running
applications. When you connect, it starts a private [Swift service](../cmd/inkfall/Session.swift)
for the selected PID. The app sends settings over stdin and receives status
over stdout. No socket, login item, or system service is installed.

Changing voices replaces only the speech process. Changing barge-in controls
whether new requests reach the player. **Stop Speaking** stops the player
and skips lines until the next request. Closing the control pipe tells the
service to stop audio and detach.

## Troubleshooting

| Symptom | What to check |
| --- | --- |
| Connect is unavailable | Open Skydive first. If several copies are running, choose the matching PID. In Terminal, use `pgrep -x Skydive` and `--pid PID`. |
| The build can’t find LLDB | Run `xcode-select -p`. Inkfall needs the full Xcode developer directory and its LLDB Python package. |
| Connection fails after an update | Run the offline check above. If it passes, disconnect the menu and try `./run.sh --unsafe-live --dry-run` for diagnostics. Live capture still attaches in this mode. |
| Listening ends before a reply | Ask a new question within two minutes of connecting. An unsupported event format can also end capture. |
| A voice stays silent | Check the selected voice with `say -v '?'` and try the [offline sample](adapters.md#try-a-line-without-skydive). A muted session waits for the next request. |
| Rebuilding the menu app fails | Quit Inkfall first, then run `./menu.sh --build`. The script protects a running or unverified bundle from replacement. |

<details>
<summary>Inspect event timing without printing replies</summary>

```sh
/usr/bin/python3 inkfall.py --unsafe-live --trace-updates > /dev/null
```

The trace writes up to 512 entries to stderr, including timestamps, command
states, text lengths, and prefix checks. Press **Ctrl-C** when done.
Use `--diagnose` for event names or `--diagnose-schema` for command fields.
The `--marker` option can locate a known test phrase. The phrase is visible
in process arguments, so use only non-sensitive test text.

</details>

## Verification

Run from the repository root with full Xcode selected. Start with the
[offline build and unit tests](../CONTRIBUTING.md#build-and-test).

```sh
./menu.sh --build
/usr/bin/codesign --verify --deep --strict .build/Inkfall.app
/usr/bin/python3 -m unittest discover -s tests
```

Run the debugger fixtures separately. The first starts a small test
program and checks capture, resume, backpressure and detach. The second
also requires the LiveKit framework bundled with ChatGPT in
`/Applications/ChatGPT.app`.

```sh
/usr/bin/python3 tests/test_mock.py
/usr/bin/python3 tests/test_getter_integration.py
```

Both fixtures attach LLDB only to their own test processes. They verify
the debugger path independently of live Skydive replies and audible
playback. The local app build is ad hoc signed for testing on your Mac.
