#!/usr/bin/env bash
# Smoke-test a VERA20K AppImage.
#   appimage-test.sh <AppImage> [pgo-binary] [version]
set -euo pipefail

image="$(realpath "${1:?AppImage required}")"
version="${3:-}"

test -x "$image"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

(cd "$work" && APPIMAGE_EXTRACT_AND_RUN=1 "$image" --appimage-extract >/dev/null 2>&1) \
  || (cd "$work" && "$image" --appimage-extract >/dev/null)
root="$work/squashfs-root"
test -e "$root/AppRun"
test -f "$root/vera20k.desktop"

data="${XDG_DATA_HOME:-$HOME/.local/share}/VERA20k"
rm -rf "$data"
status=0
(cd / && APPIMAGE_EXTRACT_AND_RUN=1 "$image" -h >/dev/null 2>&1) || status=$?
test "$status" -eq 1
grep -q 'VERA20k .* starting' "$data/logs/ra2.log"

if [ -n "$version" ]; then
  line=$(grep -oE 'Multiplayer build: [0-9]+\.[0-9]+\.[0-9]+:[0-9a-f]{64}$' "$data/logs/ra2.log" | head -n1 || true)
  [[ $line == "Multiplayer build: $version:"* ]]
fi

echo "AppImage test: OK"
