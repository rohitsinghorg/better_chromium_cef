#!/bin/bash
# Downloads the pinned CEF distribution, verifies it, and builds the static
# libcef_dll_wrapper plus the sub-process helper for every requested arch.
#
# Run automatically by the pod's "before compile" script phase, or by hand:
#   macos/scripts/bcef_prepare.sh arm64 [x86_64]
#
# Environment:
#   BETTER_CHROMIUM_CEF_CACHE  where downloads/builds are kept
#                              (default ~/Library/Caches/better_chromium_cef)
#   BETTER_CHROMIUM_CEF_DIST_<arch>  use an already-extracted CEF distribution
#                              (e.g. BETTER_CHROMIUM_CEF_DIST_arm64=/opt/cef)
#
# Outputs (stable paths used by the podspec / embed script):
#   <plugin>/macos/third_party/cef/<arch>        -> CEF distribution root
#   <plugin>/macos/third_party/cef/<arch>-build  -> libcef_dll_wrapper.a, bcef_helper

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MACOS_DIR="$(dirname "$SCRIPT_DIR")"
PLUGIN_DIR="$(dirname "$MACOS_DIR")"
VERSION_FILE="$PLUGIN_DIR/native/cef_version.env"
CACHE="${BETTER_CHROMIUM_CEF_CACHE:-$HOME/Library/Caches/better_chromium_cef}"
OUT="$MACOS_DIR/third_party/cef"

log() { echo "[better_chromium_cef] $*"; }
fail() { echo "error: [better_chromium_cef] $*" >&2; exit 1; }

# shellcheck disable=SC1090
source "$VERSION_FILE"
[ -n "${CEF_VERSION:-}" ] || fail "CEF_VERSION missing in $VERSION_FILE"

# Optional per-app override, e.g. a CEF build with proprietary codecs
# (see tool/cef_codecs). Looked up next to the app's Podfile/Xcode project.
APP_CONFIG="${BETTER_CHROMIUM_CEF_CONFIG:-}"
if [ -z "$APP_CONFIG" ]; then
  for candidate in "${PODS_ROOT:-/nonexistent}/../better_chromium_cef.env" \
                   "${PROJECT_DIR:-/nonexistent}/better_chromium_cef.env"; do
    if [ -f "$candidate" ]; then APP_CONFIG="$candidate"; break; fi
  done
fi
if [ -n "$APP_CONFIG" ]; then
  # shellcheck disable=SC1090
  source "$APP_CONFIG"
  log "Using CEF configuration from $APP_CONFIG"
fi

# Inside Xcode, honour ONLY_ACTIVE_ARCH so debug builds fetch a single arch.
ARCHS_IN=("$@")
if [ "${ONLY_ACTIVE_ARCH:-NO}" = "YES" ] && [ -n "${NATIVE_ARCH_ACTUAL:-}" ]; then
  ARCHS_IN=("$NATIVE_ARCH_ACTUAL")
