#!/bin/sh
set -eu
. "$(dirname "$0")/env.sh"

DUCKPANEL_CONTRACT=${DUCKPANEL_CONTRACT:-$(./scripts/contract.sh)}
export DUCKPANEL_CONTRACT
./scripts/format-check.sh
./scripts/lint.sh
./scripts/test.sh
./scripts/defold-test.sh
./scripts/audit.sh
./scripts/conformance.sh
