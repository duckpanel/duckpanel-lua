#!/bin/sh
set -eu
version=1.9.8
release=67542769598a1b794877c96f740f3f527f63f491
dir=".cache/defold/$version"
mkdir -p "$dir"
fetch() {
    file="$dir/${1##*/}"
    if [ ! -f "$file" ]; then
        curl -fsSL "https://d.defold.com/archive/stable/$release/$1" -o "$file.part"
        if ! echo "$2  $file.part" | shasum -a 256 -c - >&2; then
            rm -f "$file.part"
            exit 1
        fi
        mv "$file.part" "$file"
    else
        echo "$2  $file" | shasum -a 256 -c - >&2
    fi
}
fetch bob/bob.jar c36df0dfbc3a437a2313c9661ae88b0924aea16e536304e1ac5dec5d22d7e8a3
fetch engine/arm64-macos/dmengine_headless d98153f4e3fd0d5271d9f5f60f3d30759634a572b633e942e35aa4143c4da2c3
chmod +x "$dir/dmengine_headless"
echo "$PWD/$dir"
