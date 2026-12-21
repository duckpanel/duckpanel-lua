#!/usr/bin/env bash
set -euo pipefail
. "$(dirname "$0")/env.sh"
contract=${DUCKPANEL_CONTRACT:-$(./scripts/contract.sh)}

lua_env 5.5
exec node "$contract/dist/cli.js" --adapter "lua conformance/adapter.lua"
