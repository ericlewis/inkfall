#!/bin/bash
# One explicit, optional download. Playback never contacts a model host.
set -euo pipefail
unset ELEVENLABS_API_KEY HF_TOKEN HUGGING_FACE_HUB_TOKEN
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
src=$(cd -- "$(dirname -- "$0")" && pwd -P)
root=$(cd -- "$src/../.." && pwd -P)
build="$root/.build"
mkdir -p "$build"
stage=$(mktemp -d "$build/prepare-voca.XXXXXX")
trap 'rm -r -- "$stage"' EXIT
cd "$stage"
mkdir data ort out out/licenses

tiny=https://huggingface.co/oddadmix/tiny-voca-english/resolve/fdc1245c29917d7fc71192ebf7103370ca2a3195
micro=https://huggingface.co/oddadmix/micro-voca-english/resolve/6656fde34e341069bf168724e19e4044bd733fb3
upstream=8ecb8f250ef9a7fea00a885662b80053e9de81ed
download() {
    printf 'url = "%s"\noutput = "%s"\n' "$1" "$2" >> downloads
}
download https://github.com/microsoft/onnxruntime/releases/download/v1.32.0/onnxruntime-osx-arm64-1.32.0.tgz ort.tgz
download https://registry.npmjs.org/@esbuild/darwin-arm64/-/darwin-arm64-0.28.2.tgz esbuild.tgz
download "https://codeload.github.com/n4ze3m/tiny-voca/tar.gz/$upstream" upstream.tgz
download "$tiny/onnx/model.onnx" tiny.onnx
download "$micro/onnx/model.onnx" micro.onnx
download "$tiny/onnx/model.json" data/model.json
download "$tiny/LICENSE" data/LICENSE
download "$tiny/code/dizione/LICENSE" data/LICENSE.dizione
for file in align.json g2p.json g2p.npz homographs.json lexicon.tsv LICENSE.cmudict LICENSE.homograph-data; do
    download "$tiny/phonemizer/$file" "data/$file"
done
for name in abbreviations chat endings exceptions function_words homograph_fixes homograph_rules letters phrases units; do
    download "$tiny/code/dizione/data/$name.txt" "data/$name.txt"
done

echo "Downloading and verifying Tiny Voca, Micro Voca, Dizione and ONNX Runtime…"
curl -qfsSL --proto '=https' --retry 2 --parallel --parallel-max 5 --config downloads
shasum -a 256 --check --quiet "$src/SHA256SUMS"

tar -xzf ort.tgz --strip-components 1 -C ort
tar -xzf esbuild.tgz package/bin/esbuild
tar -xzf upstream.tgz "tiny-voca-$upstream/js" "tiny-voca-$upstream/LICENSE"
cp data/LICENSE* ort/ThirdPartyNotices.txt out/licenses/
cp ort/LICENSE out/licenses/LICENSE.onnxruntime
cp "tiny-voca-$upstream/LICENSE" out/licenses/LICENSE.tiny-voca
cp -R "tiny-voca-$upstream/js/dizione" .
cp "tiny-voca-$upstream/js/text.js" "$src/frontend.js" .
unzip -q data/g2p.npz -d g2p
./package/bin/esbuild frontend.js --bundle --global-name=Voca --loader:.npy=binary \
    --loader:.tsv=text --outfile=out/frontend.bundle.js

target=arm64-apple-macosx14.0
xcrun clang++ -std=c++17 -target "$target" -O2 -I ort/include -c "$src/Voca.cpp" -o Voca.o
xcrun swiftc -parse-as-library -package-name Inkfall -swift-version 5 -target "$target" -O \
    -import-objc-header "$src/Voca.h" "$src/VocaSpeaker.swift" \
    "$root/adapters/voca/VocaStream.swift" \
    "$root/Sources/InkfallCore/SpeechEngine.swift" "$root/Sources/InkfallCore/AdapterCatalog.swift" \
    "$root/adapters/elevenlabs/PCMPlayer.swift" Voca.o -L ort/lib -lonnxruntime -lc++ \
    -Xlinker -rpath -Xlinker '@executable_path' -o out/speak
cp -L ort/lib/libonnxruntime.1.dylib out/
mv tiny.onnx micro.onnx out/
for model in tiny micro; do
    echo '{"type":"assistant_response","id":"test","text":"Hello from Inkfall."}' |
        out/speak --model "$model" --dry-run
done

mkdir -p "$build/voca"
cp -R out/licenses "$build/voca/"
mv out/*onnx out/*.js out/*.dylib out/speak "$build/voca/"
echo "Ready. Run ./run.sh --list-engines or rebuild the menu app with ./menu.sh."
