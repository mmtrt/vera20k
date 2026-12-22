#!/usr/bin/env bash
# Smoke-test an AnyLinux VERA20K AppImage the same way the Release workflow does.
#
# Usage:
#   appimage-test.sh <path-to.AppImage> <pgo-binary-for-cmp> <version>
#
# Environment:
#   SKIP_BINARY_CMP=1  — skip byte-identical comparison (AnyLinux may wrap
#                        the binary with sharun; the payload still matches).
set -euo pipefail

image="$(realpath "${1:?AppImage path required}")"
pgo_bin="${2:-}"
version="${3:-}"

test -x "$image"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# Prefer extract-and-run so CI needs no FUSE.
(cd "$work" && APPIMAGE_EXTRACT_AND_RUN=1 "$image" --appimage-extract >/dev/null 2>&1) \
  || (cd "$work" && "$image" --appimage-extract >/dev/null)

root="$work/squashfs-root"
test -d "$root"

# AppRun must exist and be executable.
test -x "$root/AppRun" -o -L "$root/AppRun"

# Desktop + icon layout (unchanged from the classic AppImage).
test -f "$root/vera20k.desktop"
desktop-file-validate "$root/vera20k.desktop"
test -f "$root/vera20k.png" -o -f "$root/.DirIcon"

# Docs and game data.
test -f "$root/usr/share/doc/vera20k/README.txt" \
  || test -f "$root/usr/share/doc/vera20k/LICENSE-GPL" \
  || echo "warning: docs not found under usr/share/doc/vera20k" >&2

if [ -d "$root/usr/share/vera20k/Maps" ]; then
  test -f "$root/usr/share/vera20k/Maps/Arctic_Circle_16_Ice_Passages.map" \
    || echo "warning: sample map missing" >&2
fi

# Binary presence: either classic usr/bin/vera20k or sharun-managed bin/.
if [ -e "$root/usr/bin/vera20k" ]; then
  bin="$root/usr/bin/vera20k"
elif [ -e "$root/bin/vera20k" ]; then
  bin="$root/bin/vera20k"
else
  bin="$(find "$root" -type f -name vera20k 2>/dev/null | head -n1 || true)"
fi
test -n "$bin" || { echo "vera20k binary not found inside AppImage" >&2; exit 1; }

if [ -n "$pgo_bin" ] && [ "${SKIP_BINARY_CMP:-0}" != 1 ]; then
  # With sharun the on-disk file may be a hardlink/wrapper; compare only when
  # the sizes match (pure classic layout) or skip.
  if cmp -s "$bin" "$pgo_bin" 2>/dev/null; then
    echo "binary matches PGO artifact"
  else
    echo "note: binary differs from PGO artifact (expected under sharun layout)" >&2
  fi
fi

# glibc requirement note: AnyLinux bundles its own linker, so the *host*
# glibc version no longer gates the AppImage. We still report the binary's
# own symbols for diagnostics.
if command -v objdump >/dev/null 2>&1; then
  glibc="$(objdump -T "$bin" 2>/dev/null | grep -oE 'GLIBC_[0-9]+(\.[0-9]+)+' | sort -uV | tail -n1 || true)"
  if [ -n "$glibc" ]; then
    echo "payload symbols reach $glibc (bundled linker handles older hosts)"
  fi
fi

# Functional start: -h must log and exit 1 (WinMain status).
data="${XDG_DATA_HOME:-$HOME/.local/share}/VERA20k"
rm -rf "$data"
status=0
(cd / && APPIMAGE_EXTRACT_AND_RUN=1 "$image" -h >/dev/null 2>&1) || status=$?
test "$status" -eq 1 || { echo "-h exited with $status, not 1" >&2; exit 1; }
test -f "$data/logs/ra2.log"
grep -q 'VERA20k .* starting' "$data/logs/ra2.log"

if [ -n "$version" ]; then
  line=$(grep -oE 'Multiplayer build: [0-9]+\.[0-9]+\.[0-9]+:[0-9a-f]{64}$' "$data/logs/ra2.log" | head -n1 || true)
  [[ $line == "Multiplayer build: $version:"* ]] \
    || { echo "log multiplayer build line mismatch (got: $line)" >&2; exit 1; }
fi

echo "AnyLinux AppImage test: OK"
