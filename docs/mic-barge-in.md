[Inkfall](../README.md) / Voice barge-in

# Stop speech when Skydive hears you

Leave **Barge-in** on for typed and spoken requests. To try an earlier
stop, connect headphones, enable **Voice barge-in** in the menu and keep
the Listening orb visible. The option starts off on every launch.
Turning off **Barge-in** also turns off the early stop.

Inkfall uses the indicator that Skydive already draws. Inkfall does not
request microphone access, run an audio input, or wait for microphone
setup. Skydive controls its own input. The orb can respond to background
speech and to Inkfall’s own audio on speakers.

## Which outputs qualify

The [route check](../Sources/InkfallCLI/HeadphoneOutput.swift) runs separately
from request handling. The player must have one active output device that
matches the default output. Every output stream on that device must report
a headphone or headset terminal. Inkfall accepts Core Audio’s
[headphone type](https://developer.apple.com/documentation/coreaudio/kaudiostreamterminaltypeheadphones)
and the [numeric terminal codes](https://www.usb.org/sites/default/files/termt10.pdf#page=8)
for headphones and headsets. It never guesses from a device name or from
Bluetooth alone.

Speakers, mixed outputs, virtual devices and unknown routes use request
stops only. This can include headphones connected to a generic audio
interface or a player whose output macOS cannot identify. A route change
disarms the early stop for that playback. Inkfall checks again when the
next playback starts.

## How it works

1. [Discovery](../Sources/InkfallCaptureCore/Discovery.swift) looks for a unique update
   branch and Boolean store inside the signed orb renderer. Meeting the
   normal [capture checks](capture.md#what-happens-when-you-connect)
   remains mandatory. A missing meter leaves request stops available.
2. When a built-in player signals playback, the [menu service](../Sources/InkfallCLI/Session.swift)
   verifies its output, watches for changes and issues a fresh token
   only for verified headphones. The [existing debugger](../Sources/InkfallCaptureLLDB/OrbMeter.swift)
   arms the meter on the next regular stop. It samples a baseline, then
   uses visual updates to decide when to check again. Steady redraws
   don't require a breakpoint on every frame.
3. The [detector](../Sources/InkfallCaptureCore/VoiceWindow.swift) waits for two low readings
   at least 450 ms apart. A high before that point can come from playback
   itself, so Inkfall uses only request stops for that stretch of audio.
   After a quiet baseline it checks a new rise against another high reading
   90–750 ms later. Confirmation waits for a debugger stop and a redraw.
   These timings describe the filter. Actual stop latency varies.
4. The service rechecks the output and rejects a stop at least 500 ms old
   or belonging to a previous playback. A new request, playback ending or disabling the feature
   invalidates the token. An accepted stop silences the current reply
   and clears the queue until Skydive registers the next request.

The service consumes the signal locally. Voice adapters and public
JSON Lines never receive it. The CLI and drop-ins use request events
only. Local debug messages in the `barge-in` category report state
changes without prompt text, audio or credentials.

## Evidence and limits

A silent live check measured two high intervals of 1.530 s and 1.058 s
for two spoken questions. The [debugger fixtures](capture.md#verification)
now cover the meter without running the original standalone experiment.
Replay with simulated playback passed. Debugger tests cover invalid
values, excessive updates and missing sites. The meter cannot distinguish
the speaker or tell whether a new request will follow.

In the first ElevenLabs playback check on the built-in speakers, the
listener stayed silent. The second line triggered a false stop. The flag
was low 124 ms into playback, rose at 192 ms and confirmed at 390 ms.
No new request arrived. The timing is consistent with speaker pickup,
but a Boolean flag cannot identify the sound. The two-low-reading rule
rejects this sequence in replay. The service also prevents speaker
playback from arming the detector at all. Simulated checks verified that a
route change revokes a pending stop, including when notification delivery
fails. Physical headphone interruption remains unverified.

## Why the microphone experiment was removed

The earlier microphone detector reduced playback volume, restarted the
output device and missed real speech. The following measurements describe
that retired implementation.

## What the tests showed

| Check | Observation |
| --- | --- |
| Original live session | Inkfall requested about −15 dB of attenuation 84 ms and 61 ms after two player starts. It changed to −4 dB roughly 1.5 seconds into each playback. The same ElevenLabs helper survived both. |
| Same synthetic clip, mic off and on | The old detector reproduced the dip with no interrupt callback. The control requested no attenuation. |
| Muted output tests | Starting input alone produced no output restart in the control. Enabling activity detection during playback reproduced output transport stops and Core Audio error 35 without a ducking request. |
| Revised playback order | The first sample waited for setup. Three consecutive lines with the test player's output silenced completed without a logged output restart or ducking request. |
| Deliberate speech over the final Mac speaker sample | The listener confirmed clear audio. The detector reported no transition and none of 156 diagnostic reads of the activity flag was positive. |

These are observations on one Mac running macOS 27.3. The tests used
synthetic speech, the built-in microphone and speakers. Headphones were
not tested. The diagnostic reads were restricted to the test harness.

## Why the sound changed

The old menu started VoiceProcessingIO after the player started. The
player runs in a separate process, so voice processing treated its speech
as other audio. Apple's [minimum ducking level](https://developer.apple.com/documentation/avfaudio/avaudiovoiceprocessingotheraudioduckingconfiguration/level/min)
still attenuates other audio. The stronger initial dip preceded the
minimum setting. Removing that audio engine addressed the gain change.

The second issue was timing. Starting and stopping macOS voice activity
detection also reconfigured the output. On a rapid restart the system
service started after the test had already cancelled its request.
Changing gain or lengthening the speech debounce cannot prevent that.

## Why the system detector missed speech

Apple's [Core Audio procedure](https://developer.apple.com/videos/play/wwdc2023/10235/?time=712)
requires an active input and enabled voice activity detection. The input
must be usable. Process mute is supported, hardware mute prevents detection.
The activity flag is read on the input device’s main element. A zero can
mean silence or an inactive detector.

The test used the built-in routes with permission and process mute. Input
mute at the device level was off when checked. The default output and
system output both pointed to the built-in speakers. The system accepted
the listener, but its detector logged that it could not
determine the reference device. Its configuration listed a microphone
stream and no output device description. A separate attempt to suggest
the speaker UID before enabling detection logged a failed submission.
The [reference property](https://developer.apple.com/documentation/coreaudio/kaudiodevicepropertysuggestedreferencedevice)
is a suggestion. A successful property write does not prove an echo
reference was attached.

The last test observed the input running somewhere on the system. That
cannot establish that Inkfall had its own active input stream or that
the detector analyzed speech. A separate input-only client started its
own input I/O and also missed an interruption. The missing output reference
is a plausible contributor, but the evidence does not isolate it as the
cause of the all-zero flag.
There is no evidence that the final callback or debounce discarded a
positive signal. Speaker echo rejection remains unverified. The live
player stayed alive through both gain changes. A manual or mic stop would
have terminated it. A new Skydive task can cancel a line inside the same
player, so process lifetime alone cannot rule out that separate trigger.

## Echo-reference timing

The strongest lead on this Mac is a setup timeout. The installed audio
framework has a half-second wait and timeout path in its reference-stream
setup. In 20 of 22 logged failures, the reference error arrived 500–510 ms
after the nearest preceding built-in speaker reconfiguration began.
These are error cases from the saved test window, not a failure rate.

The final speaker check produced the following timing relative to the speaker
configuration request.

| Time | System event |
| --- | --- |
| 0 ms | Core Audio began reconfiguring the built-in speaker. |
| 448 ms | Hardware reference stream configuration began. |
| 505 ms | The activity service reported that it could not determine the reference device. |
| 569 ms | Its configuration had one mic stream and no output description. |
| 1,012 ms | Hardware reference stream configuration finished. |

The client received a success status later, after the service had already
negotiated its configuration. An accepted request doesn't establish that
the detector received the output signal. A longer wait in Inkfall can
protect the start of playback but cannot extend the system’s internal wait.
The explicit UID experiment also tried to submit the speaker before the
activity service connected. Neither test establishes that simply changing
the UID or the order would solve the missed interruption.
