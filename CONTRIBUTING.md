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

Use an Apple silicon Mac with Apple’s [Command Line Tools](https://developer.apple.com/documentation/xcode/installing-the-command-line-tools)
or [Xcode](https://developer.apple.com/xcode/system-requirements) and the
macOS 27 SDK. The deployment target is macOS 14. The Swift capture helper
uses the selected toolchain’s LLDB framework and the
[public C++ headers](vendor/lldb/README.md) included in this repository.
The standard build and test suite run offline.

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

With Xcode selected, you can also run the package tests and verify the
app signature from the repository root without launching Inkfall.

```sh
xcodebuild -scheme "Inkfall App" -destination "platform=macOS,arch=arm64" test
codesign --verify --deep --strict .build/xcode/Inkfall.app
```

### Build from Terminal

SwiftPM builds the six executables and the shared `InkfallCore` module.
The menu app launches the CLI, which starts the capture and speech helpers.
Only `InkfallCapture` links LLDB. The watchdog runs in its own process.

```sh
swift build
swift run inkfall --list-engines
swift test
```

`swift test` runs the same voice selection, macOS voice name and adapter
discovery tests as **⌘U**. `swift build` produces individual executables.
The following commands build the release configuration and exercise the
rest of the offline suite. Quit the local menu app before replacing it.

```sh
./run.sh --help
./menu.sh --build
make test
./adapters/cloud/test.sh
```

`./run.sh` stages the CLI and its helpers in `.build/`. For repeated
runs, call `.build/inkfall` directly. `./menu.sh --build` signs
`.build/Inkfall.app`. Omit `--build` to open it too. Use these launchers
or **Inkfall App** for [Voca](adapters/voca/README.md#get-started).
Raw SwiftPM executables live in a separate build folder from the optional
models and their player.

> [!NOTE]
> `swift package clean` clears both local apps and the optional Voca
> installation from `.build/`. Quit Inkfall first. After cleaning, rerun
> `./adapters/voca/setup.sh` if you use Voca.

`make test` includes `swift test` and the standalone tests that exercise
child processes, simulated audio devices and the menu lifecycle. The cloud
tests use `jq`, disposable adapter profiles and simulated network responses.
They need no accounts, Keychain access or provider keys. The [macOS workflow](.github/workflows/macos.yml)
also tests the Xcode scheme and verifies both app signatures on pull
requests to `main` or by manual dispatch.

To test a standalone tools build on a Mac that also has Xcode, use a fresh
checkout and run `DEVELOPER_DIR=/Library/Developer/CommandLineTools ./menu.sh --build`.
Use the same prefix with `make test`. This leaves your system selection
unchanged. The [capture guide](docs/capture.md#developer-tools) explains
how the resulting app finds LLDB.

`make test` includes Voca stream and interruption tests without model
downloads. After [installing Voca](adapters/voca/README.md#get-started),
run `./adapters/voca/test.sh` for silent synthesis checks across all eight
voices on both models. Rebuild the app you use with `./menu.sh --build`
or the **Inkfall App** scheme to bundle the models.

## Find the code

| If you’re changing | Start here | Useful test |
| --- | --- | --- |
| Voice names and engine options | [System voices](shared/LocalVoice.swift) and [voice selection](shared/SpeechEngine.swift) | [Swift package tests](tests/PackageTests) |
| Restoring voices, fallback and notifications | [MenuModel](menu/MenuModel.swift) and [alerts](menu/MenuAlerts.swift) | [Menu lifecycle](tests/MenuTests.swift) |
| Menu bar and auto-connect | [Menu](menu/InkfallMenu.swift) and [workspace monitor](menu/SkydiveMonitor.swift) | [Layout and lifecycle](tests/MenuTests.swift) and [launch detection](tests/MonitorTests.swift) |
| CLI flags and the private service | [Options](cmd/inkfall/Options.swift) and [Session](cmd/inkfall/Session.swift) | [Launcher and service](tests/LauncherTests.swift) |
| Drop-in discovery and selection | [Catalog](shared/AdapterCatalog.swift) and [engine options](shared/SpeechEngine.swift) | [Manifest validation](tests/PackageTests/AdapterTests.swift) and [menu refresh](tests/MenuTests.swift) |
| Signature checks and automatic discovery | [Verification](capture/Verification.swift) and [discovery](capture/Discovery.swift) | [Identity and discovery](tests/DiscoveryTests.swift) |
| Capture and validated events | [Debugger](capture/Debugger.swift) and [validator](capture/Events.swift) | [Debugger fixtures](tests/DebuggerTests.swift) and [events](tests/EventTests.swift) |
| Voice barge-in | [Headphones](cmd/inkfall/HeadphoneOutput.swift), [orb meter](capture/OrbMeter.swift) and [service](cmd/inkfall/Session.swift) | [Route checks](tests/HeadphoneTests.swift), [meter evidence](docs/mic-barge-in.md#evidence-and-limits), [service tests](tests/LauncherTests.swift) and `make test-debugger` |
| Early sentence measurements | [Sentence study](capture/SentenceStudy.swift) | [Timing and privacy tests](tests/SentenceStudyTests.swift) |
| Stall recovery | [Watchdog](watchdog/StallWatch.swift) | [Recovery](tests/WatchdogTests.swift) |
| Playback or cancellation | [macOS](adapters/say/SayStream.swift) and [ElevenLabs](adapters/elevenlabs/ElevenLabsStream.swift) | [Interruptions](tests/SayTests.swift), [streaming](tests/ElevenLabsTests.swift) and [audio lifecycle](tests/PCMPlayerTests.swift) |
| ElevenLabs voice search | [Picker](menu/ElevenLabsPicker.swift) and [voice list](menu/ElevenLabsVoices.swift) | [Offline responses](tests/ElevenLabsVoicesTests.swift) |
| ElevenLabs sample playback | [Preview controller](menu/ElevenLabsPreview.swift) | [Playback and cancellation](tests/ElevenLabsPreviewTests.swift) |
| ElevenLabs credentials | [Keychain storage](menu/ElevenLabsKeychain.swift) | [In-memory Keychain tests](tests/ElevenLabsKeychainTests.swift) |
| Optional cloud speech | [Profiles](adapters/cloud/SpeechProfile.swift) and [transport](adapters/cloud/Transport.swift) | [Mock HTTP, Realtime and audio](adapters/cloud/tests/CloudTests.swift) |
| Voca models, voices and speed | [Engine catalog](shared/SpeechEngine.swift) and [Voca stream](adapters/voca/VocaStream.swift) | [Stream tests](adapters/voca/tests/StreamTests.swift) and [model checks](adapters/voca/test.sh) |

For a new voice, start with the [adapter guide](docs/adapters.md).
Use an absolute temporary path in `INKFALL_ADAPTER_DIR` to test discovery
without editing your usual adapters folder. Verify that listing an adapter
never launches it and that invalid settings fail before playback.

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
