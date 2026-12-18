#!/bin/bash
# Disposable drop-ins, in-memory network responses, no credentials or device audio.
set -euo pipefail
unset ELEVENLABS_API_KEY OPENAI_API_KEY OPENROUTER_API_KEY HF_TOKEN INKFALL_PLAYBACK_EVENTS
cd -- "$(dirname -- "$0")/../.."
temp=$(mktemp -d)
trap 'rm -r -- "$temp"' EXIT
export INKFALL_ADAPTER_DIR="$temp/Adapter Fixtures"
ulimit -c 0

compiler=(/usr/bin/xcrun swiftc -parse-as-library -package-name Inkfall -swift-version 5 -target arm64-apple-macosx14.0 -warnings-as-errors)
shared=(Sources/InkfallCore/SpeechEngine.swift Sources/InkfallCore/AdapterCatalog.swift)
"${compiler[@]}" "${shared[@]}" adapters/say/SayStream.swift \
    adapters/cloud/{SpeechProfile,SpeechRequest,Credential,Catalog,Transport,Playback}.swift \
    adapters/cloud/tests/CloudTests.swift -o "$temp/unit"
"$temp/unit"
"${compiler[@]}" "${shared[@]}" adapters/say/SayStream.swift adapters/elevenlabs/PCMPlayer.swift \
    adapters/cloud/*.swift -o "$temp/InkfallCloud"
"${compiler[@]}" "${shared[@]}" Sources/InkfallCore/LocalVoice.swift cmd/inkfall/*.swift -o "$temp/inkfall"

cli="$temp/inkfall"
cloud="$temp/InkfallCloud"
invalid() {
    if "$@" </dev/null >"$temp/out" 2>"$temp/err"; then
        echo "Expected command to fail" >&2
        exit 1
    fi
}
for provider in openai openrouter hf; do
    "$cloud" "$provider" --install
    helper="$INKFALL_ADAPTER_DIR/$provider/speak"
    "$helper" --describe | jq -e --arg id "$provider" '.id == $id and .version == 1 and (.features | contains(["dry-run", "stream", "barge-in"]))' >/dev/null
    "$cli" --stdin --tts "$provider" --mode stream --dry-run >"$temp/out" 2>"$temp/err" <<'LINES'
{"type":"request_started","id":"q","source":"spoken_summary"}
{"type":"assistant_delta","id":"a","text":"Synthetic. "}
{"type":"assistant_response","id":"a","text":"Synthetic. Second sentence."}
{"type":"assistant_response","id":"a","text":"Synthetic. Second sentence."}
LINES
    grep -q 'prepared 2 requests offline' "$temp/err"
    test ! -s "$temp/out"
    if grep -q Synthetic "$temp/err"; then exit 1; fi
    invalid "$cloud" "$provider" --install
    invalid "$cli" --stdin --tts "$provider" --voice unknown --dry-run
done
"$cloud" hf --install --id hf-sample --model studio/test-speech:demo --voice A --voice B
"$cloud" openrouter --install --id openrouter-other --model demo/tts --voice new --format wav
"$cli" --list-engines --json | jq -e '[.[]|select(.source == "drop-in" and .installed)]|length == 5' >/dev/null
line='{"type":"assistant_response","id":"x","text":"A test."}'
echo "$line" | "$cli" --stdin --tts hf-sample --voice B --dry-run
echo "$line" | "$cli" --stdin --tts openrouter-other --voice new --dry-run
echo "$line" | "$cloud" hf --model test/fixture --voice demo --dry-run
echo "$line" | "$cli" --stdin --tts openai --model gpt-4o-mini-tts --dry-run
invalid "$cloud" hf --model bad/url/part --dry-run
invalid "$cloud" openai --model wrong-model --dry-run
invalid "$cloud" openai --install --id hf-forged
invalid "$cloud" openrouter --format unsupported --dry-run
echo "Cloud discovery, install, dry run and validation checks passed."
