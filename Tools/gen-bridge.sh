#!/bin/bash
# Writes Sources/Neva/Engine/BridgeScript.swift from Tools/bridge/*.js, the readable
# source of the script the app runs: its parts, joined in file-name order (00-, 10-, …).
# build.sh calls this before every build, and GitHub Actions checks that the committed
# copy matches. Edit the parts, never the Swift copy.
set -euo pipefail
cd "$(dirname "$0")/.."
# The same order everywhere (the tests sort the names the same way).
export LC_ALL=C
PARTS=(Tools/bridge/*.js)
OUT="Sources/Neva/Engine/BridgeScript.swift"

[ -e "${PARTS[0]}" ] || { echo "Tools/bridge/ has no .js parts." >&2; exit 1; }
for p in "${PARTS[@]}"; do
  if grep -q '"""#' "$p"; then
    echo "$p contains \"\"\"# and can't be embedded in a Swift raw string." >&2
    exit 1
  fi
  # Joined as they are: a part without a last line break would run into the next one.
  if [ -n "$(tail -c 1 "$p")" ]; then
    echo "$p must end with a line break." >&2
    exit 1
  fi
done

{
  cat <<'HEAD'
// Generated from Tools/bridge/*.js — YouTube Music's data API, run by the app in its own
// JavaScriptCore context (NativeCore). No web page is involved.

enum BridgeScript {
    static let source: String = #"""
HEAD
  cat "${PARTS[@]}"
  cat <<'TAIL'
"""#

    /// Evaluated before `source`: the one browser global the script expects.
    static let nativePrelude = "var window = globalThis;"
}
TAIL
} > "$OUT.tmp"

if cmp -s "$OUT.tmp" "$OUT"; then
  rm -f "$OUT.tmp"
else
  mv "$OUT.tmp" "$OUT"
  echo "▸ BridgeScript.swift, Tools/bridge/ parçalarından yenilendi"
fi
