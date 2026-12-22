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
# Preferred build host: Arch Linux (or the workflow Ubuntu container with
# the tools installed). Do not build on Fedora-style layouts that put 32-bit
# libs in /usr/lib.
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
QUICK_SHARUN_URL="https://raw.githubusercontent.com/pkgforge-dev/Anylinux-AppImages/main/useful-tools/quick-sharun.sh"
# Pin the script content by hashing after download; update the hash when
# intentionally bumping the Anylinux tools.
QUICK_SHARUN_SHA256="${QUICK_SHARUN_SHA256:-}"  # optional pin; empty = accept latest

fetch() {
  local url="$1" dest="$2" expected="${3:-}"
  curl -sSfL --retry 3 -o "$dest" "$url"
  if [ -n "$expected" ]; then
    echo "$expected  $dest" | sha256sum --check --strict --quiet
  fi
}

fetch "$QUICK_SHARUN_URL" "$stage/quick-sharun.sh" "$QUICK_SHARUN_SHA256"
chmod +x "$stage/quick-sharun.sh"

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
  "$prefix/usr/share/doc/vera20k/" 2>/dev/null || true
# Maps / Terrain / languages are required for a complete package.
for d in Maps Terrain languages; do
  if [ -d "$package/$d" ]; then
    cp -a "$package/$d" "$prefix/usr/share/vera20k/"
  fi
done

# ---------------------------------------------------------------------------
# Run quick-sharun against the staged binary
# ---------------------------------------------------------------------------
export ARCH="$arch"
export APPIMAGE_ARCH="$arch"
export APPDIR="$stage/AppDir"
export OUTPATH="$stage/out"
export DESKTOP="$here/vera20k.desktop"
export ICON="$here/../icon.png"
# Prefer host GPU / sound drivers; do not ship a second Vulkan/ALSA stack.
export USE_HOST_DRIVERS=1
# Keep the AppDir lean: no locale bloat, no extra data dirs we already ship.
export DEPLOY_LOCALE=0
export DEPLOY_DATADIR=0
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
"$stage/quick-sharun.sh" "$prefix/usr/bin/vera20k"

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

# Desktop entry + icon (top-level, as appimagetool expects).
if [ ! -f "$APPDIR/vera20k.desktop" ]; then
  cp "$DESKTOP" "$APPDIR/vera20k.desktop"
fi
if [ ! -f "$APPDIR/vera20k.png" ]; then
  cp "$ICON" "$APPDIR/vera20k.png"
fi
if [ ! -f "$APPDIR/.DirIcon" ]; then
  cp "$ICON" "$APPDIR/.DirIcon"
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
"$stage/quick-sharun.sh" --make-appimage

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
