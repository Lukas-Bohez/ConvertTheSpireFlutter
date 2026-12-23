#!/usr/bin/env bash
# Packages the Linux release after `flutter build linux --release`:
#
#   ConvertTheSpireReborn-linux-x64.tar.gz      extract, run ./convert_the_spire_reborn
#   ConvertTheSpireReborn-linux-x86_64.AppImage  one file: make it executable, run it
#
# Both carry libmpv (the player) and every library it needs that a standard
# desktop install does not have, so the app starts on Ubuntu 22.04 and later
# (and distributions of the same age) with nothing to install. The libraries
# come from the build machine: run this on the OLDEST system the release
# supports (Ubuntu 22.04), so they are never newer than what they run next to.
#
# Left out, because every desktop has them and they must match the system:
# glibc, libstdc++, the graphics drivers, GTK and the libraries under it, and
# a few more (see "Libraries" below). scripts/smoke_test_linux.sh starts the
# result on clean Ubuntu releases.
#
# Usage: scripts/package_linux.sh [output-dir]   (default: dist/)
# Needs: patchelf, file, curl (for the AppImage tool).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$(mkdir -p "${1:-$ROOT/dist}" && cd "${1:-$ROOT/dist}" && pwd)"
APP=convert_the_spire_reborn
NAME=ConvertTheSpireReborn
APP_ID=io.github.Lukas_Bohez.ConvertTheSpireFlutter

case "$(uname -m)" in
  x86_64) FLUTTER_ARCH=x64; APPIMAGE_ARCH=x86_64 ;;
  aarch64) FLUTTER_ARCH=arm64; APPIMAGE_ARCH=aarch64 ;;
  *) echo "Unsupported machine: $(uname -m)" >&2; exit 1 ;;
esac
BUNDLE="$ROOT/build/linux/$FLUTTER_ARCH/release/bundle"
[ -x "$BUNDLE/$APP" ] || { echo "No release build at $BUNDLE: run flutter build linux --release first" >&2; exit 1; }
VERSION=$(sed -n 's/^version:[[:space:]]*//p' "$ROOT/pubspec.yaml" | tr -d '\r' | cut -d+ -f1)

# Without its own mallinfo() the program closes when the in-app browser reports
# on a heap of more than 2 GiB (#69).
if ! nm -D --defined-only "$BUNDLE/$APP" | grep -E ' T mallinfo$' >/dev/null; then
  echo "$APP does not export mallinfo: see linux/runner/CMakeLists.txt" >&2
  exit 1
fi

STAGE="$OUT/$NAME"
rm -rf "$STAGE"
cp -a "$BUNDLE" "$STAGE"

# The browser's Chromium (CEF, lib/libcef.so) comes with its debug information:
# 1.4 GB, of which the program uses none.
if [ -f "$STAGE/lib/libcef.so" ]; then
  command -v strip >/dev/null || { echo "strip (binutils) is needed" >&2; exit 1; }
  chmod u+w "$STAGE/lib/libcef.so"
  strip --strip-unneeded "$STAGE/lib/libcef.so"
fi

# --- Libraries -------------------------------------------------------------
#
# Every library the program and its libraries load comes along, except:
#
# 1. What GTK loads: libflutter_linux_gtk.so's dependencies. Every system
#    that runs the app has GTK 3, and these must be the system's own: an
#    older copy taken along would stand in for its newer one.
# 2. The AppImage project's exclude list: glibc, libstdc++, the graphics
#    drivers' libraries, X11 and the like. libjack is taken along after all:
#    libmpv needs it, and many desktops do not have it.
# 3. Libraries that talk to a part of the system and must match it (sound
#    servers, GStreamer and its plugins, the SVG library the icon loaders
#    use). Keep the older XML and Nettle SONAMEs used by bundled media
#    libraries, even when the host uses newer SONAMEs.
#
# The tray library, libsecret, libva, the Vulkan loader (it finds the
# system's drivers itself), the X11 extensions mpv uses and the like do come
# along: not every desktop has them, and nothing of the system's loads them
# in their place. scripts/smoke_test_linux.sh checks the result on
# clean Ubuntu releases that have only GTK, sound and graphics.

