# Inkfall release notes

## [v0.2.1](https://github.com/ericlewis/inkfall/releases/tag/v0.2.1) · December 18, 2026

**The notarized app now targets macOS 26.0 on Apple silicon.**
If v0.2.0 asked you to upgrade to macOS 27, download v0.2.1 instead.

[Download Inkfall v0.2.1](https://github.com/ericlewis/inkfall/releases/download/v0.2.1/Inkfall-v0.2.1-macOS-arm64.zip) ·
[SHA-256 checksum](https://github.com/ericlewis/inkfall/releases/download/v0.2.1/Inkfall-v0.2.1-macOS-arm64.zip.sha256)

Quit Inkfall, unzip the download and replace `Inkfall.app` in Applications.
The ZIP includes the CLI, macOS speech, ElevenLabs and both Voca models.
Apple’s Command Line Tools are enough for live capture. See the
[quick start](README.md#quick-start) for installation and permissions.

- The ElevenLabs picker uses rounded form fields on macOS 26 and keeps
  the capsule search field on macOS 27.
- The menu app and its five core helpers ship as ARM64 executables.
  CI checks each binary’s architecture and minimum macOS version.
- The [LiveKit fixture](docs/capture.md#verification) can test a signed
  `Skydive.app` before installation. The debugger tests now stop on a
  missed startup signal and identify which wait failed.

We checked the deployment targets and tested on macOS 27.3. A launch on
macOS 26 remains unverified. The [live Skydive update check](#live-capture-after-a-skydive-update)
used an existing local menu build.

## [v0.2.0](https://github.com/ericlewis/inkfall/releases/tag/v0.2.0) · December 18, 2026

**Inkfall is now signed with Developer ID and notarized by Apple.**
[Download the Apple silicon app](https://github.com/ericlewis/inkfall/releases/download/v0.2.0/Inkfall-v0.2.0-macOS-arm64.zip) ·
[SHA-256 checksum](https://github.com/ericlewis/inkfall/releases/download/v0.2.0/Inkfall-v0.2.0-macOS-arm64.zip.sha256)

**Compatibility change.** The minimum macOS version rises from 14 to 27.
For macOS 26, use [v0.2.1](https://github.com/ericlewis/inkfall/releases/tag/v0.2.1).
For older systems, [v0.1.1](https://github.com/ericlewis/inkfall/releases/tag/v0.1.1)
targets macOS 14.
On macOS 27, quit Inkfall, unzip the download and replace the app in
Applications. macOS may ask for Keychain access again.

### In the app

- The ZIP includes the CLI, macOS and ElevenLabs players, and both Voca
  models with eight local English voices. Apple’s Command Line Tools are
  enough for live capture. See [setup and safety](README.md#quick-start).
- The menu has a new app icon and uses Swift Observation to keep voice
  selection, previews and connection status in sync. ElevenLabs preview
  playback and its completion callbacks now update on the main actor.
- **Forget Key** switches active ElevenLabs playback to macOS even if the
  picker closes while Keychain finishes deleting the saved key.
- Drop-in adapters are rechecked in the catalog where Inkfall found them.
  A changed or missing player still fails the revision check.
- The menu and CLI use the same default model and voice choices when a
  catalog-backed player is selected without an explicit voice.
- Only the capture helper loads LLDB. The bundled CLI can read a JSON
  Lines stream with `--stdin` without developer tools installed.

### Building and testing

Use Swift 6.4 and Xcode 27 for the menu app. You can build the CLI with
standalone Command Line Tools.

- [Open Package.swift in Xcode](CONTRIBUTING.md#open-in-xcode) and select
  **Inkfall App**. **⌘B** signs `.build/xcode/Inkfall.app` with the Inkfall
  icon and all five helpers. Quit any running copy before pressing **⌘R**.
  The Terminal build stays at `.build/Inkfall.app`.
- The [native Xcode project](docs/distribution.md) supports Xcode Cloud
  builds and Developer ID distribution. The release ZIP carries a stapled
  Apple notarization ticket.
- [`swift package format`](CONTRIBUTING.md#format-swift) formats the project
  on demand. Xcode Cloud checks formatting, tests, packaging and archive
  contents before building the native app.
- SwiftPM replaces Make. **⌘U** and `swift test` with Xcode selected run all
  five package test targets. Standalone tools run the four non-menu targets.
  [LLDB fixtures](docs/capture.md#verification) run separately against
  disposable processes. The standalone voice meter experiment has been retired.

## [v0.1.1](https://github.com/ericlewis/inkfall/releases/tag/v0.1.1) · December 18, 2026

**Full Xcode is now optional.** The [Apple silicon ZIP](https://github.com/ericlewis/inkfall/releases/download/v0.1.1/Inkfall-v0.1.1-macOS-arm64.zip)
includes the menu app, CLI, Tiny Voca and Micro Voca. For live capture,
use Apple’s standalone [Command Line Tools](https://developer.apple.com/documentation/xcode/installing-the-command-line-tools)
or full Xcode. To upgrade from v0.1.0, quit Inkfall and replace the app.
Installing the tools alone does not change v0.1.0’s search path.

- The capture helper searches [both LLDB locations](docs/capture.md#developer-tools).
  Inkfall ships no copy of Apple’s debugger.
- The menu uses SwiftUI’s state property wrapper so it builds without the
  compiler plug-in missing from the standalone tools. Discovery tests
  check helper startup, both search paths and `dyld_info` availability.
- We built the app and CLI using Command Line Tools 27.2 with access to
  Xcode blocked. All 16 Swift suites and 23 debugger cases passed.
  The release helper also passed offline discovery with only Xcode 27.3
  accessible. These tests ran on one Apple silicon Mac using disposable
  debugger targets. Live capture on a Mac with only Command Line Tools
  installed remains unverified.

The v0.1.1 ZIP is ad hoc signed and unnotarized. See [the original installation instructions](https://github.com/ericlewis/inkfall/tree/v0.1.1#quick-start)
and [known limits](#release-limits) before connecting.

## [v0.1.0](https://github.com/ericlewis/inkfall/releases/tag/v0.1.0) · December 18, 2026

The first experimental release includes a menu app and CLI for Apple
silicon. Its prebuilt capture helper requires Xcode at
`/Applications/Xcode.app`. Inkfall is available under the [MIT license](LICENSE).

## What it does

- Replaces the menu’s microphone experiment with optional **Voice barge-in**.
  Inkfall uses Skydive’s speaking indicator only when the built-in player
  is on verified headphones. Speakers and unknown routes use request stops.
  It no longer starts an input device or holds audio for detector setup.
  The switch starts off on each launch. Request stops stay on by default.

- Adds optional [OpenAI, OpenRouter and Hugging Face players](adapters/cloud/README.md).
  Use them directly or install profiles for the menu and CLI. The default
  build leaves them out. OpenAI uses Realtime by default.
- Keeps playback controls in the menu bar. Open Inkfall to change the
  voice, stop a reply or preview an ElevenLabs voice. Long voice names
  wrap in the **Voice** menu and VoiceOver reads the full selection.
- **Stop Preview** cancels a sample without interrupting replies. When
  a built-in player starts speaking, Inkfall cancels pending and playing
  previews, even if playback starts before the service reports readiness.
- Adds a menu option to use a macOS voice when the preferred player fails.
  Optional macOS notifications report errors and fallback activation.
  Both settings start off. The fallback never replaces the saved preference.
- Adds a [silent sentence study](docs/capture.md#measure-early-sentences)
  that compares three draft prefixes with the completed text and measures
  possible lead time. It never starts a voice adapter or changes normal
  playback timing.
- Adds CLI-only [early sentence output](docs/adapters.md#experimental-early-sentences)
  for macOS speech and `--pipe`. The opt-in mode combines preview text
  and deltas. It marks provisional sentences and retracts corrected lines.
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
  from the tagged source with `./menu.sh` and
  [Xcode 27](https://developer.apple.com/xcode/system-requirements).
  The deployment target is macOS 14.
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
  `say`, ElevenLabs, Voca or an installed drop-in with Skydive closed.
- Emits a text-free `request_started` event when a new typed or spoken task is
  registered. All three built-in players interrupt active and queued playback by default.
  Use `--no-barge-in` or turn off **Barge-in** in the menu to let it finish.
  The JSON Lines stream is unchanged.

## Validation

### Live capture after a Skydive update

On macOS 27.3, updating ChatGPT to `26.1215.40051` replaced Skydive
`26.1214.1002552` with `26.1217.1002610`. The receive call moved to a
different offset in the new build.

- **Offline discovery.** The CLI from the published v0.2.0 ZIP and the
  development CLI verified both signed builds and found the new location
  without a code change. A separate test process passed synthetic messages
  through both LiveKit frameworks.
- **Live playback.** The existing local Inkfall menu app reconnected
  automatically. We verified that the running process loaded the Skydive
  and LiveKit files checked before installation. The listener confirmed
  that “Violet harbor” appeared on screen and ElevenLabs read it aloud
  once. The same session stayed connected past the 120-second startup check.

The v0.2.0 ZIP was tested offline only for this update. The live check
covered one reply and did not test interruption or measure audio latency.

### Playback, capture and menu checks

- The [retired mic detector](docs/mic-barge-in.md) caused playback
  attenuation and output restarts. Its final speaker test played clearly
  but missed a deliberate spoken interruption.
- A separate [silent orb check](docs/mic-barge-in.md#evidence-and-limits)
  observed two flag changes from low to high during two spoken questions.
  Inkfall opened no microphone. Tests with a disposable debugger target
  cover sustained speech, idle playback, missing hooks, invalid flags and
  excessive updates. The menu service rejected stale playback stops.
- The first live ElevenLabs check on Mac speakers stopped the second
  line with no deliberate interruption. The revised detector requires two
  low readings at least 450 ms apart before accepting speech. It rejects
  that false stop in replay. The current version also blocks the early
  signal on speakers. On a Mac using its built-in speakers, the signed
  service issued no early-stop token to a silent capture fixture and
  forwarded the normal request to the player. Simulations covered
  headphone playback, mixed routes, unplugging headphones and a missed
  change notification. A deliberate early stop on physical headphones
  still needs live verification.
- The cloud tests use fake credentials, HTTP responses, WebSocket events
  and audio sinks. They exercise connection reuse, interruption, stale
  callbacks, provider errors and disposable installs. Public catalog
  checks found the default models for both routers. Live synthesis for
  these optional players remains unverified.
- Offscreen menu checks cover short and multiline selections. A two-line
  ElevenLabs name fit in the original 354-point-wide panel. Longer names
  increased the height of the voice row.
- A public ElevenLabs MP3 downloaded and played with the test player
  muted. Offline tests cover missing clips, credential isolation, size
  limits, cancellation, switching samples and late playback completions.
  A synthetic menu service verified that starting a reply cancels the
  preview and that stopping a preview never mutes the current request.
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
- Raw `append` chunks alone missed the start of a live reply. Replaying
  one 120-word story with its preview and observed fragment timing
  reconstructed all nine lines. Eight had a provisional sentence before
  `ready`, with a median potential text lead of 25.2 ms. This measures
  one replay. The live early-mode probe captured no reply lines.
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

- We verified live reply capture on two signed Skydive builds. Each new
  build must pass the same checks. If no compatible task or completed text
  command arrives within 120 seconds or 256 messages, Inkfall detaches and
  exits with an error.
- LLDB can pause Skydive. An early prototype froze the app. The independent
  watchdog intervenes after five seconds of suspension or missing debugger
  progress. Shorter pauses are still possible.
- One `text1` command can represent just part of an answer. An annotation
  drawn with the same command can also appear in the JSON Lines stream.
- In `--mode stream`, macOS `say` can split verified fragments into
  sentences after `ready`. A line without fragments still plays whole.
- CLI-only `--mode early` can speak a draft before it changes. A later
  cancellation cannot undo speech already heard. Live latency is unmeasured.
- Cloud playback can incur charges. Realtime speech can change wording,
  and routing services may forward text to another provider.
- The ElevenLabs player sends completed lines to its API. The menu can
  reuse the key saved in Keychain. Terminal users supply `ELEVENLABS_API_KEY`.
- Ordinary barge-in waits for Skydive to register a new task. Voice
  barge-in needs a verified headphone route and a visible orb. Background
  speech can still trigger it.
  Capture discards unfinished lines on a new task regardless
  of the playback preference. A later command carries no task ID and could
  still contain text from the previous request.

Before tagging, run the [verification steps](docs/capture.md#verification).
