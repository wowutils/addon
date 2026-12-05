# Runs the busted specs in spec/ inside Docker (Lua 5.1, like the game client).
# Extra arguments go to busted, e.g. `tools/test/run.ps1 spec/reservesFormat_spec.lua`.
$ErrorActionPreference = "Stop"
$root = (Resolve-Path "$PSScriptRoot/../..").Path
docker build -q -t wowutils-addon-test $PSScriptRoot | Out-Null
docker run --rm -v "${root}:/addon:ro" wowutils-addon-test @args
exit $LASTEXITCODE
