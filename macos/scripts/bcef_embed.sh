#!/bin/bash
# Copies the Chromium Embedded Framework and the five CEF helper apps into the
# host .app bundle and code-signs them. Added to the Runner target as a build
# phase by BetterChromiumCef.post_install (see macos/better_chromium_cef.rb).
#
# The phase is idempotent: the framework and helpers are only re-copied and
# re-signed when their inputs change. Touching signed nested code on a build
# where Xcode skips re-signing the app would invalidate the app's seal.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MACOS_DIR="$(dirname "$SCRIPT_DIR")"
CEF_OUT="$MACOS_DIR/third_party/cef"

log() { echo "[better_chromium_cef] $*"; }
fail() { echo "error: [better_chromium_cef] $*" >&2; exit 1; }

: "${TARGET_BUILD_DIR:?must run inside an Xcode build phase}"
APP="$TARGET_BUILD_DIR/$WRAPPER_NAME"
FRAMEWORKS="$APP/Contents/Frameworks"
EXE="$EXECUTABLE_NAME"
FW_NAME="Chromium Embedded Framework.framework"
HELPER_SUFFIXES=("" " (GPU)" " (Renderer)" " (Plugin)" " (Alerts)")
HELPER_ID_SUFFIXES=("" ".gpu" ".renderer" ".plugin" ".alerts")

# CEF cannot run inside the macOS App Sandbox.
ENT="${CODE_SIGN_ENTITLEMENTS:-}"
if [ -n "$ENT" ] && [ -f "$PROJECT_DIR/$ENT" ] && \
   /usr/libexec/PlistBuddy -c "Print :com.apple.security.app-sandbox" "$PROJECT_DIR/$ENT" 2>/dev/null | grep -q true; then
  fail "App Sandbox is enabled in $ENT. Set com.apple.security.app-sandbox to false (CEF does not support the App Sandbox)."
fi

ARCH_LIST=(${ARCHS})
if [ "${ONLY_ACTIVE_ARCH:-NO}" = "YES" ] && [ -n "${NATIVE_ARCH_ACTUAL:-}" ]; then
  ARCH_LIST=("$NATIVE_ARCH_ACTUAL")
fi
for arch in "${ARCH_LIST[@]}"; do
  [ -d "$CEF_OUT/$arch" ] && [ -f "$CEF_OUT/$arch-build/bcef_helper" ] || \
    "$SCRIPT_DIR/bcef_prepare.sh" "$arch"
done
FIRST="${ARCH_LIST[0]}"

mkdir -p "$FRAMEWORKS" "$DERIVED_FILE_DIR"

# --- Signing setup ------------------------------------------------------------
SIGN=YES
[ "${CODE_SIGNING_ALLOWED:-YES}" = "NO" ] && SIGN=NO
IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:-}"
[ -n "$IDENTITY" ] || IDENTITY="-"
SIGN_OPTS=(--force --sign "$IDENTITY" --timestamp=none)
HELPER_OPTS=()
if [ "${ENABLE_HARDENED_RUNTIME:-NO}" = "YES" ]; then
  SIGN_OPTS=(--force --sign "$IDENTITY" --options runtime)
  HELPER_OPTS=(--entitlements "$SCRIPT_DIR/helper.entitlements")
fi
SIGN_KEY="$SIGN $IDENTITY ${ENABLE_HARDENED_RUNTIME:-NO}"