# From https://github.com/AppImageCommunity/pkg2appimage/blob/19e30b276ffedf4d3b4b56bc6320f463625a74f8/excludelist
EXCLUDE_LIST='
ld-linux.so.2 ld-linux-x86-64.so.2 ld-linux-aarch64.so.1 libanl.so.1
libBrokenLocale.so.1 libcidn.so.1 libc.so.6 libdl.so.2 libm.so.6
libmvec.so.1 libnss_compat.so.2 libnss_dns.so.2 libnss_files.so.2
libnss_hesiod.so.2 libnss_nisplus.so.2 libnss_nis.so.2 libpthread.so.0
libresolv.so.2 librt.so.1 libthread_db.so.1 libutil.so.1 libstdc++.so.6
libGL.so.1 libEGL.so.1 libGLdispatch.so.0 libGLX.so.0 libOpenGL.so.0
libdrm.so.2 libglapi.so.0 libgbm.so.1 libxcb.so.1 libX11.so.6
libX11-xcb.so.1 libwayland-client.so.0 libasound.so.2 libfontconfig.so.1
libfreetype.so.6 libharfbuzz.so.0 libcom_err.so.2 libexpat.so.1
libgcc_s.so.1 libgpg-error.so.0 libICE.so.6 libSM.so.6 libusb-1.0.so.0
libuuid.so.1 libz.so.1 libpipewire-0.3.so.0 libxcb-dri3.so.0
libxcb-dri2.so.0 libfribidi.so.0 libgmp.so.10
'
EXCLUDE_PATTERNS='
^libpulse\.so ^libpulse-simple\.so ^libpulsecommon-
^libgst[a-z]*-1\.0\.so ^liborc-0\.4\.so ^libssl\.so ^libcrypto\.so
^libgnutls\.so ^libnettle\.so ^libhogweed\.so ^libtasn1\.so ^libp11-kit\.so
^libidn2\.so ^libunistring\.so ^libxml2\.so ^librsvg-2\.so ^libdbus-1\.so
^libsystemd\.so ^libudev\.so ^libgcrypt\.so ^libkrb5 ^libk5crypto
^libgssapi_krb5 ^libkeyutils ^libcrypt\.so
'
GTK_LIBS=$(ldd "$STAGE/lib/libflutter_linux_gtk.so" | awk '/=> \// { print $1 }' | tr '\n' ' ')

# Rename these dependencies before shipping them. Some distros use the same
# SONAME with newer symbols (e.g. Ubuntu 24.04's Nettle), while CachyOS can
# lack the old SONAME altogether. System libraries must load their own copy.
#
# libjpeg.so.8 is one of the second kind: Debian and Ubuntu build libjpeg-turbo
# with the version 8 ABI, Fedora and openSUSE ship it as libjpeg.so.62. libmpv
# needs it, and GTK's own chain (gdk-pixbuf) does too, which is why it was
# left out as "the system's" -- and the app did not start on Fedora (#55).
# Taken along under its own name, libmpv gets this copy and GTK keeps the
# system's.
# libwebp.so.7 hit the same wall: the libavcodec/libwebpmux that ship with the
# app need it, and the guard below caught it.
#
# libssl.so.3 / libcrypto.so.3: Fedora 45 moved to OpenSSL 4 (libssl.so.4) and
# has no .3 at all, so the bundled FFmpeg that asks for it could not load.
# They stay in the exclude patterns for everything else; as COMPAT_LIBS they
# are shipped under a private name that only our own libraries ask for.
COMPAT_LIBS=(libxml2.so.2 libnettle.so.8 libhogweed.so.6 libbsd.so.0 libmd.so.0 libjpeg.so.8 libwebp.so.7 libssl.so.3 libcrypto.so.3)

