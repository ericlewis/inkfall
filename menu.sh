#!/bin/bash
set -euo pipefail
unset ELEVENLABS_API_KEY

if (( $# > 1 )) || [[ $# == 1 && $1 != --build && $1 != --xcode ]]; then
    printf 'Usage: ./menu.sh [--build]\n' >&2
    exit 2
fi

cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
if [[ $(/usr/bin/xcode-select -p) == /Library/Developer/CommandLineTools ]] ||
    ! actool=$(/usr/bin/xcrun --find actool 2>/dev/null); then
    printf '%s\n' 'Building Inkfall.app requires full Xcode. Select Xcode or use ./run.sh for the CLI.' >&2
    exit 1
fi
output=.build
products=$output
if [[ ${1:-} == --xcode ]]; then
    # The shared scheme has already built every product in DerivedData.
    output=.build/xcode
    products=${BUILT_PRODUCTS_DIR:?Run the Inkfall App scheme in Xcode}
    [[ $products == /* && -x $products/InkfallMenu ]] || exit 1
fi
app="$output/Inkfall.app"

check_destination() {
    if [[ -L .build || -L $output || -L $app ]]; then
        printf 'Refusing to package through a symlink at .build, %s or %s.\n' "$output" "$app" >&2
        exit 1
    fi
    [[ -e $app ]] || return 0
    if ! /usr/bin/codesign --verify --deep --strict -R='identifier "com.ericlewis.inkfall"' "$app"; then
        printf 'Refusing to replace an unverified bundle at %s.\n' "$app" >&2
        exit 1
    fi
    # Xcode's LLDB server keeps a read-only mapping after the app exits.
    if /usr/sbin/lsof -t -a -c Inkfall "$app/Contents/MacOS/Inkfall" >/dev/null; then
        printf 'Quit Inkfall from the menu bar before rebuilding.\n' >&2
        exit 1
    fi
}

check_destination
if [[ ${1:-} != --xcode ]]; then
    /usr/bin/xcrun swift build -c release --product InkfallMenu
    products=$(/usr/bin/xcrun swift build -c release --show-bin-path)
fi
mkdir -p "$output"
stage=$(mktemp -d "$output/menu.XXXXXX")
cleanup() {
    if [[ -d $stage/previous.app && ! -e $app ]]; then
        mv "$stage/previous.app" "$app"
    fi
    rm -rf -- "$stage"
}
trap cleanup EXIT

contents="$stage/Inkfall.app/Contents"
mkdir -p "$contents"/{MacOS,Helpers,Resources}
cp menu/Info.plist "$contents/"
cp "$products/InkfallMenu" "$contents/MacOS/Inkfall"
root=$(pwd -P)
min_macos=$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' menu/Info.plist)
if ! icon_log=$(
    "$actool" "$root/menu/Inkfall.icon" \
        --compile "$root/$contents/Resources" \
        --output-format human-readable-text \
        --warnings --errors \
        --output-partial-info-plist "$root/$stage/icon.plist" \
        --app-icon Inkfall \
        --enable-on-demand-resources NO \
        --development-region en \
        --target-device mac \
        --minimum-deployment-target "$min_macos" \
        --platform macosx 2>&1
); then
    printf '%s\n' "$icon_log" >&2
    exit 1
fi
if [[ ! -f $contents/Resources/Assets.car || ! -f $contents/Resources/Inkfall.icns ]]; then
    printf '%s\n' "$icon_log" >&2
    printf 'Failed to compile menu/Inkfall.icon.\n' >&2
    exit 1
fi
for name in inkfall InkfallCapture InkfallWatchdog SaySpeaker ElevenLabsSpeaker; do
    cp "$products/$name" "$contents/Helpers/"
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
