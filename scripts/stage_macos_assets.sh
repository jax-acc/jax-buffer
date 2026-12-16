#!/usr/bin/env bash
# Assemble into an empty Contents/Resources. Never merge with a stale bundle.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
CHECKER="$SCRIPT_DIR/check_runtime_assets.py"
[[ $# -eq 1 && "$1" == */Contents/Resources ]] || {
  echo "Usage: $0 <app>/Contents/Resources" >&2
  exit 2
}
dest="$1"
mkdir -p "$dest"
if [[ -L "$dest" || -n "$(ls -A "$dest")" ]]; then
  echo "Expected empty Resources directory: $dest" >&2
  exit 1
fi

src="$(python3 "$CHECKER" --print-root)"
python3 "$CHECKER" --assets-dir "$src"
rsync -a --exclude=.DS_Store "$src/" "$dest/assets/"
cmp "$src/runtime_assets_manifest.json" "$dest/assets/runtime_assets_manifest.json"
python3 "$CHECKER" --assets-dir "$dest/assets"
# Finder and the DMG require a top-level icon outside the single asset tree.
icon="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["icons"]["appIcon"])' "$dest/assets/runtime_assets_manifest.json")"
cp "$dest/assets/$icon" "$dest/AppIcon.icns"
