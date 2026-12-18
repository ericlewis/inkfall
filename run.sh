#!/bin/bash
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: ./run.sh --unsafe-live [--mode complete|stream] [--voice NAME] [--pid PID] [--dry-run]

Run the Skydive response tap and local macOS speech consumer.
--unsafe-live is required because the tap briefly stops Skydive while reading events.
--dry-run still attaches to Skydive; it counts utterances without playing audio.
EOF
}

mode=complete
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
        --mode|--voice|--pid)
            option=$1
            if (($# < 2)); then
                printf 'Missing value for %s\n' "$option" >&2
                usage >&2
                exit 2
            fi
            case "$option" in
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
if [[ -n $pid && ! $pid =~ ^[1-9][0-9]*$ ]]; then
    printf 'Invalid PID: %s\n' "$pid" >&2
    exit 2
fi
if [[ $unsafe_live != true ]]; then
    printf 'Live attachment requires --unsafe-live\n' >&2
    exit 2
fi

repo_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
capture=(/usr/bin/python3 "$repo_dir/skydivemon.py" --unsafe-live)
speaker=(/usr/bin/python3 "$repo_dir/speak.py" --mode "$mode")
if [[ -n $pid ]]; then
    capture+=(--pid "$pid")
fi
if [[ -n $voice ]]; then
    speaker+=(--voice "$voice")
fi
if [[ $dry_run == true ]]; then
    speaker+=(--dry-run)
fi

"${capture[@]}" | "${speaker[@]}"
