#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
src="$root/cmd/inkfall"
binary="$root/.build/inkfall"
for input in "$root/run.sh" "$src" "$src"/*.swift; do
    # macOS sh rounds timestamps to seconds. /bin/test sees subsecond edits.
    if [ ! -x "$binary" ] || [ ! -e "$input" ] || /bin/test "$input" -nt "$binary"; then
        mkdir -p "$root/.build"
        temp=$(mktemp "$binary.XXXXXX")
        trap 'rm -f "$temp"' EXIT
        /usr/bin/env -u ELEVENLABS_API_KEY /usr/bin/xcrun swiftc \
            -parse-as-library -swift-version 5 -target arm64-apple-macosx14.0 -O \
            "$src"/*.swift -o "$temp"
        mv -f "$temp" "$binary"
        break
    fi
done
exec "$binary" "$@"
