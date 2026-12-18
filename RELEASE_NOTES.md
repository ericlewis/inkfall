# Inkfall · Experimental release candidate

**Unreleased.** [Build from source](README.md#quick-start) to try the menu
app or CLI. Inkfall is available under the [MIT license](LICENSE).

## What it does

- Adds a SwiftUI menu bar app with local voice selection, optional
  ElevenLabs playback, a barge-in switch, and **Stop Speaking**. Build it
  with `./menu.sh` on Apple silicon with Xcode 27. The deployment target
  is macOS 14. Building from source requires a Mac that can run
  [Xcode 27](https://developer.apple.com/xcode/system-requirements).
- Watches for Skydive opening and closing. Auto-connect is opt-in. The menu
  remembers the two switches and the local voice. Cloud settings last only
  for the current app session.
- Replaces the Bash playback pipeline with a compiled Swift CLI. The menu
  runs the same CLI as a private child service. Changing voices replaces
  the player without reattaching. Xcode’s LLDB Python bindings and the
  Python controller for macOS `say` remain in use.
- Captures decrypted Skydive data-channel events from the inspected build,
  selects completed `computer.ink` / `text1` commands, and writes their text as
  JSON Lines. It does not use OCR or modify Skydive.app.
- Replaces the fixed build requirement with Developer ID, process identity,
  and hook checks before attachment. Live capture validates incoming commands
  and tasks before sending data to adapters. A malformed batch stops capture.
- Run `/usr/bin/python3 inkfall.py --discover /path/to/Skydive.app` to check
  an installed bundle offline. The report replaces `matches_live_pins` with
  `signatures_verified`, `hooks_verified`, and `runtime_events`. The last
  field is `unchecked` because offline discovery observes no live traffic.
- Exposes the JSONL stream directly with `./run.sh --unsafe-live --pipe` for
  independent consumers. The local macOS `say` adapter and optional
  ElevenLabs adapter also accept JSON Lines directly with `--stdin`.
- Emits a text-free `request_started` event when a new typed or spoken task is
  registered. Both adapters interrupt active and queued playback by default.
  Use `--no-barge-in` or turn off **Barge-in** in the menu to let it finish.
  The JSON Lines stream is unchanged.

## Validation

- Silent tests cover both playback preferences, changing voices during a
  session, silencing a reply until the next request, workspace launch and
  exit events, and cleanup when either menu pipe closes.
- The locally signed app passed signature verification. Both bundled
  adapters accepted sample JSON Lines with `--stdin --dry-run`. The README
  shows the SwiftUI menu rendered with example state.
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
- The new verification path passed a live typed request on Skydive
  `26.1214.1002552`. Inkfall emitted `request_started`, then one reply
  matching “copper moon,” and detached cleanly. A synthetic malformed batch
  produced no output, even with a valid reply queued behind it.

## Release limits

- Live testing covers one Skydive build. Other signed builds must pass the
  same checks. If no compatible task or completed text command arrives within
  120 seconds or 256 messages, Inkfall detaches and exits with an error.
- LLDB can pause Skydive. An early prototype froze the app. The independent
  watchdog ends the tap if Skydive stays stopped for five seconds. Shorter
  pauses are still possible.
- One `text1` command can represent just part of an answer. An annotation
  drawn with the same command can also appear in the JSON Lines stream.
- `--mode stream` currently divides verified text into speech chunks after
  `ready`; it has not been shown to start speech while Skydive is still
  generating the visible text.
- Live ElevenLabs playback remains unverified. The optional adapter sends
  completed lines to ElevenLabs. The menu holds the key in memory for the
  current session. Terminal users supply `ELEVENLABS_API_KEY`.
- Barge-in depends on Skydive registering a new task, which happens after
  speech begins. Capture discards unfinished lines at that point regardless
  of the playback preference. A later command carries no task ID and could
  still contain text from the previous request.

Before tagging, run the [verification steps](docs/capture.md#verification).
