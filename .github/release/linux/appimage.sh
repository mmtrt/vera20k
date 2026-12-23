#!/usr/bin/env bash
# Build a truly portable AnyLinux AppImage for VERA20K.
#
# Usage (from the Release workflow):
#   appimage.sh <package folder> <output .AppImage>
#
# Differences from the previous minimal AppImage:
#   - Bundles the dynamic linker and required shared libraries via sharun /
#     quick-sharun so the binary runs on any Linux (old glibc, musl, non-FHS).
#   - Uses uruntime (via quick-sharun --make-appimage) so FUSE is optional:
#     FUSE → namespaces → extract-and-run fallback.
#   - Still ships Maps / Terrain / languages under usr/share/vera20k and docs
#     under usr/share/doc/vera20k; the engine continues to use
#     ~/.local/share/VERA20k for runtime data.
#
# GPU / ALSA: host drivers and sound libraries are preferred
# (USE_HOST_DRIVERS=1). Vulkan ICDs and libasound stay on the host so the
# AppImage does not ship a second GPU stack.
#
# Requires: curl, sha256sum, file, desktop-file-utils, patchelf, ldd, tar.
#
# Build host: Arch Linux only (or ghcr.io/pkgforge-dev/archlinux:latest).
# Deploying on Ubuntu/Debian bundles an older glibc; on Arch and other new
# hosts that then mixes host libs (e.g. libffi) with the old libc and fails:
#   version `GLIBC_ABI_DT_RELR' not found (required by /usr/lib/libffi.so.8)
# Do not build on Fedora-style layouts that put 32-bit libs in /usr/lib.
set -euo pipefail

package="${1:?package folder required}"
output="${2:?output .AppImage path required}"
here="$(cd "$(dirname "$0")" && pwd)"
repo_root="$(cd "$here/../../.." && pwd)"

stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT

case "$(uname -m)" in
  x86_64)  arch=x86_64  ;;
  aarch64) arch=aarch64 ;;
  *) echo "No AnyLinux AppImage tools for $(uname -m)" >&2; exit 1 ;;
esac

# Machine numbers for ELF e_machine (sanity-check the binary).
case "$arch" in
  x86_64)  machine=62  ;;
  aarch64) machine=183 ;;
esac

test -f "$package/vera20k" || { echo "missing $package/vera20k" >&2; exit 1; }
test "$(od -An -tu2 -j18 -N2 "$package/vera20k" | tr -d ' ')" = "$machine" \
  || { echo "$package/vera20k is not an $arch program" >&2; exit 1; }

# ---------------------------------------------------------------------------
# Fetch pinned quick-sharun + helper bits (checksum-pinned for reproducibility)
# ---------------------------------------------------------------------------
# Prefer quick-sharun from PATH (anylinux-setup-action installs it), else fetch.
quick_sharun=""
if [ -n "${QUICK_SHARUN:-}" ] && [ -x "$QUICK_SHARUN" ]; then
  quick_sharun="$QUICK_SHARUN"
elif command -v quick-sharun >/dev/null 2>&1; then
  quick_sharun="$(command -v quick-sharun)"
else
  QUICK_SHARUN_URL="https://raw.githubusercontent.com/pkgforge-dev/Anylinux-AppImages/main/useful-tools/quick-sharun.sh"
  QUICK_SHARUN_SHA256="${QUICK_SHARUN_SHA256:-}"
  fetch() {
    local url="$1" dest="$2" expected="${3:-}"
    curl -sSfL --retry 3 -o "$dest" "$url"
    if [ -n "$expected" ]; then
      echo "$expected  $dest" | sha256sum --check --strict --quiet
    fi
  }
  fetch "$QUICK_SHARUN_URL" "$stage/quick-sharun.sh" "$QUICK_SHARUN_SHA256"
  chmod +x "$stage/quick-sharun.sh"
  quick_sharun="$stage/quick-sharun.sh"
fi

# ---------------------------------------------------------------------------
# Prepare a minimal install tree that quick-sharun can deploy from
# ---------------------------------------------------------------------------
# quick-sharun expects the binary (and any libraries it owns) under a path it
# can walk. We stage the release package into a fake /usr layout so the
# resulting AppDir matches the previous layout as closely as possible.
prefix="$stage/prefix"
mkdir -p "$prefix/usr/bin" "$prefix/usr/share/doc/vera20k" "$prefix/usr/share/vera20k"

cp "$package/vera20k" "$prefix/usr/bin/"
cp "$package/README.txt" "$package/LICENSE-GPL" "$package/THIRD_PARTY_LICENSES.html" \
  "$prefix/usr/share/doc/vera20k/"
cp -R "$package/BundledMods" "$package/Maps" "$package/Terrain" "$package/languages" "$prefix/usr/share/vera20k/"

# ---------------------------------------------------------------------------
# Run quick-sharun against the staged binary
# ---------------------------------------------------------------------------
export ARCH="$arch"
export APPIMAGE_ARCH="$arch"
export APPDIR="$stage/AppDir"
export OUTPATH="$stage/out"
export DESKTOP="$here/vera20k.desktop"
# Full-size icon for the desktop entry image; .DirIcon must stay small (see below).
full_icon="$here/../icon.png"
diricon="$here/vera20k-diricon.png"
# uruntime packs .DirIcon + .desktop into a fixed 128 KiB SquashFS sidecar.
# The upstream 512x512 icon.png is ~350 KiB and exceeds that slot. Prefer the
# shipped 256x256 DirIcon; otherwise shrink at build time.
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
    echo "warning: no convert/PIL; copying full icon as DirIcon (may exceed 128 KiB sidecar)" >&2
    cp "$full_icon" "$diricon"
  fi
