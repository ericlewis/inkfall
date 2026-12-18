#!/bin/sh
set -eu
root=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
/usr/bin/env -u ELEVENLABS_API_KEY /usr/bin/make -s -C "$root" all >&2
exec "$root/.build/inkfall" "$@"
