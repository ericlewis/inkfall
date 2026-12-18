# Inkfall · Experimental release candidate

**Unreleased.** [Build from source](README.md#quick-start) to try the menu
app or CLI. Inkfall is available under the [MIT license](LICENSE).

## What it does

- Adds a menu option to use a macOS voice when the preferred player fails.
  Optional macOS notifications report errors and fallback activation.
  Both settings start off. The fallback never replaces the saved preference.
- Adds a [silent sentence study](docs/capture.md#measure-early-sentences)
  that compares two draft prefixes with the completed text and measures
  possible lead time. It never starts a voice adapter or changes normal
  playback timing.
- Adds a searchable ElevenLabs voice list in the menu. Search locally and
  select a voice by name. Manual ID entry is available for keys without
  permission to list voices. The menu saves the API key in macOS Keychain
  automatically and offers **Forget Key** to remove it.
- Discovers [drop-in players](docs/adapters.md#install-a-drop-in-adapter)
  from `adapter.json` and a sibling `speak` executable. The menu refreshes
  when opened. Use `--adapter-dir` to find the folder, `--list-engines --json`
  for machine-readable capabilities and `--option ID=VALUE` to choose settings.
  Discovery never launches a third-party player.
- Adds a SwiftUI menu bar app with local voice selection, optional
  ElevenLabs playback, a barge-in switch, and **Stop Speaking**. Build it
  with `./menu.sh` on Apple silicon with Xcode 27. The deployment target
  is macOS 14. Building from source requires a Mac that can run
  [Xcode 27](https://developer.apple.com/xcode/system-requirements).
- Restores the last menu player, voice, model, speed, options and streaming
  mode. Auto-connect stays opt-in. For ElevenLabs, Inkfall waits for the
  saved Keychain credential before starting capture. Changed or missing
  drop-ins require a fresh selection. Users upgrading from a local-only
  preference record need to pick their cloud or drop-in voice once.
- Adds optional [Tiny Voca and Micro Voca](adapters/voca/README.md) for
  on-device English speech. `--list-engines` shows installation status and
  Voca’s models, voice IDs and speed range. Use `say -v '?'` for installed
  macOS voices. Standard builds skip model downloads.
- Replaces the Bash playback pipeline with a compiled Swift CLI. The menu
  runs the same CLI as a private child service. Changing voices replaces
  the player without reattaching. The capture helper, watchdog, local
  speech controller and test suite now run in Swift. The helper calls
  LLDB directly through its public C++ API. Xcode's framework still
  loads its own Python runtime.
- Captures decrypted Skydive data-channel events from the inspected build,
  selects completed `computer.ink` / `text1` commands, and writes their text as
  JSON Lines. It does not use OCR or modify Skydive.app.
- Replaces the fixed build requirement with Developer ID, process identity,
  and hook checks before attachment. Live capture validates incoming commands
  and tasks before sending data to adapters. A malformed batch stops capture.
- Run `./run.sh --discover /path/to/Skydive.app` to check
  an installed bundle offline. The report replaces `matches_live_pins` with
  `signatures_verified`, `hooks_verified`, and `runtime_events`. The last
  field is `unchecked` because offline discovery observes no live traffic.
- Exposes the JSONL stream directly with `./run.sh --unsafe-live --pipe`.
  The CLI can also read JSON Lines from `--stdin` and route them to macOS
  `say`, ElevenLabs or an installed Voca player with Skydive closed.
- Emits a text-free `request_started` event when a new typed or spoken task is
  registered. All three built-in players interrupt active and queued playback by default.
  Use `--no-barge-in` or turn off **Barge-in** in the menu to let it finish.
  The JSON Lines stream is unchanged.

## Validation

- Menu lifecycle tests cover restoring ElevenLabs before the first
  playback configuration, denied or delayed Keychain access, local voice
  migration and detecting a drop-in replacement. They also check that
  canceling voice selection after replacing the key cannot pair the new
  key with a restored voice from the previous account. The service tests simulate
  a failed player and verify that the local fallback uses the same capture
  connection. Tests substitute credentials, notification delivery and
  playback processes.
- Synthetic sentence tests cover corrections, cancellations, punctuation,
  same-packet timing and metadata-only output. A live 30–50 reply study
  and time-to-first-audio measurements remain outstanding.
- Simulated ElevenLabs voice listings cover pagination, filtering,
  duplicates, cancellation, access errors and redirect refusal. Live
  playback tests below used a voice ID and did not exercise account lookup.
  Keychain tests use an in-memory substitute and leave real credentials alone.
- Offline tests use disposable adapters to verify manifest validation,
  discovery without execution, option forwarding, installation and removal
  while the menu is running, and separation of adapter output from menu status.
- A silent live check of the signed Swift helper produced one spoken request
  event followed by one matching “amber kite” line. Capture exited cleanly.
  Across 100 stops the p95 upper bound was 1 ms and the maximum was 6.592 ms
  from handling the breakpoint to the return of the resume call. This excludes
  LLDB event delivery and the delay until the target runs again.
- In a live test with the Swift capture helper and ElevenLabs, the listener
  interrupted a lighthouse story by asking Skydive to say “Blue lantern.”
  The story stopped and the replacement played. The first matching text line
  arrived about 140 ms after the spoken request event. Audio latency wasn’t
  measured. Two matching text commands arrived. The test didn’t establish
  whether the replacement played twice. Capture detached and the player
  exited cleanly.
- The Swift port matched the previous offline discovery report on all
  12 fields. Synthetic debugger tests cover invalid batches, slow consumers,
  caller filtering, bounded reads and recovery from a forced breakpoint
  stall. The watchdog detected a deliberately blocked debugger in about
  five seconds and left a six-second idle session connected.
- Silent tests cover both playback preferences, changing voices during a
  session, silencing a reply until the next request, workspace launch and
  exit events, and cleanup when either menu pipe closes.
- Clean builds passed signature verification with and without Voca. The
  signed app accepted `--stdin --dry-run` for all three players. Voca
  generated PCM audio for all 16 model and voice combinations in silent
  tests. The README shows the SwiftUI menu rendered with example state.

### Earlier checks

The following Skydive capture results predate the Swift port. The
standalone ElevenLabs check used simulated input.

- A controlled on-screen reply, “This is tap test seven.”, matched the captured
  `assistant_response` text exactly. The local speech consumer accepted one
  utterance in a live dry run; the tap detached and Skydive resumed.
- Offline response, launcher, and trace tests passed. A mock process verified
  debugger attach, event extraction, resume, and detach. A simulated ElevenLabs
  stream covered playback, cancellation, and service errors.
- The bundled player streamed live ElevenLabs audio using `eleven_flash_v2_5`.
  The listener heard “Copper moon” in the playback check. In a second test,
  we sent a lighthouse story through `--stdin`, followed 3.01 seconds later by
  a simulated `request_started` event. The listener confirmed the story stopped
  mid-sentence, the queued “Red umbrella” stayed silent, and only “Blue lantern”
  followed.
  The replacement finished playing 1.36 seconds after the event.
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
  watchdog intervenes after five seconds of suspension or missing debugger
  progress. Shorter pauses are still possible.
- One `text1` command can represent just part of an answer. An annotation
  drawn with the same command can also appear in the JSON Lines stream.
- In `--mode stream`, macOS `say` can split verified fragments into
  sentences after `ready`. A line without fragments still plays whole.
- The ElevenLabs player sends completed lines to its API. The menu can
  reuse the key saved in Keychain. Terminal users supply `ELEVENLABS_API_KEY`.
- Barge-in depends on Skydive registering a new task, which happens after
  speech begins. Capture discards unfinished lines at that point regardless
  of the playback preference. A later command carries no task ID and could
  still contain text from the previous request.

Before tagging, run the [verification steps](docs/capture.md#verification).