# --- Framework ----------------------------------------------------------------
SRC_FW="$CEF_OUT/$FIRST/Release/$FW_NAME"
[ -d "$SRC_FW" ] || fail "missing $SRC_FW"
FW_STAMP="$DERIVED_FILE_DIR/bcef_framework_stamp"
FW_WANT="$(readlink "$CEF_OUT/$FIRST") ${ARCH_LIST[*]} $SIGN_KEY"
if [ ! -f "$FW_STAMP" ] || [ "$(cat "$FW_STAMP")" != "$FW_WANT" ] || \
   [ ! -f "$FRAMEWORKS/$FW_NAME/Versions/A/Resources/Info.plist" ]; then
  log "Embedding $FW_NAME (${ARCH_LIST[*]})"
  rm -rf "$FRAMEWORKS/$FW_NAME"
  ditto "$SRC_FW" "$FRAMEWORKS/$FW_NAME"
  if [ ${#ARCH_LIST[@]} -gt 1 ]; then
    # Universal build: lipo every Mach-O inside the framework.
    while IFS= read -r -d '' f; do
      rel="${f#"$FRAMEWORKS/$FW_NAME/"}"
      if file -b "$f" | grep -q 'Mach-O'; then
        inputs=()
        for arch in "${ARCH_LIST[@]}"; do
          inputs+=("$CEF_OUT/$arch/Release/$FW_NAME/$rel")
        done
        lipo -create "${inputs[@]}" -output "$f"
      fi
    done < <(find "$FRAMEWORKS/$FW_NAME" -type f -print0)
  fi
  # CEF ships a "shallow" bundle; Xcode only accepts versioned macOS
  # frameworks. Move everything under Versions/A and link it back up.
  (
    cd "$FRAMEWORKS/$FW_NAME"
    mkdir -p Versions/A
    for item in "Chromium Embedded Framework" Libraries Resources; do
      mv "$item" "Versions/A/$item"
    done
    ln -s A Versions/Current
    for item in "Chromium Embedded Framework" Libraries Resources; do
      ln -s "Versions/Current/$item" "$item"
    done
  )
  if [ "$SIGN" = YES ]; then
    log "Signing $FW_NAME with identity '$IDENTITY'"
    find "$FRAMEWORKS/$FW_NAME/Versions/A/Libraries" -type f \( -name '*.dylib' -o -name '*.so' \) -print0 | \
      while IFS= read -r -d '' lib; do codesign "${SIGN_OPTS[@]}" "$lib"; done
    codesign "${SIGN_OPTS[@]}" "$FRAMEWORKS/$FW_NAME"
  fi
  echo "$FW_WANT" > "$FW_STAMP"
fi

# --- Helper apps --------------------------------------------------------------
HELPER_BIN="$DERIVED_FILE_DIR/bcef_helper"
helper_inputs=()
for arch in "${ARCH_LIST[@]}"; do helper_inputs+=("$CEF_OUT/$arch-build/bcef_helper"); done
lipo -create "${helper_inputs[@]}" -output "$HELPER_BIN.new"
BUNDLE_ID="${PRODUCT_BUNDLE_IDENTIFIER:-dev.betterchromium.app}"
HELPER_STAMP="$DERIVED_FILE_DIR/bcef_helper_stamp"
HELPER_WANT="$(shasum -a 1 "$HELPER_BIN.new" | cut -d' ' -f1) $EXE $BUNDLE_ID $SIGN_KEY"
helpers_present=YES
for suffix in "${HELPER_SUFFIXES[@]}"; do
  [ -x "$FRAMEWORKS/$EXE Helper$suffix.app/Contents/MacOS/$EXE Helper$suffix" ] || helpers_present=NO
done

if [ "$helpers_present" = NO ] || [ ! -f "$HELPER_STAMP" ] || [ "$(cat "$HELPER_STAMP")" != "$HELPER_WANT" ]; then
  mv "$HELPER_BIN.new" "$HELPER_BIN"
  log "Embedding helper apps"
  for i in "${!HELPER_SUFFIXES[@]}"; do
    suffix="${HELPER_SUFFIXES[$i]}"
    id_suffix="${HELPER_ID_SUFFIXES[$i]}"
    name="$EXE Helper$suffix"
    dir="$FRAMEWORKS/$name.app/Contents"
    rm -rf "$FRAMEWORKS/$name.app"
    mkdir -p "$dir/MacOS"
    cp "$HELPER_BIN" "$dir/MacOS/$name"
    cat > "$dir/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleDisplayName</key><string>$name</string>
  <key>CFBundleExecutable</key><string>$name</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID.helper$id_suffix</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>$name</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSEnvironment</key><dict><key>MallocNanoZone</key><string>0</string></dict>
  <key>LSFileQuarantineEnabled</key><true/>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><string>1</string>
  <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
</dict>
</plist>
PLIST
    if [ "$SIGN" = YES ]; then
      codesign "${SIGN_OPTS[@]}" ${HELPER_OPTS[@]+"${HELPER_OPTS[@]}"} "$FRAMEWORKS/$name.app"
    fi
  done
  echo "$HELPER_WANT" > "$HELPER_STAMP"
else
  rm -f "$HELPER_BIN.new"
fi
log "CEF is embedded in $WRAPPER_NAME"
