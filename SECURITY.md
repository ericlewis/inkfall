# Security and privacy

Inkfall is experimental. Please include the commit you tested and whether
you used the menu app, CLI or a custom adapter.

## Report a vulnerability

Contact [Eric Lewis](https://github.com/ericlewis) through an existing
private channel. If you don’t have one, [open an issue](https://github.com/ericlewis/inkfall/issues/new)
titled **Private security contact requested** and ask for a way to send the
report privately. Keep the details out of the issue.

Include the macOS and Skydive versions, affected component, expected
behavior and impact. Use a minimal example with fictional data.
Never send API keys, real conversations, memory dumps, task recordings or
copies of the Skydive binaries.

## What to protect

- **Live capture.** Inkfall attaches a debugger to the selected Skydive
  process. It verifies the app and framework before attaching and validates
  incoming events before forwarding text. A debugger stall can freeze
  Skydive. See [capture safeguards](docs/capture.md#why-the-debugger-pauses).
- **Waveform placement.** [Show beside Skydive](docs/capture.md#how-the-waveform-follows-skydive)
  uses window positions and hit testing. If Accessibility is already
  allowed, Inkfall can also check control roles and bounds. Positioning
  the waveform takes no screenshots, sends no clicks and reads no field values.
- **Reply text.** Incoming events can contain more information than the
  lines Inkfall emits. The outgoing request marker omits the prompt. A
  reply can still repeat private information or include a drawn annotation.
  Treat the output of `--pipe` and any saved JSONL as sensitive.
  In [early mode](docs/adapters.md#experimental-early-sentences) this can
  include drafts that Skydive later changes or never displays.
- **[Voice barge-in](docs/mic-barge-in.md).** Off by default for each
  launch. Inkfall never opens an input device or requests microphone
  permission. Skydive handles its own voice input. Inkfall queries only
  output metadata for its built-in player and the Mac’s default output.
  When it can verify headphones, the existing debugger can read the
  orb’s Boolean speaking flag during playback.
  The flag stays local and never goes to a voice provider or drop-in.
  Local debug logging can reveal playback and activity timing. The
  barge-in messages contain no audio, text, voice ID or credentials.
- **Local speech.** macOS voices and Voca synthesize speech on your Mac.
  [Voca setup](adapters/voca/README.md#get-started) downloads models and
  dependencies from Hugging Face, GitHub and the npm registry. It checks
  the downloads against [pinned hashes](adapters/voca/SHA256SUMS) before
  building. Voca playback works offline.
- **Cloud speech.** ElevenLabs receives completed lines. The optional
  [cloud adapters](adapters/cloud/README.md) send lines or verified sentence
  chunks to OpenAI, OpenRouter or Hugging Face. Routers forward text to
  the selected provider. Stopping playback cannot recall text that
  has already been sent. The menu remembers the last applied selection.
  With **Auto-connect** on, Inkfall can resume sending replies to that
  player automatically after a restart. Switch to a local voice or disable
  **Auto-connect** before quitting to prevent this.
- **Voice previews.** Pressing Play requests the selected sample over
  HTTPS from ElevenLabs or its public Google Storage bucket. The sample
  request carries no API key, cookies, search terms or reply text.
  Inkfall rejects redirects and holds the clip in memory for playback.
- **Drop-in adapters.** Discovery reads the manifest without running the
  executable. Once selected, a third-party adapter runs as your user and
  receives reply text. Only install trusted programs. The reduced process
  environment does not sandbox them or restrict network access. The menu
  checks a saved fingerprint of the installation path, manifest and
  executable metadata before reusing a drop-in. This can detect changes
  but cannot authenticate a publisher or verify other files the player loads.
- **Fallback and alerts.** A fallback uses only a macOS voice on this
  Mac. Notifications use fixed messages and exclude reply text, prompts,
  voice names, diagnostic output and credentials. Both features start off.
- **Credentials.** The menu automatically stores your ElevenLabs key in
  macOS Keychain after a successful voice lookup or when you apply a manual
  voice ID. **Load Voices** sends the key to ElevenLabs to retrieve the
  account’s voice list. The lookup sends no reply text or search terms.
  Voice IDs, display names and adapter settings go in local preferences.
  The API key stays out of those preferences. macOS may ask to authorize
  Keychain access again after a local rebuild.
  **Forget Key** removes Inkfall’s local copy. It doesn’t revoke the
  credential at ElevenLabs. The standalone CLI reads the key from
  `ELEVENLABS_API_KEY`. Keep it out of command arguments, example files
  and reports. If a key leaks, revoke it with the provider.
- **Cloud adapter keys.** Each provider has a separate [Keychain entry](adapters/cloud/README.md#credentials-for-actual-playback)
  shared by its installed profiles. Only the adapter’s explicit `--save-key`
  command stores one. Use `--forget-key` to delete that provider’s local
  key. The ElevenLabs **Forget Key** control does not affect those entries.

For a routine playback or setup problem, see [Contributing](CONTRIBUTING.md).
