# Skydive voice meter study

**The orb reacted to both spoken questions in a silent test.** The menu now offers [Voice barge-in](../../docs/mic-barge-in.md) for built-in playback. This study checks its discovery and interruption rules offline.

## What the signed app contains

On the inspected Apple silicon build (26.1214.1002552), Skydive has a local `MicrophoneMeter.SpeechEnvelope` with noise, evidence, attack and release parameters. A meter reading supplies a level. The orb’s `BlossomMetalView` compares a level against separate thresholds to set a Boolean `speaking` flag. The observed defaults correspond to 0.08 for entry and 0.04 for release, with configurable overrides. These are display thresholds. They convey neither speaker identity nor intent.

There are three traps when interpreting the names.

- The incoming `SkydiveAppEvent` enum had 17 cases. None was a dedicated speech-start event. Unrecognized messages could still exist outside that enum. Inkfall’s verified task marker remains the reliable request boundary.
- `NativeMicStatus.listening` describes input availability. It can remain active through silence. `SessionStartup.Attempt.speechStart` records startup timing.
- The orb is a rendering surface. It may be hidden, reset or redraw for unrelated reasons. A store can repeat a value. A voice from the speakers could also light the meter.

## Silent live check

On December 18, 2026, a temporary probe checked the signed running image and used Inkfall’s independent watchdog. It read the Boolean once, then sampled it on the renderer’s material updates. Repeated values did not start another interval. The probe logged only flag changes and timing diagnostics. Skydive handled speech input. Inkfall opened no microphone and ran no voice adapter.

| Observation | Flag rose | Flag fell | High duration |
| --- | ---: | ---: | ---: |
| First question | 29.600 s | 31.130 s | 1.530 s |
| Second question | 32.855 s | 33.913 s | 1.058 s |

Times are relative to the probe starting. The first sample was low at 0.022 s. The tester saw the orb react twice. There were 17 debugger stops, including eight checks for a visual change. The longest measured handler took 17.804 ms to resume. That figure excludes event delivery and describes neither speech onset latency nor stop latency. The probe detached and the original Skydive process kept running.

Both intervals passed in replay with simulated quiet and confirmation samples. The current rule requires two low values at least 450 ms apart, then a rise and another high 90–750 ms later. A separate simulation with the old microphone detector sent the second playback to request-only fallback because of a 12-second Core Audio cooldown. Inkfall no longer starts that detector.

## Run the offline checks

From the Inkfall checkout on an Apple silicon Mac with Xcode selected, inspect the installed app without running a debugger.

```sh
./experiments/voice-meter/check.sh --inspect
```

To include the synthetic test, omit `--inspect`. Both forms accept a Skydive.app path as the final argument. The script checks the signature using Inkfall’s existing verifier. It looks for the orb’s draw method and a unique threshold and Boolean-write pattern in its local callees. Changed code generation can invalidate this check. An unknown or ambiguous pattern fails the study.

```sh
./experiments/voice-meter/check.sh
```

The script runs only the small [fixture](Fixture.c) under LLDB. It emits eight predetermined Boolean values with no audio input. The [test](Study.swift) replays the two recorded intervals and the [false stop during ElevenLabs playback](../../docs/mic-barge-in.md#evidence-and-limits). It supplies synthetic confirmation samples and playback tokens. Neither command attaches to a running Skydive session or plays speech.

## Remaining checks

Compare the timing of a confirmed stop and the next `spoken_summary`. Test playback alone, ambient noise and deliberate interruptions through speakers and headphones. A visual update alone must never cancel speech. Keep ordinary request events available whenever the orb cannot provide a fresh flag.
