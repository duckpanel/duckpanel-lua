#!/bin/sh
set -eu
. "$(dirname "$0")/env.sh"

# Strip internal imports, then reject any remaining use of require.
if sed -E 's/require\("duckpanel(\.[a-z0-9_]+)?"\)//g' duckpanel/*.lua | grep -w require; then
  echo "The core may only require duckpanel modules" >&2
  exit 1
fi
luajit -e 'for _, file in ipairs(arg) do assert(loadfile(file)) end' - duckpanel/*.lua </dev/null
luacheck --std luajit duckpanel
