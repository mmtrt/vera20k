#!/usr/bin/env bash
# Build a portable AnyLinux AppImage for VERA20K with quick-sharun.
#
# Usage:
#   appimage.sh <package folder> <output .AppImage>
#
# Expects:
#   - Arch Linux (or ghcr.io/pkgforge-dev/archlinux:latest)
#   - quick-sharun already on PATH (anylinux-setup-action / pacman install)
#   - package folder containing: vera20k, README.txt, LICENSE-GPL,
#     THIRD_PARTY_LICENSES.html, Maps/, Terrain/, languages/ (optional)
#
# quick-sharun deploys the binary, generates AppRun, and packs the AppImage.
# This script does not download quick-sharun and does not rewrite AppRun.
#
# GPU/ALSA: USE_HOST_DRIVERS=1 keeps Vulkan ICDs and host sound on the host.
# DirIcon: uruntime metadata sidecar is 128 KiB; use the 256x256
# vera20k-diricon.png (not the full 512x512 icon.png).
set -euo pipefail

package="${1:?package folder required}"
output="${2:?output .AppImage path required}"
here="$(cd "$(dirname "$0")" && pwd)"

stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT

case "$(uname -m)" in
  x86_64)  arch=x86_64  machine=62  ;;
  aarch64) arch=aarch64 machine=183 ;;
  *) echo "No AnyLinux AppImage tools for $(uname -m)" >&2; exit 1 ;;
esac

test -f "$package/vera20k" || { echo "missing $package/vera20k" >&2; exit 1; }
test "$(od -An -tu2 -j18 -N2 "$package/vera20k" | tr -d ' ')" = "$machine" \
  || { echo "$package/vera20k is not an $arch program" >&2; exit 1; }

# ---------------------------------------------------------------------------
# quick-sharun must already be installed (Arch container + anylinux-setup-action)
# ---------------------------------------------------------------------------
if [ -n "${QUICK_SHARUN:-}" ] && [ -x "$QUICK_SHARUN" ]; then
  quick_sharun="$QUICK_SHARUN"
elif command -v quick-sharun >/dev/null 2>&1; then
  quick_sharun="$(command -v quick-sharun)"
else
  echo "quick-sharun not found on PATH. Use ghcr.io/pkgforge-dev/archlinux" >&2
  echo "and pkgforge-dev/anylinux-setup-action (do not download in this script)." >&2
  exit 1
fi

# ---------------------------------------------------------------------------
# Stage package into a prefix for deployment
# ---------------------------------------------------------------------------
prefix="$stage/prefix"
mkdir -p "$prefix/usr/bin" "$prefix/usr/share/doc/vera20k" "$prefix/usr/share/vera20k"
cp "$package/vera20k" "$prefix/usr/bin/"
cp "$package/README.txt" "$package/LICENSE-GPL" "$package/THIRD_PARTY_LICENSES.html" \
  "$prefix/usr/share/doc/vera20k/"
cp -R "$package/BundledMods" "$package/Maps" "$package/Terrain" "$package/languages" "$prefix/usr/share/vera20k/"

# ---------------------------------------------------------------------------
# Icons: small .DirIcon for uruntime sidecar; full icon for the desktop image
# ---------------------------------------------------------------------------
full_icon="$here/../icon.png"
diricon="$here/vera20k-diricon.png"
if [ ! -f "$diricon" ]; then
  diricon="$stage/diricon.png"
  if command -v convert >/dev/null 2>&1; then
    convert "$full_icon" -resize 256x256 "$diricon"
  elif command -v magick >/dev/null 2>&1; then
    magick "$full_icon" -resize 256x256 "$diricon"
  elif python3 -c 'from PIL import Image' 2>/dev/null; then
    python3 - "$full_icon" "$diricon" <<'PY'
from PIL import Image
import sys
Image.open(sys.argv[1]).convert("RGBA").resize((256, 256), Image.Resampling.LANCZOS).save(
    sys.argv[2], optimize=True, compress_level=9
)
PY
  else
    echo "error: need vera20k-diricon.png or ImageMagick/PIL to build a small .DirIcon" >&2
    exit 1
  fi
fi

