#!/bin/bash
# Run the offline checks before Xcode Cloud's native macOS build.
set -euo pipefail
cd "${CI_PRIMARY_REPOSITORY_PATH:?Missing Xcode Cloud checkout path}"
unset ELEVENLABS_API_KEY OPENAI_API_KEY OPENROUTER_API_KEY HF_TOKEN
scratch=$(mktemp -d)
trap 'rm -r -- "$scratch"' EXIT

# Xcode and SwiftPM can disagree on the deployment target or architectures
# even inside one app. Check the packaged binaries, including each helper.
verify_package() {
    local contents="$1/Contents" binary linked resource minimum architectures target
    minimum=$(plutil -extract LSMinimumSystemVersion raw menu/Info.plist)
    [[ $(plutil -extract LSMinimumSystemVersion raw "$contents/Info.plist") == "$minimum" ]] || {
        echo "Unexpected deployment target in $contents/Info.plist (expected $minimum)" >&2
        return 1
    }
    for binary in "$contents/MacOS/Inkfall" "$contents"/Helpers/{inkfall,InkfallCapture,InkfallWatchdog,SaySpeaker,ElevenLabsSpeaker}; do
        test -x "$binary"
        architectures=$(xcrun lipo -archs "$binary")
        if [[ $architectures != arm64 ]]; then
            echo "$binary contains $architectures (expected arm64 only)" >&2
            return 1
        fi
        target=$(xcrun vtool -show-build "$binary" | awk '$1 == "minos" { print $2 }')
        if [[ $target != "$minimum" ]]; then
            echo "$binary targets macOS $target (expected $minimum)" >&2
            return 1
        fi
        # The CLI must start for --stdin without either developer toolchain.
        linked=$(xcrun otool -L "$binary")
        if [[ $binary == */InkfallCapture ]]; then
            [[ $linked == *LLDB.framework/* ]] || { echo "Missing LLDB in $binary" >&2; return 1; }
        elif [[ $linked == *LLDB.framework/* ]]; then
            echo "Unexpected LLDB dependency in $binary" >&2
            return 1
        fi
    done
    if [[ -x .build/voca/speak ]]; then
        test -x "$contents/Helpers/voca/speak"
        test -f "$contents/Helpers/voca/libonnxruntime.1.dylib"
        for resource in tiny.onnx micro.onnx frontend.bundle.js; do
            cmp ".build/voca/$resource" "$contents/Resources/voca/$resource"
        done
        diff -qr .build/voca/licenses "$contents/Resources/voca/licenses"
    else
        test ! -e "$contents/Helpers/voca"
        test ! -e "$contents/Resources/voca"
    fi
}

echo "Check Swift formatting"
swift package --allow-writing-to-package-directory format
git diff --exit-code -- '*.swift'

echo "Build the release products and the Terminal app"
swift build -c release
./run.sh --help
./menu.sh --build

echo "Test the shared Xcode package scheme"
result="$scratch/InkfallTests.xcresult"
if ! xcodebuild -quiet -scheme "Inkfall App" -destination "platform=macOS,arch=arm64" \
    -derivedDataPath "$scratch/Package" -resultBundlePath "$result" test; then
    if [[ -d $result ]]; then
        xcrun xcresulttool get test-results summary --path "$result"
    fi
    exit 1
fi

echo "Verify both local apps and exercise the bundled voices without playback"
for app in .build/Inkfall.app .build/xcode/Inkfall.app; do
    verify_package "$app"
    codesign --verify --deep --strict "$app"
    test -s "$app/Contents/Resources/Assets.car"
    test -s "$app/Contents/Resources/Inkfall.icns"
    "$app/Contents/Helpers/inkfall" --help
    for voice in say elevenlabs; do
        echo '{"type":"assistant_response","id":"c1","text":"Select Sound."}' |
            "$app/Contents/Helpers/inkfall" --stdin --tts "$voice" --dry-run
    done
done

echo "Verify the unsigned native archive"
archive="$scratch/Inkfall.xcarchive"
xcodebuild -quiet -project Xcode/Inkfall.xcodeproj -scheme Inkfall \
    -destination "generic/platform=macOS" -derivedDataPath "$scratch/Native" \
    -archivePath "$archive" CODE_SIGNING_ALLOWED=NO archive
app="$archive/Products/Applications/Inkfall.app"
verify_package "$app"
"$app/Contents/Helpers/inkfall" --help

echo "Test SwiftPM targets and cloud speech with simulated providers"
swift test
./adapters/cloud/test.sh
