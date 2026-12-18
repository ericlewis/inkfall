#!/bin/bash
# Both the SwiftPM scheme and the native Xcode archive use these products.
set -euo pipefail
products=${1:?Expected a SwiftPM products directory}
contents=${2:?Expected an app Contents directory}
mkdir -p "$contents"/{Helpers,Resources}

# Use the app's identity for nested code. Developer ID distribution also
# needs a secure timestamp, while local ad hoc builds must work offline.
identity=${EXPANDED_CODE_SIGN_IDENTITY:--}
sign=(/usr/bin/codesign --force --sign "$identity")
if [[ $identity != - ]]; then
    sign+=(--options runtime)
fi
if [[ ${EXPANDED_CODE_SIGN_IDENTITY_NAME:-} == "Developer ID Application:"* ]]; then
    sign+=(--timestamp)
fi

install_helper() {
    /usr/bin/install -S -m 755 "$1" "$2"
    "${sign[@]}" "$2"
}

for name in inkfall InkfallCapture InkfallWatchdog SaySpeaker ElevenLabsSpeaker; do
    install_helper "$products/$name" "$contents/Helpers/$name"
done

# The optional player and its dynamic library are code. Models and licenses
# are resources. Keep samples, credentials and test fixtures out of the app.
if [[ -x .build/voca/speak ]]; then
    mkdir -p "$contents"/{Helpers,Resources}/voca
    for name in libonnxruntime.1.dylib speak; do
        install_helper ".build/voca/$name" "$contents/Helpers/voca/$name"
    done
    cp .build/voca/{tiny.onnx,micro.onnx,frontend.bundle.js} "$contents/Resources/voca/"
    cp -R .build/voca/licenses "$contents/Resources/voca/"
elif [[ -d $contents/Helpers/voca || -d $contents/Resources/voca ]]; then
    echo 'error: Voca was removed. Clean the Xcode build folder before rebuilding Inkfall.' >&2
    exit 1
fi
