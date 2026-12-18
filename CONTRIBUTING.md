# Contributing to Inkfall

An example that reproduces a missed line or a late interruption is as
useful as a fix. Use made-up text throughout. For a possible data leak,
credential exposure or verification bypass, follow the
[security policy](SECURITY.md).

## Report a problem

Check [troubleshooting](docs/capture.md#troubleshooting) and
[existing issues](https://github.com/ericlewis/inkfall/issues) first.
For a new issue, include the following.

- Your macOS and Xcode versions, Skydive build, and Inkfall commit.
- How you started Inkfall, the selected voice engine, and whether
  **Barge-in** was on.
- The smallest sequence of events that reproduces the issue. Include
  what you expected, what happened, and whether Skydive stayed responsive.
- For a compatibility problem, the outcome of the
  [offline check](docs/capture.md#check-a-build-without-attaching).
  Share the version and verification flags. Leave out private paths and logs.

## Build and test

Use an Apple silicon Mac with [Xcode 27](https://developer.apple.com/xcode/system-requirements).
The ElevenLabs player uses the macOS 27 SDK. The deployment target is
macOS 14. The capture helper uses Xcode’s LLDB bindings, and the Python
code needs no packages from pip.

Quit Inkfall before rebuilding the menu app.

```sh
xcodebuild -version
./run.sh --help
./menu.sh --build
/usr/bin/python3 -m unittest discover -s tests
```

The commands above leave Skydive alone. The [macOS workflow](.github/workflows/macos.yml)
also checks the app signature and runs both bundled voice adapters with
sample text. It runs on pull requests to `main` or by manual dispatch.

## Find the code

| If you’re changing | Start here | Useful test |
| --- | --- | --- |
| Menu controls and connection state | [MenuModel](menu/MenuModel.swift) | [Menu lifecycle](tests/test_menu_model.py) |
| CLI flags and the private service | [Options](cmd/inkfall/Options.swift) and [Session](cmd/inkfall/Session.swift) | [Launcher](tests/test_run.py) and [service](tests/test_service.py) |
| Signature checks and automatic discovery | [Verification](verification.py) and [discovery](discovery.py) | [Identity](tests/test_verification.py) and [discovery](tests/test_discovery.py) |
| Capture and validated events | [Capture helper](inkfall.py) and [validator](event_validation.py) | [Event validation](tests/test_event_validation.py) and [assembly](tests/test_responses.py) |
| Playback or cancellation | [macOS](adapters/say/speak.py) and [ElevenLabs](adapters/elevenlabs/ElevenLabsStream.swift) | [Interruptions](tests/test_speech_interrupt.py) and [streaming](tests/test_elevenlabs.py) |

For a new voice, start with the [adapter guide](docs/adapters.md).
The JSON Lines interface lets you test a player independently of capture.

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
