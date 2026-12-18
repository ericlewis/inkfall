#!/bin/bash
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: ./run.sh --unsafe-live [--pipe | --tts say|realtime|none] [--mode complete|stream] [--voice NAME] [--pid PID] [--dry-run]

Run the Skydive response tap and the selected speech consumer.
--unsafe-live is required because the tap briefly stops Skydive while reading events.
--pipe writes response JSON Lines directly to stdout for another consumer.
--tts none writes the tap's JSON Lines directly to stdout for piping.
--tts realtime sends completed replies to the OpenAI Realtime API when not in dry-run mode.
--dry-run still attaches to Skydive; it makes no speech, Realtime API request, or sound.
EOF
}

mode=complete
tts=say
pipe_requested=false
tts_requested=false
voice=
pid=
dry_run=false
unsafe_live=false

while (($#)); do
    case "$1" in
        --help|-h)
            usage
            exit 0
            ;;
        --unsafe-live)
            unsafe_live=true
            shift
            ;;
        --pipe)
            pipe_requested=true
            tts=none
            shift
            ;;
        --tts|--mode|--voice|--pid)
            option=$1
            if (($# < 2)); then
                printf 'Missing value for %s\n' "$option" >&2
                usage >&2
                exit 2
            fi
            case "$option" in
                --tts) tts_requested=true; tts=$2 ;;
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
        *)
            printf 'Unknown option: %s\n' "$1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

if [[ $mode != complete && $mode != stream ]]; then
    printf 'Invalid mode: %s\n' "$mode" >&2
    exit 2
fi
if [[ $pipe_requested == true && $tts_requested == true ]]; then
    printf '%s\n' '--pipe and --tts select different output paths; use one.' >&2
    exit 2
fi
if [[ $tts != say && $tts != realtime && $tts != none ]]; then
    printf 'Invalid TTS renderer: %s\n' "$tts" >&2
    exit 2
fi
if [[ $tts == realtime && $mode == stream ]]; then
    printf 'Realtime playback requires completed reply text; use --mode complete.\n' >&2
    exit 2
fi
if [[ $tts == none && ( $mode == stream || $dry_run == true || -n $voice ) ]]; then
    printf 'Raw JSONL output does not accept speech options.\n' >&2
    exit 2
fi
if [[ -n $pid && ! $pid =~ ^[1-9][0-9]*$ ]]; then
    printf 'Invalid PID: %s\n' "$pid" >&2
    exit 2
fi
if [[ $unsafe_live != true ]]; then
    printf 'Live attachment requires --unsafe-live\n' >&2
    exit 2
fi
if [[ $tts == realtime && $dry_run != true && -z ${OPENAI_API_KEY:-} ]]; then
    printf 'Realtime playback requires OPENAI_API_KEY in the environment.\n' >&2
    exit 2
fi

repo_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
capture=(/usr/bin/python3 "$repo_dir/inkfall.py" --unsafe-live)
if [[ -n $pid ]]; then
    capture+=(--pid "$pid")
fi
if [[ $tts == none ]]; then
    exec "${capture[@]}"
fi
if [[ $tts == say ]]; then
    speaker=(/usr/bin/python3 "$repo_dir/speak.py" --mode "$mode")
else
    source="$repo_dir/adapters/realtime/RealtimeSpeaker.swift"
    binary="$repo_dir/.build/RealtimeSpeaker"
    if [[ ! -f $source ]]; then
        printf 'Missing Realtime speaker source: %s\n' "$source" >&2
        exit 1
    fi
    if [[ ! -x $binary || $source -nt $binary ]]; then
        mkdir -p "$repo_dir/.build"
        temporary_binary="$binary.tmp.$$"
        trap 'rm -f "$temporary_binary"' EXIT
        xcrun swiftc -parse-as-library -O "$source" -o "$temporary_binary"
        mv "$temporary_binary" "$binary"
    fi
    speaker=("$binary")
fi
if [[ -n $voice ]]; then
    speaker+=(--voice "$voice")
fi
if [[ $dry_run == true ]]; then
    speaker+=(--dry-run)
fi

"${capture[@]}" | "${speaker[@]}"