# ---------------------------------------------------------------------------
# Deploy with quick-sharun (creates AppDir + AppRun; we do not touch AppRun)
# ---------------------------------------------------------------------------
export ARCH="$arch"
export APPIMAGE_ARCH="$arch"
export APPDIR="$stage/AppDir"
export OUTPATH="$stage/out"
export DESKTOP="$here/vera20k.desktop"
export ICON="$diricon"
export USE_HOST_DRIVERS=1
export DEPLOY_LOCALE=0
export DEPLOY_DATADIR=0
export DEPLOY_PULSE=1
export STRACE_MODE=0
export LC_ALL=C
export LANG=C

if [ -n "${VERA20K_APPIMAGE_UPINFO:-}" ]; then
  export UPINFO="$VERA20K_APPIMAGE_UPINFO"
  export ADD_HOOKS="self-updater.hook"
fi

mkdir -p "$APPDIR" "$OUTPATH"
"$quick_sharun" "$prefix/usr/bin/vera20k"

# ---------------------------------------------------------------------------
# Layout: docs / game data / icons (AppRun left as quick-sharun wrote it)
# ---------------------------------------------------------------------------
mkdir -p "$APPDIR/usr/bin" "$APPDIR/usr/share/doc/vera20k" "$APPDIR/usr/share/vera20k"

main_bin=""
for candidate in \
  "$APPDIR/bin/vera20k" \
  "$APPDIR/shared/bin/vera20k" \
  "$APPDIR/usr/bin/vera20k"
do
  if [ -e "$candidate" ]; then
    main_bin="$candidate"
    break
  fi
done
if [ -z "$main_bin" ]; then
  main_bin="$(find "$APPDIR" -type f -name vera20k -executable 2>/dev/null | head -n1 || true)"
fi
test -n "$main_bin" || { echo "quick-sharun did not deploy vera20k" >&2; exit 1; }

if [ ! -e "$APPDIR/usr/bin/vera20k" ]; then
  ln -sf "$(realpath --relative-to="$APPDIR/usr/bin" "$main_bin")" "$APPDIR/usr/bin/vera20k" \
    2>/dev/null || cp -a "$main_bin" "$APPDIR/usr/bin/vera20k"
fi

cp -a "$prefix/usr/share/doc/vera20k/." "$APPDIR/usr/share/doc/vera20k/" 2>/dev/null || true
cp -a "$prefix/usr/share/vera20k/." "$APPDIR/usr/share/vera20k/" 2>/dev/null || true

# Desktop + icons. Overwrite .DirIcon with the small image even if quick-sharun
# already placed ICON (same path). Never put the 512x512 icon in .DirIcon.
cp "$DESKTOP" "$APPDIR/vera20k.desktop"
if [ -f "$full_icon" ]; then
  cp "$full_icon" "$APPDIR/vera20k.png"
else
  cp "$diricon" "$APPDIR/vera20k.png"
fi
cp "$diricon" "$APPDIR/.DirIcon"
diricon_bytes="$(wc -c < "$APPDIR/.DirIcon" | tr -d ' ')"
if [ "$diricon_bytes" -gt 100000 ]; then
  echo "error: .DirIcon is ${diricon_bytes} bytes; uruntime sidecar limit is 131072" >&2
  exit 1
fi

# AppRun must already exist from quick-sharun — do not recreate it.
test -e "$APPDIR/AppRun" || { echo "quick-sharun did not create AppRun" >&2; exit 1; }
desktop-file-validate "$APPDIR/vera20k.desktop" || true

# ---------------------------------------------------------------------------
# Pack AppDir → AppImage
# ---------------------------------------------------------------------------
"$quick_sharun" --make-appimage

produced="$(find "$OUTPATH" -maxdepth 1 -type f -name '*.AppImage' | head -n1 || true)"
if [ -z "$produced" ]; then
  produced="$(find "$stage" -maxdepth 2 -type f -name '*.AppImage' | head -n1 || true)"
fi
test -n "$produced" || { echo "quick-sharun --make-appimage produced no AppImage" >&2; exit 1; }

mkdir -p "$(dirname "$output")"
mv -f "$produced" "$output"
chmod +x "$output"
echo "AnyLinux AppImage written: $output"