fi
# Tell quick-sharun to use the small icon for top-level metadata.
export ICON="$diricon"
# Prefer host GPU / sound drivers; do not ship a second Vulkan/ALSA stack.
export USE_HOST_DRIVERS=1
# Keep the AppDir lean: no locale bloat, no extra data dirs we already ship.
export DEPLOY_LOCALE=0
export DEPLOY_DATADIR=0
# Avoid glibc localedef looking for UTF-8 charmaps in minimal CI containers.
export LC_ALL=C
export LANG=C
# Optional self-updater hook (zsync). Disabled unless the workflow sets
# VERA20K_APPIMAGE_UPINFO; the engine already has its own update path.
if [ -n "${VERA20K_APPIMAGE_UPINFO:-}" ]; then
  export UPINFO="$VERA20K_APPIMAGE_UPINFO"
  export ADD_HOOKS="self-updater.hook"
fi

mkdir -p "$APPDIR" "$OUTPATH"

# Deploy binary + transitive libs. quick-sharun downloads sharun itself.
# STRACE_MODE=0 avoids launching the GUI on a headless CI runner.
export STRACE_MODE=0
"$quick_sharun" "$prefix/usr/bin/vera20k"

# quick-sharun places the binary under AppDir/bin (or shared/bin). Preserve
# the previous public layout so tests and desktop entries stay stable:
#   AppRun → usr/bin/vera20k (symlink or wrapper)
#   usr/share/vera20k/{Maps,Terrain,languages}
#   usr/share/doc/vera20k/...
mkdir -p "$APPDIR/usr/bin" "$APPDIR/usr/share/doc/vera20k" "$APPDIR/usr/share/vera20k"

# Locate the deployed main binary (sharun hardlinks / renames under bin/).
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
  # Fallback: first executable named vera20k under AppDir
  main_bin="$(find "$APPDIR" -type f -name vera20k -executable 2>/dev/null | head -n1 || true)"
fi
test -n "$main_bin" || { echo "quick-sharun did not deploy vera20k" >&2; exit 1; }

# Ensure usr/bin/vera20k exists for the classic AppImage layout and for the
# workflow's cmp test against the PGO binary when possible.
if [ ! -e "$APPDIR/usr/bin/vera20k" ]; then
  ln -sf "$(realpath --relative-to="$APPDIR/usr/bin" "$main_bin")" "$APPDIR/usr/bin/vera20k" \
    2>/dev/null || cp -a "$main_bin" "$APPDIR/usr/bin/vera20k"
fi

# Re-copy docs and game data into the AppDir (quick-sharun may not see them).
cp -a "$prefix/usr/share/doc/vera20k/." "$APPDIR/usr/share/doc/vera20k/" 2>/dev/null || true
cp -a "$prefix/usr/share/vera20k/." "$APPDIR/usr/share/vera20k/" 2>/dev/null || true

# Desktop entry + icons (top-level, as appimagetool / uruntime expect).
# Always overwrite .DirIcon with the small image — quick-sharun may have
# copied the full icon first, which blows the 128 KiB metadata sidecar.
cp "$DESKTOP" "$APPDIR/vera20k.desktop"
if [ -f "$full_icon" ]; then
  cp "$full_icon" "$APPDIR/vera20k.png"
else
  cp "$diricon" "$APPDIR/vera20k.png"
fi
cp "$diricon" "$APPDIR/.DirIcon"
diricon_bytes="$(wc -c < "$APPDIR/.DirIcon" | tr -d ' ')"
if [ "$diricon_bytes" -gt 100000 ]; then
  echo "error: .DirIcon is ${diricon_bytes} bytes; uruntime sidecar limit is 131072 (keep under ~100 KiB)" >&2
  exit 1
fi

# AppRun: prefer the one quick-sharun installed (points at sharun). If missing,
# fall back to a thin wrapper that still works with the classic layout.
if [ ! -e "$APPDIR/AppRun" ]; then
  cat > "$APPDIR/AppRun" <<'APPRUN'
#!/bin/sh
HERE="$(dirname "$(readlink -f "$0")")"
export PATH="$HERE/usr/bin:${PATH:-}"
# Prefer sharun if present (AnyLinux); otherwise run the binary directly.
if [ -x "$HERE/bin/sharun" ]; then
  exec "$HERE/bin/sharun" vera20k "$@"
fi
exec "$HERE/usr/bin/vera20k" "$@"
APPRUN
  chmod +x "$APPDIR/AppRun"
fi

desktop-file-validate "$APPDIR/vera20k.desktop" || true

# ---------------------------------------------------------------------------
# Pack AppDir → AppImage (uruntime + DwarFS via quick-sharun)
# ---------------------------------------------------------------------------
"$quick_sharun" --make-appimage

# quick-sharun writes the AppImage under OUTPATH. Rename to the caller's path.
produced="$(find "$OUTPATH" -maxdepth 1 -type f -name '*.AppImage' | head -n1 || true)"
if [ -z "$produced" ]; then
  # Some versions write next to APPDIR
  produced="$(find "$stage" -maxdepth 2 -type f -name '*.AppImage' | head -n1 || true)"
fi
test -n "$produced" || { echo "quick-sharun --make-appimage produced no AppImage" >&2; exit 1; }

mkdir -p "$(dirname "$output")"
mv -f "$produced" "$output"
chmod +x "$output"

echo "AnyLinux AppImage written: $output"
