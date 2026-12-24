#!/usr/bin/env bash
# Pack a release folder into an AnyLinux AppImage (Arch + quick-sharun).
#
#   appimage.sh <package folder> <output .AppImage>
#
# Requires quick-sharun on PATH (anylinux-setup-action on
# ghcr.io/pkgforge-dev/archlinux). Does not download tools or rewrite AppRun.
set -euo pipefail

package="${1:?package folder required}"
output="${2:?output .AppImage path required}"
here="$(cd "$(dirname "$0")" && pwd)"

stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT

case "$(uname -m)" in
  x86_64)  arch=x86_64  machine=62  ;;
  aarch64) arch=aarch64 machine=183 ;;
  *) echo "unsupported arch: $(uname -m)" >&2; exit 1 ;;
esac

test -f "$package/vera20k"
test "$(od -An -tu2 -j18 -N2 "$package/vera20k" | tr -d ' ')" = "$machine"

quick_sharun="$(command -v quick-sharun)"
test -n "$quick_sharun"

prefix="$stage/prefix"
mkdir -p "$prefix/usr/bin" "$prefix/usr/share/doc/vera20k" "$prefix/usr/share/vera20k"
cp "$package/vera20k" "$prefix/usr/bin/"
cp "$package/README.txt" "$package/LICENSE-GPL" "$package/THIRD_PARTY_LICENSES.html" \
  "$prefix/usr/share/doc/vera20k/" 2>/dev/null || true
for d in BundledMods Maps Terrain languages; do
  [ -d "$package/$d" ] && cp -a "$package/$d" "$prefix/usr/share/vera20k/"
done

# uruntime metadata slot is 128 KiB — shrink icon for .DirIcon
diricon="$stage/diricon.png"
convert "$here/../icon.png" -resize 256x256 "$diricon"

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

mkdir -p "$APPDIR" "$OUTPATH"
"$quick_sharun" "$prefix/usr/bin/vera20k"

mkdir -p "$APPDIR/usr/share/doc/vera20k" "$APPDIR/usr/share/vera20k"
cp -a "$prefix/usr/share/doc/vera20k/." "$APPDIR/usr/share/doc/vera20k/" 2>/dev/null || true
cp -a "$prefix/usr/share/vera20k/." "$APPDIR/usr/share/vera20k/" 2>/dev/null || true
cp "$DESKTOP" "$APPDIR/vera20k.desktop"
cp "$here/../icon.png" "$APPDIR/vera20k.png"
cp "$diricon" "$APPDIR/.DirIcon"

"$quick_sharun" --make-appimage

produced="$(find "$OUTPATH" -maxdepth 1 -type f -name '*.AppImage' | head -n1)"
test -n "$produced"
mkdir -p "$(dirname "$output")"
mv -f "$produced" "$output"
chmod +x "$output"
echo "AppImage: $output"