excluded() {
  local name="$1"
  local compat
  for compat in "${COMPAT_LIBS[@]}"; do
    [[ "$name" == "$compat" ]] && return 1
  done
  case " $(echo $EXCLUDE_LIST) $GTK_LIBS " in *" $name "*) return 0 ;; esac
  local pattern
  for pattern in $EXCLUDE_PATTERNS; do
    [[ "$name" =~ $pattern ]] && return 0
  done
  return 1
}

# Everything the program and its libraries load, with where the build
# machine has it (ldd lists the whole tree).
needed() {
  {
    ldd "$STAGE/$APP"
    find "$STAGE/lib" -maxdepth 1 -name '*.so*' -type f ! -name libapp.so -print0 \
      | xargs -0 -n1 ldd 2>/dev/null
  } | awk '/=> \// { print $1, $3 }' | sort -u
}

nss_dir=
take_needed() {
  local added=0
  while read -r soname path; do
    [ -e "$STAGE/lib/$soname" ] && continue
    excluded "$soname" && continue
    cp -L "$path" "$STAGE/lib/$soname"
    if [ "$soname" = libnss3.so ]; then
      nss_dir=$(dirname "$(readlink -f "$path")")
    fi
    echo "   $soname"
    added=$((added + 1))
  done < <(needed)
  echo "   $added libraries"
}

echo "== Taking libraries along"
take_needed

# NSS loads these modules by name. Use the directory the linker resolved for
# libnss3 so the modules and their libraries come from the same installation.
if [ -n "$nss_dir" ]; then
  for module in libsoftokn3.so libfreebl3.so libfreeblpriv3.so libnssckbi.so libnssdbm3.so; do
    [ -e "$STAGE/lib/$module" ] && continue
    for path in "$nss_dir/$module" "$nss_dir/nss/$module"; do
      [ -f "$path" ] || continue
      cp -L "$path" "$STAGE/lib/$module"
      echo "   $module (NSS)"
      break
    done
  done
  # What those modules load in turn (libsqlite3 for the key database).
  take_needed
fi

# Retarget only bundled ELF files. Leave system GTK, GnuTLS and their
# dependency chains to resolve against the host libraries.
for soname in "${COMPAT_LIBS[@]}"; do
  [ -f "$STAGE/lib/$soname" ] || continue
  private_name="libcts_${soname#lib}"
  mv "$STAGE/lib/$soname" "$STAGE/lib/$private_name"
  chmod u+w "$STAGE/lib/$private_name"
  patchelf --set-soname "$private_name" "$STAGE/lib/$private_name"
done

retarget_compat() {
  local elf="$1" soname private_name
  local needed
  needed=$(patchelf --print-needed "$elf")
  for soname in "${COMPAT_LIBS[@]}"; do
    private_name="libcts_${soname#lib}"
    if [ -f "$STAGE/lib/$private_name" ] && grep -Fxq "$soname" <<< "$needed"; then
      patchelf --replace-needed "$soname" "$private_name" "$elf"
    fi
  done
}

# The program finds them in lib/, and each library its own in the same
# folder. libapp.so is the compiled Dart code: no dependencies, left as it is.
retarget_compat "$STAGE/$APP"
patchelf --set-rpath '$ORIGIN/lib' "$STAGE/$APP"
find "$STAGE/lib" -maxdepth 1 -name '*.so*' -type f ! -name libapp.so -print0 \
  | while IFS= read -r -d '' so; do
      if [[ "$(file -b "$so")" == ELF* ]]; then
        chmod u+w "$so"
        retarget_compat "$so"
        patchelf --set-rpath '$ORIGIN' "$so"
      fi
    done

