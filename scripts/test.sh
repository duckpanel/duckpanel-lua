#!/bin/sh
set -eu
. "$(dirname "$0")/env.sh"

run_specs() (
  lua_env "$1"
  TZ=Pacific/Auckland "$2" -e 'require("busted.runner")({ standalone = false })'
)

run_specs 5.1 luajit
run_specs 5.5 lua
