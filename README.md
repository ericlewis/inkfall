# Skydive response event tap (experimental)

This bridge reads Skydive's decrypted WebRTC data-channel events at
`TransceiverPeer dataChannel:didReceiveMessageWithBuffer:`. A controlled live
reply matched `computer.commands` → `updates[].command.text` with `op=ready`,
`command.type=computer.ink`, and `command.tool=text1`. The bridge emits that
text as an `assistant_response` JSON line. It uses no OCR, does not modify the
app bundle, and writes no response text to disk by default.

**Experimental.** The first LLDB callback runner blocked Skydive and crashed
on shutdown. The revised host-thread event loop passed synthetic-process
trials and bounded live captures with clean detaches. It matched the
visible controlled reply text in a `text1` command. A live pipeline into
`speak.py --mode complete --dry-run` accepted exactly one utterance and exited
successfully. Audible playback of a live reply has not been tested. The CLI
requires an explicit `--unsafe-live` option.

It is pinned to Skydive `26.1214.1002552` (commit
`9e02b9abfd07fe04508ab8e1376fb203496cfede`) and its bundled
LiveKitWebRTC. A different build fails before attaching. Full Xcode and a
running Skydive session are required.

To speak complete replies using the local macOS voice:

```sh
./run.sh --unsafe-live --mode complete
```

The launcher also accepts `--mode stream`, `--voice NAME`, `--pid PID`, and
`--dry-run`. The dry run still attaches to Skydive; it counts utterances
without playing audio. Select `--mode stream` to speak sentence-sized chunks.
The source also emits `assistant_delta` lines for verified
`updates[].append` fragments, keyed to
the same response ID. Skydive's early command preview did not expose the
`text1` tool in the observed reply, so the bridge currently buffers fragments
until the final `ready` command confirms them. Stream mode may start speaking
only when the response is complete. Complete mode is the reliable choice for
the observed event sequence.

The TTS process reads stdin while a separate worker invokes `/usr/bin/say`,
so slow speech cannot block Skydive's receive thread. It passes text through
stdin instead of a process argument. Queue saturation is reported; a lost
finalized response makes the capture process exit nonzero.

`--diagnose` writes distinct event *types* to stderr. `--diagnose-schema`
prints command field names and enum values. `--marker 'test phrase'` reports
only JSON field paths containing that exact phrase. Diagnostics never print
unrelated text values.

Run the isolated validation with:

```sh
/usr/bin/python3 tests/test_mock.py
/usr/bin/python3 tests/test_responses.py
/usr/bin/python3 tests/test_run.py
```

This uses a debugger software breakpoint on Skydive's WebRTC receive thread.
Each event briefly pauses that thread until the monitor resumes it. A bounded
host queue keeps speech and stdout writes off that thread. The binary offsets
and private buffer layout can change in any app update; hash and UUID checks
reject uninspected builds.
