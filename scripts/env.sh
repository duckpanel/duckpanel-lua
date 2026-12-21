# Source from a gate script to run from the repository root.
cd "$(dirname "$0")/.."

lua_env() {
  eval "$(luarocks --local --lua-version="$1" path)"
}
