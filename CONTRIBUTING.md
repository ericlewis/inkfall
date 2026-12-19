# Contributing to Inkfall

An example that reproduces a missed line or a late interruption is as
useful as a fix. Use made-up text throughout. For a possible data leak,
credential exposure or verification bypass, follow the
[security policy](SECURITY.md).

## Report a problem

Check [troubleshooting](docs/capture.md#troubleshooting) and
[existing issues](https://github.com/ericlewis/inkfall/issues) first.
For a new issue, include the following.

- Your macOS and developer tools versions, Skydive build, and Inkfall commit.
- How you started Inkfall, the selected voice engine, and whether
  **Barge-in** was on.
- The smallest sequence of events that reproduces the issue. Include
  what you expected, what happened, and whether Skydive stayed responsive.
- For a compatibility problem, the outcome of the
  [offline check](docs/capture.md#check-a-build-without-attaching).
  Share the version and verification flags. Leave out private paths and logs.

## Build and test

The app and CLI target **macOS 26.0 on Apple silicon**. Build with
Swift 6.4 and a compatible toolchain. For example,
[Xcode 27.3](https://developer.apple.com/xcode/system-requirements/)
requires a build Mac running macOS 26.6 or later. To run Inkfall on
macOS 26 without building it, [download v0.2.1](README.md#download-the-app).

| Task | [Command Line Tools 27](https://developer.apple.com/documentation/xcode/installing-the-command-line-tools) | [Xcode 27](https://developer.apple.com/xcode/system-requirements) |
| --- | --- | --- |
| Run a prebuilt app with live capture | Yes | Yes |
| Build the CLI, capture and speech helpers | Yes | Yes |
| Run `swift test` | Four non-menu targets | All five targets |
| Build and sign the menu app | No | Yes |

The capture helper uses Apple’s LLDB framework and the [C++ headers](vendor/lldb/README.md)
in this repository. The menu uses SwiftUI’s `@State` macro and the icon
asset compiler. Select full Xcode for that build. To do this for one
command, use `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer ./menu.sh --build`.

### Open in Xcode

From a checkout containing [Package.swift](Package.swift), run
`open -a Xcode Package.swift` or double-click the file. Xcode reads the
package directly. There is no project generation step.

1. Choose **Inkfall App** and **My Mac** in the toolbar. The first time
   you open the package, Xcode may select **Inkfall-Package**.
2. Press **⌘B** to build or **⌘U** to run the package tests. Neither
   action launches the menu app or attaches to Skydive.
3. Quit any running copy of Inkfall and press **⌘R** to launch the menu app.
   The Xcode build shares your saved settings, including **Auto-connect**.
   macOS may ask for Keychain access again.

The **Inkfall App** scheme runs [menu.sh](menu.sh) after compilation. It
assembles `.build/xcode/Inkfall.app` and applies an ad hoc signature. The
generated **InkfallMenu** scheme skips packaging, so its executable lacks
the app bundle it needs to run. The lowercase **inkfall** scheme is the CLI.

If Xcode shows a single blue folder with no schemes or says Inkfall is
already open as a Swift package, save your work, quit Xcode and reopen
`Package.swift`. This resolved a folder conflict on Xcode 27.3.

With Xcode selected, you can also run the full test suite and verify the
app signature from the repository root without launching Inkfall.

```sh
xcodebuild -scheme "Inkfall App" -destination "platform=macOS,arch=arm64" test
codesign --verify --deep --strict .build/xcode/Inkfall.app
```

For Xcode Cloud or a Developer ID archive, follow the
[distribution guide](docs/distribution.md). The native project links
the local `InkfallMenuKit` product and uses the same launch code as the
SwiftPM scheme. The menu builds above use local ad hoc signatures.

### Build from Terminal

The menu app starts the CLI, which launches the capture and speech helpers.
Among the shipped executables, only `InkfallCapture` links LLDB. The
watchdog runs in its own process. The launchers and Xcode schemes build
capture separately so the menu and CLI can start without loading LLDB.
Use `swift build` or `./run.sh` before live capture. The narrower
`swift build --product inkfall` builds the CLI and speech helpers only.

```sh
swift build
swift run inkfall --list-engines
swift test
./adapters/cloud/test.sh
```

The package tests cover voice selection, adapter discovery, capture validation,
watchdog recovery, playback and CLI sessions. With Xcode selected, `swift test`
also covers the menu, previews and Keychain integration using test doubles.
The cloud script and [debugger fixtures](docs/capture.md#verification) run separately.

To build the app in release mode, quit the local copy you’re replacing
and run `./menu.sh --build` with Xcode selected.

`./run.sh` builds the release CLI via SwiftPM and stages the helpers in
`.build/`. For repeated runs, call `.build/inkfall` directly. `./menu.sh --build`
signs `.build/Inkfall.app`. Omit `--build` to open it too. Use these
launchers or **Inkfall App** for [Voca](adapters/voca/README.md#get-started).
Raw SwiftPM executables live in a separate build folder from the optional
models and their player.

> [!NOTE]
> `swift package clean` clears both local apps and the optional Voca
> installation from `.build/`. Quit Inkfall first. After cleaning, rerun
> `./adapters/voca/setup.sh` if you use Voca.

The cloud tests use `jq`, disposable adapter profiles and simulated network
responses. They need no accounts, Keychain access or provider keys. The
[Xcode Cloud checks](Xcode/ci_scripts/ci_post_clone.sh) also test the
shared scheme, verify both app signatures and icons, exercise the bundled
voices without playback, and inspect an unsigned archive. See the
[distribution guide](docs/distribution.md#xcode-cloud) to run them locally.

To verify standalone support on a Mac with both installations, use a
fresh checkout. These commands leave the system selection unchanged.

```sh
DEVELOPER_DIR=/Library/Developer/CommandLineTools ./run.sh --help
DEVELOPER_DIR=/Library/Developer/CommandLineTools swift test
```

The [capture guide](docs/capture.md#developer-tools) explains how the
prebuilt app finds LLDB.

`swift test` includes Voca stream and interruption tests without model
downloads. After [installing Voca](adapters/voca/README.md#get-started),
run `./adapters/voca/test.sh` for silent synthesis checks across all eight
voices on both models. Rebuild the app you use with `./menu.sh --build`
or the **Inkfall App** scheme to bundle the models.

## Format Swift

From the repository root, run the [SwiftPM command](Plugins/Format/Format.swift).

```sh
swift package format
```

Approve the package write prompt to format the manifest, plug-ins, sources,
tests and adapters in place. The command uses the selected toolchain’s
`swift-format` and the [repository configuration](.swift-format). Commit
only the changes you intend to include. Builds and Git hooks leave source
files alone.

Xcode Cloud runs the same command in a clean checkout and fails on a diff. To
reproduce that check locally, start with a clean working tree.

```sh
swift package --allow-writing-to-package-directory format
git diff --exit-code -- '*.swift'
```

## Find the code

| If you’re changing | Start here | Useful test |
| --- | --- | --- |
| Voice names and engine options | [System voices](Sources/InkfallCore/LocalVoice.swift) and [voice selection](Sources/InkfallCore/SpeechEngine.swift) | [Core tests](Tests/InkfallCoreTests) |
| Restoring voices, fallback and notifications | [MenuModel](Sources/InkfallMenu/MenuModel.swift) and [alerts](Sources/InkfallMenu/MenuAlerts.swift) | [Menu lifecycle](Tests/InkfallMenuTests/MenuTests.swift) |
| Menu bar and auto-connect | [Menu](Sources/InkfallMenu/InkfallMenu.swift) and [workspace monitor](Sources/InkfallMenu/SkydiveMonitor.swift) | [Layout and lifecycle](Tests/InkfallMenuTests/MenuTests.swift) and [launch detection](Tests/InkfallMenuTests/MonitorTests.swift) |
| CLI flags and the private service | [Options](Sources/InkfallCLI/Options.swift) and [Session](Sources/InkfallCLI/Session.swift) | [Launcher and service](Tests/InkfallCLITests/LauncherTests.swift) |
| Drop-in discovery and selection | [Catalog](Sources/InkfallCore/AdapterCatalog.swift) and [engine options](Sources/InkfallCore/SpeechEngine.swift) | [Manifest validation](Tests/InkfallCoreTests/AdapterTests.swift) and [menu refresh](Tests/InkfallMenuTests/MenuTests.swift) |
| Signature checks and automatic discovery | [Verification](Sources/InkfallCaptureCore/Verification.swift) and [discovery](Sources/InkfallCaptureCore/Discovery.swift) | [Identity and discovery](Tests/InkfallCaptureTests/DiscoveryTests.swift) |
| Capture and validated events | [Debugger](Sources/InkfallCaptureLLDB/Debugger.swift) and [validator](Sources/InkfallCaptureCore/Events.swift) | [Debugger fixtures](Tests/Fixtures/DebuggerRunner/DebuggerTests.swift) and [events](Tests/InkfallCaptureTests/EventTests.swift) |
| Voice barge-in | [Headphones](Sources/InkfallCLI/HeadphoneOutput.swift), [orb meter](Sources/InkfallCaptureLLDB/OrbMeter.swift) and [service](Sources/InkfallCLI/Session.swift) | [Route checks](Tests/InkfallCLITests/HeadphoneTests.swift), [discovery tests](Tests/InkfallCaptureTests/DiscoveryTests.swift), [service tests](Tests/InkfallCLITests/LauncherTests.swift) and `swift run InkfallDebuggerTests` |
| Early sentence measurements | [Sentence study](Sources/InkfallCaptureCore/SentenceStudy.swift) | [Timing and privacy tests](Tests/InkfallCaptureTests/SentenceStudyTests.swift) |
| Stall recovery | [Watchdog](Sources/InkfallWatchdog/StallWatch.swift) | [Recovery](Tests/InkfallCaptureTests/WatchdogTests.swift) |
| Playback or cancellation | [macOS](adapters/say/SayStream.swift) and [ElevenLabs](adapters/elevenlabs/ElevenLabsStream.swift) | [Interruptions](Tests/InkfallSpeakerTests/SayTests.swift), [streaming](Tests/InkfallSpeakerTests/ElevenLabsTests.swift) and [audio lifecycle](Tests/InkfallSpeakerTests/PCMPlayerTests.swift) |
| ElevenLabs voice search | [Picker](Sources/InkfallMenu/ElevenLabsPicker.swift) and [voice list](Sources/InkfallMenu/ElevenLabsVoices.swift) | [Offline responses](Tests/InkfallMenuTests/ElevenLabsVoicesTests.swift) |
| ElevenLabs sample playback | [Preview controller](Sources/InkfallMenu/ElevenLabsPreview.swift) | [Playback and cancellation](Tests/InkfallMenuTests/ElevenLabsPreviewTests.swift) |
| ElevenLabs credentials | [Keychain storage](Sources/InkfallMenu/ElevenLabsKeychain.swift) | [In-memory Keychain tests](Tests/InkfallMenuTests/ElevenLabsKeychainTests.swift) |
| Optional cloud speech | [Profiles](adapters/cloud/SpeechProfile.swift) and [transport](adapters/cloud/Transport.swift) | [Mock HTTP, Realtime and audio](adapters/cloud/tests/CloudTests.swift) |
| Voca models, voices and speed | [Engine catalog](Sources/InkfallCore/SpeechEngine.swift) and [Voca stream](adapters/voca/VocaStream.swift) | [Stream tests](Tests/InkfallSpeakerTests/VocaStreamTests.swift) and [model checks](adapters/voca/test.sh) |

For a new voice, start with the [adapter guide](docs/adapters.md).
Use an absolute temporary path in `INKFALL_ADAPTER_DIR` to test discovery
without editing your usual adapters folder. Verify that listing an adapter
never launches it and that invalid settings fail before playback.

In Swift, use `SpeechEngine.engine(withID:)` for a built-in ID or a player
in the default catalog. For a custom root, use `AdapterCatalog.discover(in:)`
or `AdapterCatalog.installed(_:in:)`. A discovered engine keeps its original
catalog for availability checks. Pass `nil` to `select` for either default
model or voice. The empty voice string in stored preferences and service
messages continues to select the default voice.

## Send a pull request

1. Keep the change focused and include a synthetic regression case when
   fixing a bug. For a new event, document its shape, timing and failure modes.
2. Run the checks above. For capture changes, also run the relevant
   [debugger fixtures](docs/capture.md#verification). Keep parsing, speech
   and diagnostics outside the interval where Skydive is paused.
3. Describe the behavior before and after the change. Distinguish offline
   tests, live Skydive checks and actual audio playback. For UI work, include
   a preview using example data.

Leave credentials, captured conversations, app bundles and build products
out of the pull request.
