<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/inkfall-dark.webp">
    <source media="(prefers-color-scheme: light)" srcset="assets/inkfall-light.webp">
    <img src="assets/inkfall-light.webp" alt="Inkfall" width="100%">
  </picture>
</h1>

<p align="center">
  <strong>Live speech and a text stream for Skydive on macOS</strong>
</p>

<p align="center">
  <a href="#download-the-app"><img src="https://img.shields.io/badge/v0.2.0-macOS%2027%2B%20%C2%B7%20Apple%20silicon-353a44" alt="v0.2.0 requires macOS 27 or later on Apple silicon"></a>
  <a href="#download-the-app"><img src="https://img.shields.io/badge/Developer%20ID-notarized-28764b" alt="Developer ID signed and notarized by Apple"></a>
  <a href="RELEASE_NOTES.md"><img src="https://img.shields.io/badge/status-experimental-c74214" alt="Experimental"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-353a44" alt="MIT license"></a>
</p>

<p align="center">
  <a href="https://github.com/ericlewis/inkfall/releases/download/v0.2.0/Inkfall-v0.2.0-macOS-arm64.zip">Download v0.2.0</a> ·
  <a href="#quick-start">Quick start</a> ·
  <a href="#menu-bar">Menu bar</a> ·
  <a href="#command-line">Command line</a> ·
  <a href="docs/adapters.md">Build an adapter</a> ·
  <a href="#how-it-works">How it works</a> ·
  <a href="#troubleshooting">Help</a> ·
  <a href="CONTRIBUTING.md">Contribute</a>
</p>

Skydive sends your Mac the words before it draws them. Inkfall reads
those drawing commands directly, so you can hear the first step while
Skydive is still drawing the next.

Inkfall takes no screenshots, uses no OCR and leaves Skydive.app untouched.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/menu-dark.png">
  <img align="right" src="assets/menu-light.png" width="260" alt="Inkfall menu with Samantha selected, Barge-in on and Voice barge-in off">
</picture>