# Nothing may be missing here. Whether the left-out libraries are on other
# systems is what the smoke test checks.
missing=$(cd "$STAGE" && { ldd "./$APP"; find lib -maxdepth 1 -name '*.so*' -type f ! -name libapp.so -print0 | xargs -0 -n1 ldd 2>/dev/null; } | grep 'not found' | sort -u || true)
if [ -n "$missing" ]; then
  echo "Missing libraries:" >&2
  echo "$missing" >&2
  exit 1
fi

# A library whose SONAME differs between distributions must never be left to
# the system when something we ship asks for it by that name (#55: libjpeg.so.8).
fragile=$(cd "$STAGE" && for f in "$APP" lib/*.so*; do
    [ -f "$f" ] && [ "$f" != lib/libapp.so ] && patchelf --print-needed "$f" 2>/dev/null \
      | grep -E '^(libjpeg\.so\.8|libtiff\.so\.[0-9]+|libwebp\.so\.[0-9]+|libssl\.so\.[0-9]+|libcrypto\.so\.[0-9]+)$' \
      | sed "s|^|$f needs |"
  done || true)
if [ -n "$fragile" ]; then
  echo "Libraries that are named differently on other distributions are left to the system:" >&2
  echo "$fragile" >&2
  echo "Add them to COMPAT_LIBS." >&2
  exit 1
fi

# --- Icon and menu entry -----------------------------------------------------

# The menu entry and icon are the ones in linux/packaging and assets/icons
# (scripts/make_app_icons.py), which a Flatpak installs too.
cp "$ROOT/assets/icons/linux/256x256/$APP_ID.png" "$STAGE/$APP_ID.png"
cp "$ROOT/linux/packaging/$APP_ID.desktop" "$STAGE/$APP_ID.desktop"
echo "X-AppImage-Version=$VERSION" >> "$STAGE/$APP_ID.desktop"
if command -v desktop-file-validate >/dev/null; then
  desktop-file-validate "$STAGE/$APP_ID.desktop"
fi

# --- tar.gz ----------------------------------------------------------------

TARBALL="$OUT/$NAME-linux-$FLUTTER_ARCH.tar.gz"
tar -C "$OUT" -czf "$TARBALL" "$NAME"
echo "== $(du -h "$TARBALL" | cut -f1)  $TARBALL"

# --- AppImage --------------------------------------------------------------

APPDIR="$OUT/AppDir"
rm -rf "$APPDIR"
cp -a "$STAGE" "$APPDIR"
ln -s "$APP" "$APPDIR/AppRun"
ln -s "$APP_ID.png" "$APPDIR/.DirIcon"

TOOLS="$OUT/.tools"
mkdir -p "$TOOLS"
TOOL="$TOOLS/appimagetool-$APPIMAGE_ARCH.AppImage"
RUNTIME="$TOOLS/runtime-$APPIMAGE_ARCH"
# Fixed versions. The runtime is the static one: the AppImage then runs
# without libfuse2, which Ubuntu 22.04 and later do not install.
[ -f "$TOOL" ] || curl -fsSL -o "$TOOL" \
  "https://github.com/AppImage/appimagetool/releases/download/1.9.1/appimagetool-$APPIMAGE_ARCH.AppImage"
[ -f "$RUNTIME" ] || curl -fsSL -o "$RUNTIME" \
  "https://github.com/AppImage/type2-runtime/releases/download/20251108/runtime-$APPIMAGE_ARCH"
chmod +x "$TOOL"

APPIMAGE="$OUT/$NAME-linux-$APPIMAGE_ARCH.AppImage"
rm -f "$APPIMAGE"
# Extracted, so the build machine needs no FUSE either.
APPIMAGE_EXTRACT_AND_RUN=1 ARCH=$APPIMAGE_ARCH "$TOOL" --no-appstream \
  --runtime-file "$RUNTIME" "$APPDIR" "$APPIMAGE"
chmod +x "$APPIMAGE"
rm -rf "$APPDIR"
echo "== $(du -h "$APPIMAGE" | cut -f1)  $APPIMAGE"
