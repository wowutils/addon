#!/usr/bin/env sh
# Runs the busted specs in spec/ inside Docker (Lua 5.1, like the game client).
# Extra arguments go to busted, e.g. `tools/test/run.sh spec/reservesFormat_spec.lua`.
set -e
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
docker build -q -t wowutils-addon-test "$here" >/dev/null
# MSYS_NO_PATHCONV keeps Git Bash on Windows from rewriting the container paths
MSYS_NO_PATHCONV=1 docker run --rm -v "$root:/addon:ro" wowutils-addon-test "$@"
