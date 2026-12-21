#!/bin/sh
set -eu
. "$(dirname "$0")/env.sh"
stylua --check .