fi
if [ ${#ARCHS_IN[@]} -eq 0 ]; then
  ARCHS_IN=("$(uname -m)")
fi

# Build tools must not inherit Xcode's per-target environment.
CLEAN_ENV=(env -i "PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
  "HOME=$HOME" "DEVELOPER_DIR=${DEVELOPER_DIR:-$(xcode-select -p)}" "TMPDIR=${TMPDIR:-/tmp}")

command -v cmake >/dev/null 2>&1 || [ -x /opt/homebrew/bin/cmake ] || [ -x /usr/local/bin/cmake ] \
  || fail "cmake is required (brew install cmake)"

mkdir -p "$CACHE" "$OUT"

prepare_arch() {
  local arch="$1" platform sha dist_name dist build helper_src
  case "$arch" in
    arm64) platform=macosarm64 ;;
    x86_64) platform=macosx64 ;;
    *) fail "unsupported architecture: $arch" ;;
  esac
  local sha_var="CEF_SHA1_${platform}"
  sha="${!sha_var:-}"
  dist_name="cef_binary_${CEF_VERSION}_${platform}_minimal"
  # A custom build (CEF_URL_<platform>) is cached separately from the stock
  # distribution with the same version.
  local url_var="CEF_URL_${platform}"
  local url="${!url_var:-}"
  local dir_name="$dist_name"
  if [ -n "$url" ]; then
    [ -n "$sha" ] || fail "CEF_URL_${platform} needs CEF_SHA1_${platform}"
    dir_name="${dist_name}-custom-${sha:0:10}"
  else
    url="https://cef-builds.spotifycdn.com/${dist_name//+/%2B}.tar.bz2"
  fi

  local override_var="BETTER_CHROMIUM_CEF_DIST_${arch}"
  if [ -n "${!override_var:-}" ]; then
    dist="${!override_var}"
    [ -d "$dist/include" ] || fail "$override_var does not point at a CEF distribution"
  else
    dist="$CACHE/$dir_name"
    if [ ! -f "$dist/.bcef_complete" ]; then
      local archive="$CACHE/$dir_name.tar.bz2"
      if [ ! -f "$archive" ] || [ "$(shasum -a 1 "$archive" | cut -d' ' -f1)" != "$sha" ]; then
        log "Downloading CEF $CEF_VERSION ($platform) from $url. This happens once."
        curl -fL --retry 3 --progress-bar -o "$archive.part" "$url" || fail "download failed: $url"
        mv "$archive.part" "$archive"
      fi
      local got
      got="$(shasum -a 1 "$archive" | cut -d' ' -f1)"
      [ "$got" = "$sha" ] || { rm -f "$archive"; fail "checksum mismatch for $dist_name (got $got, want $sha)"; }
      log "Extracting $dir_name"
      rm -rf "$dist" "$dist.tmp"
      mkdir -p "$dist.tmp"
      tar -xjf "$archive" -C "$dist.tmp"
      local top
      top="$(find "$dist.tmp" -mindepth 1 -maxdepth 1 -type d | head -1)"
      [ -d "$top/include" ] || fail "$archive is not a CEF binary distribution"
      mv "$top" "$dist"
      rm -rf "$dist.tmp"
      touch "$dist/.bcef_complete"
      rm -f "$archive"
    fi
  fi

  build="$CACHE/build/$dir_name"
  if [ ! -f "$build/libcef_dll_wrapper.a" ]; then
    log "Building libcef_dll_wrapper ($arch)"
    rm -rf "$build/cmake"
    mkdir -p "$build/cmake"
    "${CLEAN_ENV[@]}" cmake -S "$dist" -B "$build/cmake" -G "Unix Makefiles" \
      -DPROJECT_ARCH="$arch" -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_OSX_DEPLOYMENT_TARGET=13.0 >"$build/cmake.log" 2>&1 \
      || { cat "$build/cmake.log"; fail "cmake configure failed"; }
    "${CLEAN_ENV[@]}" cmake --build "$build/cmake" --target libcef_dll_wrapper \
      -j "$(sysctl -n hw.ncpu)" >>"$build/cmake.log" 2>&1 \
      || { tail -50 "$build/cmake.log"; fail "libcef_dll_wrapper build failed"; }
    cp "$(find "$build/cmake" -name libcef_dll_wrapper.a | head -1)" "$build/libcef_dll_wrapper.a"
  fi

  helper_src="$PLUGIN_DIR/native/helper/bcef_helper_main.cc"
  if [ ! -f "$build/bcef_helper" ] || [ "$helper_src" -nt "$build/bcef_helper" ]; then
    log "Building sub-process helper ($arch)"
    "${CLEAN_ENV[@]}" xcrun clang++ -std=c++20 -O2 -DNDEBUG -arch "$arch" \
      -mmacosx-version-min=13.0 -I"$dist" "$helper_src" "$build/libcef_dll_wrapper.a" \
      -framework AppKit -o "$build/bcef_helper" || fail "helper build failed"
  fi

  ln -sfn "$dist" "$OUT/$arch"
  ln -sfn "$build" "$OUT/$arch-build"
}

for arch in "${ARCHS_IN[@]}"; do
  prepare_arch "$arch"
done
log "CEF ready for: ${ARCHS_IN[*]}"
