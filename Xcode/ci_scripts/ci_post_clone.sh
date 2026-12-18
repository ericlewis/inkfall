#!/bin/sh
# Run the SwiftPM test targets before Xcode Cloud builds the native archive.
set -eu
cd "${CI_PRIMARY_REPOSITORY_PATH:?Missing Xcode Cloud checkout path}"
unset ELEVENLABS_API_KEY OPENAI_API_KEY OPENROUTER_API_KEY HF_TOKEN
/usr/bin/xcrun swift test
