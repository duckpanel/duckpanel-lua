#!/bin/sh
set -eu
. "$(dirname "$0")/env.sh"
tools=$(./scripts/defold.sh)
export JAVA_HOME=/opt/homebrew/opt/openjdk@21
run=$(mktemp -d "$PWD/.cache/defold/test.XXXXXXXX")
save_dir="$(node -p 'require("node:os").userInfo().homedir')/Library/Application Support/duckpanel"
snapshot() {
    if [ -d "$save_dir" ]; then
        find "$save_dir" -type f -exec shasum -a 256 {} +
    fi
}
state=
runner=
cleanup() {
    status=$?
    trap '' INT TERM HUP
    if [ -n "$runner" ]; then
        kill -TERM "$runner" 2>/dev/null || :
        wait "$runner" || :
    fi
    if [ -n "$state" ]; then
        rm -f "$state" "$state.tmp" "$state.journal" "$state.journal.tmp" || status=1
    fi
    snapshot > "$run/after"
    if ! diff -q "$run/before" "$run/after"; then
        echo "Defold tests changed the user save folder" >&2
        status=1
    fi
    rm -rf "$run"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
snapshot > "$run/before"
key=$(uuidgen)
digest=$(printf %s "$key" | shasum -a 256)
filename=${digest%% *}.json
for suffix in '' .tmp .journal .journal.tmp; do
    path="$save_dir/$filename$suffix"
    if [ -e "$path" ] || [ -L "$path" ]; then
        echo "Defold test key already in use" >&2
        exit 1
    fi
done
state="$save_dir/$filename"
cp -R test/defold/* $(sed -n "s|^include_dirs = ||p" game.project) "$run/"
cd "$run"
export TMPDIR="$run" HOME="$run"
node runner.mjs "$tools" "$key" "$filename" >engine.log 2>&1 &
runner=$!
status=0
wait "$runner" || status=$?
runner=
cat engine.log
if grep -Eq 'Target listening|Engine service started' engine.log; then
    echo "Unexpected Defold network listener" >&2
    exit 1
fi
exit "$status"
