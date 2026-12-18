#!/bin/bash
set -euo pipefail
unset ELEVENLABS_API_KEY

if (( $# > 1 )) || [[ $# == 1 && $1 != --build ]]; then
    printf 'Usage: ./menu.sh [--build]\n' >&2
    exit 2
fi

cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
app=.build/Inkfall.app

check_destination() {
    if [[ -L .build || -L $app ]]; then
        printf 'Refusing to build through a symlink at .build or %s.\n' "$app" >&2
        exit 1
    fi
    [[ -e $app ]] || return 0
    if ! /usr/bin/codesign --verify --deep --strict -R='identifier "com.ericlewis.inkfall"' "$app"; then
        printf 'Refusing to replace an unverified bundle at %s.\n' "$app" >&2
        exit 1
    fi
    if /usr/sbin/lsof -t "$app/Contents/MacOS/Inkfall" >/dev/null; then
        printf 'Quit Inkfall from the menu bar before rebuilding.\n' >&2
        exit 1
    fi
}

check_destination
mkdir -p .build
stage=$(mktemp -d .build/menu.XXXXXX)
cleanup() {
    if [[ -d $stage/previous.app && ! -e $app ]]; then
        mv "$stage/previous.app" "$app"
    fi
    rm -rf -- "$stage"
}
trap cleanup EXIT

/usr/bin/make -s menu
contents="$stage/Inkfall.app/Contents"
mkdir -p "$contents"/{MacOS,Helpers}
cp menu/Info.plist "$contents/"
cp .build/InkfallMenu "$contents/MacOS/Inkfall"
for name in inkfall InkfallCapture InkfallWatchdog SaySpeaker ElevenLabsSpeaker; do
    cp ".build/$name" "$contents/Helpers/"
    /usr/bin/codesign --force --sign - "$contents/Helpers/$name"
done
# Only include explicitly installed engines. Keep libraries with their
# executable and data in Resources. Never bundle samples or user files.
if [[ -x .build/voca/speak ]]; then
    mkdir -p "$contents"/{Helpers,Resources}/voca
    for name in speak libonnxruntime.1.dylib; do
        cp ".build/voca/$name" "$contents/Helpers/voca/"
        /usr/bin/codesign --force --sign - "$contents/Helpers/voca/$name"
    done
    cp .build/voca/{tiny.onnx,micro.onnx,frontend.bundle.js} "$contents/Resources/voca/"
    cp -R .build/voca/licenses "$contents/Resources/voca/"
fi
/usr/bin/codesign --force --sign - "$stage/Inkfall.app"
/usr/bin/codesign --verify --deep --strict "$stage/Inkfall.app"

# Recheck in case Inkfall started during compilation.
check_destination
if [[ -e $app ]]; then
    mv "$app" "$stage/previous.app"
fi
mv "$stage/Inkfall.app" "$app"
printf 'Built %s\n' "$app"
if (( $# == 0 )); then
    /usr/bin/open "$app"
fi
