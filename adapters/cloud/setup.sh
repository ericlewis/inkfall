#!/bin/bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.."
unset ELEVENLABS_API_KEY HF_TOKEN OPENAI_API_KEY OPENROUTER_API_KEY
if (( $# > 1 )) || [[ $# == 1 && $1 != --install ]]; then
    echo 'Usage: ./adapters/cloud/setup.sh [--install]' >&2
    exit 2
fi
mkdir -p .build
stage=$(mktemp -d .build/cloud-build.XXXXXX)
trap 'rm -r -- "$stage"' EXIT
/usr/bin/xcrun swiftc -parse-as-library -package-name Inkfall -swift-version 5 -target arm64-apple-macosx14.0 \
  -warnings-as-errors -O Sources/InkfallCore/{SpeechEngine,AdapterCatalog}.swift \
  adapters/say/SayStream.swift adapters/elevenlabs/PCMPlayer.swift \
  adapters/cloud/*.swift -o "$stage/InkfallCloud"
mv "$stage/InkfallCloud" .build/InkfallCloud
echo 'Built .build/InkfallCloud. Run it with --help for usage.'
if [[ $# == 1 && $1 == --install ]]; then
    for provider in openai openrouter hf; do
        .build/InkfallCloud "$provider" --install
    done
fi
