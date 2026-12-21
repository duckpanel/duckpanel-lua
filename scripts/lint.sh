#!/bin/sh
set -eu
. "$(dirname "$0")/env.sh"
luacheck duckpanel spec conformance duckpanel_defold test/defold/*.lua
