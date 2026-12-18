#!/bin/bash
# Silent tests. No model downloads or live capture.
set -euo pipefail
cd -- "$(dirname -- "$0")"
work=$(mktemp -d)
trap 'rm -r -- "$work"' EXIT
xcrun swiftc -parse-as-library -warnings-as-errors -swift-version 5 VocaStream.swift tests/StreamTests.swift -o "$work/test"
"$work/test"

speaker=../../.build/voca/speak
if [[ ! -x "$speaker" ]]; then
    echo "Model checks skipped. Run adapters/voca/setup.sh first."
    exit 0
fi
for model in tiny micro; do
    for voice in a000 am6 nf2 nm2 sf1 sm3 pf4 pm2; do
        echo '{"type":"assistant_response","id":"test","text":"Hello from Inkfall."}' |
            "$speaker" --model "$model" --voice "$voice" --pcm > "$work/audio.pcm"
        bytes=$(wc -c < "$work/audio.pcm")
        (( bytes > 4800 && bytes <= 1536000 && bytes % 2 == 0 ))
    done
done
# Test sentence boundaries, the unknown-word model and ignoring empty output.
"$speaker" --dry-run > "$work/out" 2> "$work/err" <<'JSONL'
{"type":"assistant_response","id":"empty","text":"🤔"}
{"type":"assistant_response","id":"two","text":"Hello from Inkfall. The time is 3:30 pm."}
JSONL
[[ ! -s "$work/out" ]]
grep -qx 'Voca: Synthesized 2 chunks.' "$work/err"
invalid() {
    local code=0
    "$speaker" "$@" </dev/null 2>/dev/null || code=$?
    [[ $code == 2 ]]
}
invalid --model unknown
invalid --voice X
invalid --speed nan
invalid --dry-run --pcm
echo "Both models, all voices, chunking, dry run and option validation passed."