**Choose a voice.** Listen locally with macOS or [Voca](#voca), preview
[ElevenLabs](#elevenlabs) voices, or add [OpenAI, OpenRouter or Hugging Face](#cloud-adapters).

**Interrupt with a follow-up.** Speak or type a new request to cut
playback short. Turn off **Barge-in** when you want the queued lines
to finish.

**Control playback from the menu bar.** Change the voice, stop a reply,
or enable **Auto-connect** to start listening when Skydive opens and
disconnect when it quits.

**Bring your own player.** [Install a drop-in adapter](docs/adapters.md#install-a-drop-in-adapter)
to put its voices and controls in the menu, or pipe the same JSON Lines
into a caption window or a file.

<br clear="right">

## Quick start

The **v0.2.0 download** requires **macOS 27 or later on Apple silicon**.
[Build from `main`](#build-from-source) for a macOS 26 deployment target.
Live capture requires access to
[Skydive](https://help.openai.com/en/articles/20001745-using-skydive-on-your-mac).
The downloaded app needs Apple’s [Command Line Tools](https://developer.apple.com/documentation/xcode/installing-the-command-line-tools)
or Xcode for live capture. If you have neither, run `xcode-select --install`
in Terminal and finish the installation. The bundled CLI can list voices
and read piped text without developer tools.

### Download the app

[**Download Inkfall v0.2.0**](https://github.com/ericlewis/inkfall/releases/download/v0.2.0/Inkfall-v0.2.0-macOS-arm64.zip) ·
[SHA-256 checksum](https://github.com/ericlewis/inkfall/releases/download/v0.2.0/Inkfall-v0.2.0-macOS-arm64.zip.sha256) ·
[Release notes](https://github.com/ericlewis/inkfall/releases/tag/v0.2.0)

The app is signed with Developer ID and notarized by Apple. The ZIP
includes the CLI, macOS and ElevenLabs players, both Voca models and
eight local English voices.

1. Quit any running copy of Inkfall.
2. Unzip the download and move `Inkfall.app` to Applications, replacing the old copy.
3. Open Inkfall and [connect to Skydive](#connect-to-skydive). When upgrading,
   macOS may ask you to approve access to your saved ElevenLabs key again.

For earlier versions of macOS, [v0.1.1](https://github.com/ericlewis/inkfall/releases/tag/v0.1.1)
targets macOS 14 on Apple silicon. That build is ad hoc signed and unnotarized.

### Build from source

The `main` branch targets **macOS 26.0 or later on Apple silicon**. Building
the menu requires **Xcode 27** with Swift 6.4. Check the
[Xcode host requirements](https://developer.apple.com/xcode/system-requirements/)
for your Mac. Xcode 27.3 itself needs macOS 26.6 or later.

For the CLI alone, Command Line Tools 27 are enough. Use `./run.sh --help`
in place of `./menu.sh` below.

```sh
git clone --branch main --depth 1 https://github.com/ericlewis/inkfall.git
cd inkfall
./menu.sh
```

To build from the published source, use `--branch v0.2.0` instead. That
tag targets macOS 27. Local builds are ad hoc signed and include macOS
speech and ElevenLabs.
[Voca](#voca) is an optional setup step. Reopen it with `open .build/Inkfall.app`.

### Connect to Skydive

> [!WARNING]
> Live capture is experimental. LLDB briefly pauses Skydive to copy each
> event. A stalled debugger can freeze the app. An independent watchdog
> stops capture if the debugger stops making progress for five seconds.

1. Open Skydive and click the **waveform** in your Mac’s menu bar.
2. Click **Connect**. As soon as you see **Listening**, try the demo
   below. Inkfall uses your Mac’s default voice.
3. Click **Disconnect** to stop capture. **Quit Inkfall** closes the app.

Inkfall opens disconnected on first launch. You can also
[run entirely from Terminal](#command-line).

### Try it

Ask Skydive *“Walk me through changing the sound output on my Mac.”*
While Inkfall is speaking, ask *“Which menu do I open first?”* Once Skydive
registers the follow-up, Inkfall cuts the first answer short and reads
the new one. Click **Stop Speaking** to silence the rest of that reply
and keep listening for the next request.

You can also [test a sample line offline](docs/adapters.md#try-a-line-without-skydive)
with Skydive closed.

## Menu bar

Inkfall remembers the last player and voice you chose, along with the
model, speed, streaming mode and adapter options. With **Auto-connect**
on, that player receives new replies as soon as Inkfall reconnects.
Otherwise, click **Connect** to start. The CLI uses its own flags.

Upgrading from a build that only remembered local voices? Select your
ElevenLabs or drop-in voice once so Inkfall can remember it next time.

| Control | What happens |
| --- | --- |
| **Voice** | Choose **System Default**, **Mac Voices**, **Local Models**, **Drop-in Adapters** or **ElevenLabs…**. Switching voices stops the previous voice and clears its queue. Capture stays connected. |
| **Fallback voice** | Off by default. Choose **System Default** or a named macOS voice to keep hearing new lines if the preferred player fails. |
| **Speed** | Appears for engines with speed control. Voca supports 0.8× to 1.5×. A change stops current playback and applies to the next line. |
| **Options → Configure** | Choose **Stream chunks** or a setting the selected adapter provides. Changing an option restarts the player and keeps capture connected. |
| **Barge-in** | On by default for supported players. A new request stops speech and clears queued lines. Changing this switch leaves the current playback alone. |
| **Voice barge-in** | Experimental, off by default. With verified headphones, a built-in voice can stop as soon as Skydive’s orb detects sustained speech. Inkfall never opens the microphone. |
| **Stop Speaking** | Silence the rest of this reply. Speech resumes with the next request, even if barge-in is off. |
| **Auto-connect** | Off by default. Enable it to connect when one Skydive instance is running. Inkfall disconnects when that instance quits. |
| **Notifications** | Off by default. Enable macOS alerts for connection errors, playback failures and fallback activation. |

Click Inkfall’s menu bar icon to open the controls during playback.
The waveform fills in when Inkfall is connected. A muted speaker means
the current reply is silenced until the next request.

**Barge-in** interrupts when Skydive registers a typed or spoken request.
On speakers, that’s the only automatic stop, even with **Voice barge-in** on.

To try an earlier stop, connect headphones, enable **Voice barge-in**
and keep Skydive’s Listening orb visible. Inkfall checks where the player
is sending audio. If macOS can’t confirm headphones, the output changes
or the orb misses speech, the next request still interrupts. Some headsets
report a generic output and use request stops only.

The voice switch resets when you quit or turn off **Barge-in**. Drop-ins
and the standalone CLI use request events only.
[How voice interruption works](docs/mic-barge-in.md)

If several copies of Skydive are open, **Connect** lets you pick a process.
After a manual disconnect, use **Connect** to resume or reopen Skydive.

### If a voice fails

When the menu says **Using fallback voice**, the selected macOS voice
reads new lines. Inkfall drops the failed player’s queue and keeps your
preferred voice saved. Disconnect and reconnect to retry that voice.
Turning **Fallback voice** off while it’s in use disconnects Inkfall.
The session also ends if the fallback fails or capture stops.

The first time you enable **Notifications**, macOS asks for permission.
If you declined, allow alerts in **System Settings → Notifications → Inkfall**,
then turn **Notifications** back on in Inkfall. The menu still shows
errors when notifications are off.

## Voice engines

To add a player without rebuilding Inkfall, choose **Voice → Open Adapters
Folder…** and drop in a folder containing `adapter.json` and an executable
named `speak`. Reopen the menu or run `./run.sh --list-engines` to see the
voices and options it advertises. Only select players you trust.
[See the manifest and setup instructions](docs/adapters.md#install-a-drop-in-adapter).

| Engine | What streams | Where speech runs | What you need |
| --- | --- | --- | --- |
| [macOS `say`](adapters/say/SayStream.swift) | Whole lines by default. In `--mode stream`, verified fragments can play as sentences. | On your Mac | An installed voice. No API charges. |
| [Tiny Voca and Micro Voca](#voca) | Sentence chunks from completed English lines | On your Mac | Included in the release ZIP. One-time setup for source builds. No API key. |
| [ElevenLabs](#elevenlabs) | Audio as it arrives for each completed line | ElevenLabs synthesizes speech and your Mac plays it | API key. Pick a voice in the menu or supply its ID in the CLI. Charges may apply. |
| [Cloud adapters](#cloud-adapters) | Whole lines or verified sentence chunks. PCM streams, MP3 and WAV buffer before playback. | OpenAI, OpenRouter or Hugging Face Inference Providers | Optional install and a provider key. Charges may apply. |
| [Drop-in adapter](docs/adapters.md#install-a-drop-in-adapter) | JSON Lines with reply text and request events | Depends on the adapter | A trusted `speak` executable and `adapter.json` |

All three built-in players support barge-in. By default, Inkfall [waits for each line
to be confirmed](docs/adapters.md#what-streams-and-when) before sending
it to a voice. The [silent sentence study](docs/capture.md#measure-early-sentences)
measures how much earlier a sentence might be available without speaking drafts.
The CLI also offers [experimental early sentences](docs/adapters.md#experimental-early-sentences)
with `--mode early` for macOS speech or JSON Lines. Skydive can revise a
sentence after you hear it.

### Voca

[Voca](adapters/voca/README.md) adds eight English voices and two local
models. If you downloaded the app, go straight to **Voice → Local Models**.
For a source build, quit Inkfall and run setup once to download and verify
the models and their dependencies.

```sh
./adapters/voca/setup.sh
./menu.sh
```

Under **Voice → Local Models**, pick **Tiny Voca** or **Micro Voca**,
then select a voice. Both run offline. To check the installation without
opening Skydive or playing audio, [try a sample line](docs/adapters.md#try-a-line-without-skydive).

### ElevenLabs

1. Choose **Voice → ElevenLabs…**, enter your API key and click **Load Voices**.
   Inkfall automatically saves the key in macOS Keychain after the list loads.
2. Search by name, language, accent or ID. Click **Play** beside a voice
   to hear its recorded sample. Click again to stop, or play another sample
   to compare. A dimmed button means the voice has no available recording
   or a reply is playing.
3. Click the voice name and then **Use ElevenLabs** to switch playback.
   Previewing a voice leaves the current selection and reply queue alone.
4. To switch later, choose **Voice → Change ElevenLabs Voice…** and click
   **Load Voices** again. Leave the key field blank to reuse the saved key.

Long voice names wrap in the **Voice** control, and VoiceOver reads the
full selection. **Stop Preview** cancels a pending download or a playing
sample without muting replies. When a built-in player starts speaking,
Inkfall stops the sample and disables previews until playback ends. Drop-ins
don’t report audio activity, so their sound may overlap a preview.

The [voice list](https://elevenlabs.io/docs/api-reference/voices/search)
comes from your ElevenLabs account. Inkfall searches it locally. Previews
download an existing clip without sending reply text or requesting new
speech synthesis. You can preview with Skydive disconnected. If your key
can synthesize speech but can’t list voices, choose **Enter ID manually**.
That path saves the key when you click **Use ElevenLabs**.

If ElevenLabs was your last choice, Inkfall restores the voice by ID and
reads its key from Keychain on the first connection after relaunch. You
don’t have to load the voice list again. If Keychain access fails, Inkfall
uses your [fallback voice](#if-a-voice-fails) if configured. Otherwise it
stays disconnected.

If you load voices with a replacement key, click **Use ElevenLabs** to
save a voice for that key. **Forget Key** removes the Keychain entry and
switches the selected ElevenLabs voice to macOS. The CLI uses
`ELEVENLABS_API_KEY` and accepts a voice ID through `--voice` or
`ELEVENLABS_VOICE_ID`.

The adapter streams audio from `eleven_flash_v2_5`. In an
[end-to-end test](RELEASE_NOTES.md#validation), a spoken follow-up in Skydive
interrupted a story mid-sentence and ElevenLabs read the new reply aloud.

### Cloud adapters

The optional [cloud players](adapters/cloud/README.md) use the same
drop-in interface as a custom voice. OpenAI uses Realtime by default.
Its generated speech can change the wording. OpenRouter and Hugging Face
route text to a hosted model. Only the selected player receives replies.

Try a request offline from the checkout. This builds a standalone player
and checks the request without installing a voice, reading keys or sending text.

```sh
./adapters/cloud/setup.sh
echo '{"type":"assistant_response","id":"demo","text":"Select Sound."}' |
  .build/InkfallCloud openai --dry-run
```

For the menu and CLI, see [installing a profile](adapters/cloud/README.md#try-drop-ins-in-the-repo-only)
and [saving its key](adapters/cloud/README.md#credentials-for-actual-playback).
Reopen the menu to find installed profiles under **Voice → Drop-in Adapters**.

## Command line

Disconnect the menu app before starting a live CLI session. If you installed
the release ZIP in Applications, run the bundled CLI directly.

```sh
/Applications/Inkfall.app/Contents/Helpers/inkfall --list-engines
```

Use that path in place of `./run.sh` in the examples below. From a checkout,
`./run.sh` builds the CLI and its helpers. For repeated calls, invoke
`.build/inkfall` directly to skip the build step. Press **Ctrl-C** to stop.

```sh
# Check the installed build without starting or attaching to Skydive
./run.sh --discover /Applications/ChatGPT.app/Contents/Resources/Skydive.app

# Listen with the system voice and interrupt with a new request
./run.sh --unsafe-live

# Let queued lines finish, even if you ask another question
./run.sh --unsafe-live --no-barge-in

# Choose an installed voice. List available names with say -v '?'
./run.sh --unsafe-live --voice Samantha

# Find the adapters folder and inspect installed engines and their options
./run.sh --adapter-dir
./run.sh --list-engines
./run.sh --list-engines --json

# Try a local Voca voice after setup
./run.sh --unsafe-live --tts voca --model micro --voice sm3 --speed 1.1

# Use ElevenLabs with ELEVENLABS_API_KEY and ELEVENLABS_VOICE_ID set
./run.sh --unsafe-live --tts elevenlabs
```

### Get the text

```sh
./run.sh --unsafe-live --pipe
```

For example, one spoken request can produce two lines of a reply.

```jsonl
{"type":"request_started","id":"demo-q1","source":"spoken_summary"}
{"type":"assistant_response","id":"demo-c1","text":"Open System Settings."}
{"type":"assistant_response","id":"demo-c2","text":"Select Sound in the sidebar."}
```

Use [the adapter guide](docs/adapters.md) to extract plain text, save a
session, or build an interruptible player. Run `./run.sh --help` to see
all playback options.

## How it works

```mermaid
flowchart LR
    S[Skydive] -->|Drawing commands and tasks| I[Inkfall]
    I -->|JSON Lines| M[macOS voice]
    I -->|JSON Lines| V[Voca local model]
    I -->|JSON Lines| E[ElevenLabs player]
    I -->|JSON Lines| D[Selected drop-in]
    I -->|Standard output| A[Your program]
```

The menu app runs the [Swift CLI](Sources/InkfallCLI) as a private child process.
It sends settings to the CLI and receives connection status. A separate
[Swift helper](Sources/InkfallCaptureLLDB/Debugger.swift) calls LLDB directly to capture text.
Switching voices leaves that helper connected.

Inkfall [verifies signatures and finds the capture locations](docs/capture.md)
each time you connect. If it can’t verify the installed files, it refuses
to attach. Once attached, it checks the event format before forwarding text.

When a Skydive update moved the receive call, the running Inkfall menu app
[found the new location and reconnected automatically](RELEASE_NOTES.md#live-capture-after-a-skydive-update).
Skydive displayed “Violet harbor” and ElevenLabs read it aloud once.

## Privacy and safety

Inkfall keeps no reply history. The menu saves voice preferences locally
and keeps the ElevenLabs key in Keychain. With **Auto-connect** on,
relaunching with a cloud voice selected can send replies to that provider
automatically. Stopping playback cannot retract text already sent.
Discovery reads manifests without starting players. A selected drop-in
runs under your account and can store or transmit replies.

The request event omits your prompt, but the answer can repeat information
you gave Skydive.

Skydive’s `text1` command can also draw an annotation beside an arrow.
If it does, that text follows the same path as a reply. This includes
any lines sent to a cloud player or saved with `--pipe`.

See the [security policy](SECURITY.md) for details and private reporting.

## Troubleshooting

- **Connect is unavailable.** Open Skydive. If multiple copies are running,
  select the one you want from **Connect**.
- **Listening ends before you hear anything.** Reconnect and ask a question
  as soon as **Listening** appears. Inkfall checks for a recognizable
  request or reply within 256 messages or two minutes, whichever comes
  first. After an update, try the
  [offline compatibility check](docs/capture.md#check-a-build-without-attaching).
- **Voca is missing from the menu.** Check `./run.sh --list-engines`.
  If Voca is installed, quit Inkfall and rebuild with `./menu.sh` or the
  [Inkfall App scheme](CONTRIBUTING.md#open-in-xcode) to bundle it.
- **A drop-in is missing.** Run `./run.sh --list-engines` and check stderr
  for skipped folders. Check the [manifest requirements](docs/adapters.md#describe-voices-and-options),
  then reopen the menu. No rebuild is needed.
- **The previous player changed.** Inkfall won’t start a saved drop-in
  that moved, changed or disappeared. Check the installation before
  selecting it again. A configured fallback can handle playback meanwhile.
- **You see replies but hear nothing.** Check the mute status and
  [test the player separately](docs/adapters.md#try-a-line-without-skydive).

[More troubleshooting](docs/capture.md#troubleshooting) ·
[Report a bug](CONTRIBUTING.md#report-a-problem)

## Roadmap

The next checks build on the [live results and simulations](RELEASE_NOTES.md#validation).

- [x] Verify [automatic discovery and synthetic LiveKit replies](docs/capture.md#verification) on two signed Skydive builds.
- [x] Verify live reply capture on the second Skydive build.
- [ ] Measure early-sentence accuracy and time to first audio across varied replies.
- [ ] Verify live playback and interruption for each optional cloud adapter.
- [x] Verify barge-in with a spoken Skydive request and live ElevenLabs audio.

## Development and contributing

To work on the latest code, clone `main` and open [Package.swift](Package.swift)
with **Xcode 27**. The package targets macOS 26 on Apple silicon and uses Swift 6.4.

```sh
git clone https://github.com/ericlewis/inkfall.git
cd inkfall
open -a Xcode Package.swift
```

Choose **Inkfall App → My Mac**. Press **⌘B** to build the signed app
with its helpers or **⌘U** to run the package tests offline. Quit any
running copy of Inkfall before pressing **⌘R** to launch it.

From Terminal, `./menu.sh --build` uses the selected Xcode installation.
With standalone Command Line Tools, use `./run.sh --help` for the CLI and
`swift test` for the non-menu tests. See the [contributor guide](CONTRIBUTING.md#build-and-test)
for build outputs, cloud adapter tests and debugger fixtures. For a new
speech engine, start with [adapter discovery](docs/adapters.md#install-a-drop-in-adapter).

For [Xcode Cloud and notarization](docs/distribution.md), use the native
[Inkfall project](Xcode/Inkfall.xcodeproj). It archives the same menu and
helpers as the Swift package.

## Acknowledgments

Inkfall uses [LLDB](https://lldb.llvm.org/) to inspect incoming
[LiveKit WebRTC](https://github.com/livekit/webrtc-xcframework) messages.
Other projects exploring speech for Skydive include
[Skydive Voice](https://github.com/Ben-Jianming/skydive-voice),
[Voice Bridge](https://github.com/alexeykrol/AI_Sound_SkyDive) and
[Skydive Voice Bridge](https://github.com/Avatar-stack/skydive-voice-bridge).

Inkfall is an independent project. It has no affiliation with OpenAI,
LiveKit or ElevenLabs.

## License

[MIT](LICENSE) © 2026 Eric Lewis. The [LLDB headers](vendor/lldb/README.md)
retain their [LLVM license](vendor/lldb/LICENSE.TXT). [Voca’s models and
dependencies](adapters/voca/README.md#implementation-and-tests), Skydive
and third-party services have their own terms.
