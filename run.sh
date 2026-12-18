#!/bin/sh
set -eu
root=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
swift_build() {
    /usr/bin/env -u ELEVENLABS_API_KEY /usr/bin/xcrun swift build --package-path "$root" -c release "$@"
}
swift_build --product inkfall >&2
swift_build --product InkfallCapture >&2
bin=$(swift_build --show-bin-path)
# Other invocations may be using these helpers in a live pipeline.
for name in inkfall InkfallCapture InkfallWatchdog SaySpeaker ElevenLabsSpeaker; do
    /usr/bin/install -C -S -m 755 "$bin/$name" "$root/.build/$name"
done
exec "$root/.build/inkfall" "$@"
