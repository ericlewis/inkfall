#!/bin/bash
# Only the bundled synthetic fixture is ever launched under a debugger.
set -euo pipefail
unset ELEVENLABS_API_KEY OPENAI_API_KEY OPENROUTER_API_KEY HF_TOKEN
src=$(cd -- "$(dirname -- "$0")" && pwd -P)
root=$(cd -- "$src/../.." && pwd -P)
app=/Applications/ChatGPT.app/Contents/Resources/Skydive.app
inspect=false
if [[ ${1:-} = --inspect ]]; then inspect=true; shift; fi
if (( $# > 1 )); then
    echo "Usage: $0 [--inspect] [path/to/Skydive.app]" >&2
    exit 2
fi
if (( $# )); then app=$1; fi
stage=$(mktemp -d)
trap 'rm -rf -- "$stage"' EXIT
ulimit -c 0
/usr/bin/xcrun swiftc -warnings-as-errors -parse-as-library -swift-version 5 \
    -target arm64-apple-macosx14.0 "$root"/capture/{Discovery,Verification,VoiceWindow}.swift \
    "$src/Study.swift" -o "$stage/study"
if $inspect; then
    "$stage/study" "$app" --inspect
else
    /usr/bin/xcrun clang -arch arm64 -Wall -Wextra -Werror "$src/Fixture.c" -o "$stage/Fixture"
    /usr/bin/xcrun lldb --batch --no-lldbinit "$stage/Fixture" \
        -o 'breakpoint set -n fixtureMeterWrite' \
        -o 'breakpoint command add 1 -o "register read w8"' \
        -o 'breakpoint modify --auto-continue true 1' -o run > "$stage/fixture.log"
    "$stage/study" "$app" "$stage/fixture.log"
fi
