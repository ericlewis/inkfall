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
- **Reply text.** Incoming events can contain more information than the
  lines Inkfall emits. The outgoing request marker omits the prompt. A
  reply can still repeat private information or include a drawn annotation.
  Treat the output of `--pipe` and any saved JSONL as sensitive.
- **Local speech.** macOS voices and Voca synthesize speech on your Mac.
  [Voca setup](adapters/voca/README.md#get-started) downloads models and
  dependencies from Hugging Face, GitHub and the npm registry. It checks
  the downloads against [pinned hashes](adapters/voca/SHA256SUMS) before
  building. Voca playback works offline.
- **Cloud speech and custom adapters.** Selecting ElevenLabs sends
  completed lines to its API. Stopping playback cannot recall text that
  has already been sent. Check what a custom adapter stores or transmits.
- **Drop-in adapters.** Discovery reads the manifest without running the
  executable. Once selected, a third-party adapter runs as your user and
  receives reply text. Only install trusted programs. The reduced process
  environment does not sandbox them or restrict network access.
- **Credentials.** The menu automatically stores your ElevenLabs key in
  macOS Keychain after a successful voice lookup or when you apply a manual
  voice ID. **Load Voices** sends the key to ElevenLabs to retrieve the
  account’s voice list. The lookup sends no reply text or search terms.
  macOS may ask to authorize Keychain access again after a local rebuild.
  **Forget Key** removes Inkfall’s local copy. It doesn’t revoke the
  credential at ElevenLabs. The standalone CLI reads the key from
  `ELEVENLABS_API_KEY`. Keep it out of
  command arguments, example files and reports. If a key leaks, revoke
  it with the provider.

For a routine playback or setup problem, see [Contributing](CONTRIBUTING.md).
