# Experimental release candidate

These notes are a draft for the private `inkfall` repository. No release has
been tagged or published.

## What it does

- Captures decrypted Skydive data-channel events from the inspected build,
  selects completed `computer.ink` / `text1` commands, and writes their text as
  JSON Lines. It does not use OCR or modify Skydive.app.
- Discovers the LiveKit getter and Skydive receive call from the installed
  binaries before attaching. The getter supplies the bytes and length directly.
  Use `inkfall.py --discover /path/to/Skydive.app` for an offline report.
- Exposes the JSONL stream directly with `./run.sh --unsafe-live --pipe` for
  independent consumers. The local macOS `say` adapter and optional
  ElevenLabs adapter also accept JSON Lines directly with `--stdin`.
- Emits a text-free `request_started` event when a new typed or spoken task is
  registered. Both adapters use it to stop active speech and clear queued lines.

## Validation

- A controlled on-screen reply, “This is tap test seven.”, matched the captured
  `assistant_response` text exactly. The local speech consumer accepted one
  utterance in a live dry run; the tap detached and Skydive resumed.
- Offline response, launcher, and trace tests passed. A mock process verified
  debugger attach, event extraction, resume, and detach. A simulated ElevenLabs
  stream covered playback, cancellation, and service errors.
- A longer live reply produced pre-`ready` `append` chunks, but those raw chunks
  did not prefix the final displayed text. They are not sent to speech early.
- A controlled voice steer created two distinct `spoken_summary` tasks before
  the shorter response drew. Another live spoken request emitted a text-free
  `request_started` event followed by response events.
- In a live local `say` test, Skydive registered the spoken stop and replacement
  as separate tasks. Inkfall cleared three queued story lines and observed the
  active process exit 3.9 ms after the speaker received the stop event. The
  listener confirmed the story cut off and only “blue lantern” followed.
  This timing excludes speech recognition and audio output latency.
- The installed LiveKit framework passed a synthetic test with two callers.
  Inkfall accepted a 256 KiB message and skipped the unrelated caller and an
  oversized message. The mock still ran with parsing and output blocked.
- A live getter test emitted “silver comet” once after a spoken request.
  Across 56 stops the maximum measured handler time was 5.368 ms and the
  p95 upper bound was 1 ms. These figures exclude LLDB event delivery and
  the delay between requesting resume and the app running again.

## Release limits

- The tap is pinned to Skydive `26.1214.1002552` and its bundled WebRTC binary.
  A different build fails before attachment. An early debugger prototype froze
  Skydive; the revised loop passed bounded live trials and an independent
  watchdog is armed before attachment, but LLDB remains an experimental runtime
  dependency. The watchdog ends the tap if Skydive stays stopped for five
  seconds; it does not prevent shorter pauses.
- `text1` can draw labels as well as reply cards. The JSONL event is a completed
  visible text command, not a guaranteed semantic final assistant turn.
- `--mode stream` currently divides verified text into speech chunks after
  `ready`; it has not been shown to start speech while Skydive is still
  generating the visible text.
- Live ElevenLabs playback remains unverified. When selected, the adapter sends
  completed lines to ElevenLabs using an API key from the environment.
- Voice-onset barge-in is not included. Skydive's inbound event model has no
  dedicated voice-onset case; `request_started` occurs when a new task is
  registered, after speech begins. Commands active at the boundary are
  suppressed, but a later command has no task link and might still contain
  text from the previous request.
  Ctrl-C stops the entire pipeline.

Before tagging, run the checks in [README.md](README.md).
