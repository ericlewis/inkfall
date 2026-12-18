#!/bin/bash
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: ./run.sh --unsafe-live [--pid PID] [--pipe | --tts say|elevenlabs|realtime] [options]
       ./run.sh --stdin [--tts say|elevenlabs|realtime] [options]

  --unsafe-live   Attach to Skydive. LLDB pauses the app to copy each event.
  --pipe          Write JSON Lines to stdout without speech (also --tts none).
  --stdin         Read JSON Lines from stdin without attaching to Skydive.
  --tts say       Use macOS speech locally (default).
  --tts elevenlabs  Send completed lines to ElevenLabs using ELEVENLABS_API_KEY.
  --tts realtime    Send completed lines to OpenAI using OPENAI_API_KEY.
  --voice NAME    Mac voice, ElevenLabs voice ID (or ELEVENLABS_VOICE_ID),
                  or OpenAI voice (default marin).
  --mode MODE     complete (default) or stream (sentence chunks for say).
  --dry-run       Skip speech and API calls. --unsafe-live still attaches.
EOF
}

usage_error() {
    printf '%s\n' "$1" >&2
    exit 2
}

input=
tts=
mode=complete
voice=
pid=
dry_run=false
while (($#)); do
    case "$1" in
        --help|-h)
            usage
            exit 0
            ;;
        --unsafe-live|--stdin)
            [[ -z $input ]] || usage_error 'Select one input: --unsafe-live or --stdin.'
            input=$1
            shift
            ;;
        --pipe)
            [[ -z $tts ]] || usage_error 'Select one output: --pipe or --tts.'
            tts=none
            shift
            ;;
        --tts|--mode|--voice|--pid)
            [[ $# -ge 2 && -n $2 && $2 != --* ]] || usage_error "Missing value for $1"
            case "$1" in
                --tts)
                    [[ -z $tts ]] || usage_error 'Select one output: --pipe or --tts.'
                    tts=$2
                    ;;
                --mode) mode=$2 ;;
                --voice) voice=$2 ;;
                --pid) pid=$2 ;;
            esac
            shift 2
            ;;
        --dry-run)
            dry_run=true
            shift
            ;;
        *) usage_error "Unknown option: $1" ;;
    esac
done

tts=${tts:-say}
[[ -n $input ]] || usage_error 'Use --unsafe-live for Skydive or --stdin for piped JSON Lines.'
[[ $mode == complete || $mode == stream ]] || usage_error "Invalid mode: $mode"
if [[ -n $pid && ( $input != --unsafe-live || ! $pid =~ ^[1-9][0-9]*$ ) ]]; then
    usage_error '--pid requires --unsafe-live and a positive process ID.'
fi

repo_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
capture=(/usr/bin/env -u ELEVENLABS_API_KEY -u OPENAI_API_KEY /usr/bin/python3 "$repo_dir/inkfall.py" --unsafe-live)
if [[ -n $pid ]]; then
    capture+=(--pid "$pid")
fi

case "$tts" in
    none)
        if [[ $input != --unsafe-live || $mode == stream || $dry_run == true || -n $voice ]]; then
            usage_error 'Use --pipe with --unsafe-live and no speech options.'
        fi
        exec "${capture[@]}"
        ;;
    say)
        unset ELEVENLABS_API_KEY OPENAI_API_KEY
        speaker=(/usr/bin/python3 "$repo_dir/adapters/say/speak.py" --mode "$mode")
        ;;
    elevenlabs|realtime)
        [[ $mode == complete ]] || usage_error 'Only say supports --mode stream.'
        if [[ $tts == elevenlabs ]]; then
            unset OPENAI_API_KEY
            voice=${voice:-${ELEVENLABS_VOICE_ID:-}}
            if [[ $dry_run != true ]]; then
                [[ -n ${ELEVENLABS_API_KEY:-} ]] || usage_error 'Set ELEVENLABS_API_KEY for ElevenLabs playback.'
                [[ -n $voice ]] || usage_error 'Pass --voice VOICE_ID or set ELEVENLABS_VOICE_ID.'
            fi
            if [[ -n $voice && ! $voice =~ ^[a-zA-Z0-9_-]{1,128}$ ]]; then
                usage_error 'Invalid ElevenLabs voice ID.'
            fi
            name=ElevenLabsSpeaker
            sources=("$repo_dir/adapters/elevenlabs/ElevenLabsStream.swift")
        else
            unset ELEVENLABS_API_KEY
            if [[ $dry_run != true && -z ${OPENAI_API_KEY:-} ]]; then
                usage_error 'Set OPENAI_API_KEY for Realtime playback.'
            fi
            name=RealtimeSpeaker
            sources=()
        fi
        sources+=("$repo_dir/adapters/PCMPlayer.swift" "$repo_dir/adapters/$tts/$name.swift")
        binary="$repo_dir/.build/$name"
        rebuild=false
        for file in "${sources[@]}"; do
            [[ -f $file ]] || usage_error "Missing adapter source: $file"
            if [[ ! -x $binary || $file -nt $binary ]]; then
                rebuild=true
            fi
        done
        if [[ $rebuild == true ]]; then
            mkdir -p "$repo_dir/.build"
            temp=$(mktemp "$binary.XXXXXX")
            trap 'rm -f "$temp"' EXIT
            /usr/bin/env -u OPENAI_API_KEY -u ELEVENLABS_API_KEY xcrun swiftc -parse-as-library -O "${sources[@]}" -o "$temp"
            mv "$temp" "$binary"
        fi
        speaker=("$binary")
        ;;
    *) usage_error "Invalid TTS renderer: $tts" ;;
esac

if [[ -n $voice ]]; then
    speaker+=(--voice "$voice")
fi
if [[ $dry_run == true ]]; then
    speaker+=(--dry-run)
fi
if [[ $input == --stdin ]]; then
    exec "${speaker[@]}"
fi
# Keep the tap PID so a failed adapter can release LLDB even when no more
# replies arrive. This private FIFO only carries data in memory.
channel=$(mktemp -d)
trap 'rm -f "$channel/replies"; rmdir "$channel"' EXIT
mkfifo "$channel/replies"
"${capture[@]}" > "$channel/replies" &
tap=$!
speaker_status=0
"${speaker[@]}" < "$channel/replies" || speaker_status=$?
if ((speaker_status != 0)); then
    kill -TERM "$tap" 2>/dev/null || true
    wait "$tap" || true
    exit "$speaker_status"
fi
wait "$tap"
