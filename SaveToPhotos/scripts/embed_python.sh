#!/bin/bash
# Port of BeeWare's Python.xcframework/build/utils.sh for this project.
# iOS cannot load a bare .so, so every extension module becomes a framework with
# a .fwork placeholder left behind for the stdlib's AppleFrameworkLoader.
# Runs as a post-compile phase: after resources are copied, before Xcode embeds
# and signs frameworks.
set -euo pipefail

XCF="${SRCROOT}/Vendor/Python.xcframework"
DEST="${CODESIGNING_FOLDER_PATH}"

if [ ! -d "$XCF" ]; then
  echo "error: Vendor/Python.xcframework is missing - the downloader engine cannot be embedded"
  exit 1
fi

if [ "${EFFECTIVE_PLATFORM_NAME}" = "-iphonesimulator" ]; then
  if [ -d "$XCF/ios-arm64-simulator" ]; then SLICE="ios-arm64-simulator"; else SLICE="ios-arm64_x86_64-simulator"; fi
  SIGN_MODE="adhoc"
else
  SLICE="ios-arm64"
  SIGN_MODE="none"
fi
# BeeWare's own utils.sh uses $PLATFORM_FAMILY_NAME, which is "iOS" with a capital
# I; the template file is iOS-dylib-Info-template.plist.
FAMILY="iOS"
ARCH="${ARCHS%% *}"
echo "embedding Python: slice $SLICE arch $ARCH sign $SIGN_MODE"

TEMPLATE="$XCF/build/${FAMILY}-dylib-Info-template.plist"
if [ ! -f "$TEMPLATE" ]; then
  echo "error: $TEMPLATE is missing"
  ls -la "$XCF/build"
  exit 1
fi

mkdir -p "$DEST/python/lib"
rsync -au "$XCF/lib/" "$DEST/python/lib/" --exclude 'libpython*.dylib'
if [ ! -d "$XCF/$SLICE/lib-$ARCH" ]; then
  echo "error: $XCF/$SLICE/lib-$ARCH is missing"
  exit 1
fi
FIRST_SO=$(find "$XCF/$SLICE/lib-$ARCH" -name "*.so" 2>/dev/null | head -1 || true)
if [ -n "$FIRST_SO" ]; then
  ARCHS_IN_BINARY=$(lipo -archs "$FIRST_SO" 2>/dev/null || echo "unknown")
  echo "extension modules: $ARCHS_IN_BINARY"
  case "$ARCHS_IN_BINARY" in
    *"$ARCH"*) ;;
    *) echo "error: extension modules are $ARCHS_IN_BINARY but ARCHS is $ARCH"; exit 1 ;;
  esac
fi
rsync -au "$XCF/$SLICE/lib-$ARCH/" "$DEST/python/lib/" --exclude 'libpython*.dylib'

LIBDIR=$(ls -1 "$DEST/python/lib" | grep -E '^python3\.[0-9]+$' | head -1 || true)
if [ -z "$LIBDIR" ]; then
  echo "error: no python3.x stdlib was installed"
  exit 1
fi
if [ ! -f "$DEST/python/lib/$LIBDIR/os.py" ]; then
  echo "error: os.py missing - the stdlib is not where the app expects it"
  exit 1
fi
if ! ls "$DEST/python/lib/$LIBDIR"/_sysconfigdata__ios_*.py >/dev/null 2>&1; then
  echo "error: _sysconfigdata for iOS is missing from the stdlib"
  exit 1
fi

SITE="${SRCROOT}/Vendor/python-site"
if [ -d "$SITE" ]; then
  MACHO=$(find "$SITE" \( -name "*.so" -o -name "*.dylib" \) | head -5 || true)
  if [ -n "$MACHO" ]; then
    echo "error: site-packages contains compiled binaries that cannot run on iOS:"
    echo "$MACHO"
    exit 1
  fi
  rm -rf "$DEST/python/lib/$LIBDIR/site-packages"
  rsync -a "$SITE/" "$DEST/python/lib/$LIBDIR/site-packages/"
fi

sign_framework() {
  local path="$1"
  if [ -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]; then
    /usr/bin/codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" ${OTHER_CODE_SIGN_FLAGS:-} \
      -o runtime --timestamp=none --preserve-metadata=identifier,entitlements,flags \
      --generate-entitlement-der "$path"
  elif [ "$SIGN_MODE" = "adhoc" ]; then
    # The simulator refuses to load unsigned code, so ad-hoc sign for tests.
    # Device builds stay unsigned on purpose: Sideloadly signs them.
    /usr/bin/codesign --force --sign - --timestamp=none "$path"
  fi
}

install_dylib() {
  local FULL_EXT="$1"
  local INSTALL_BASE="$2"
  local EXT MODULE_PATH MODULE_NAME RELATIVE_EXT PYTHON_EXT FULL_MODULE_NAME FRAMEWORK_BUNDLE_ID FRAMEWORK_FOLDER
  EXT=$(basename "$FULL_EXT")
  MODULE_PATH=$(dirname "$FULL_EXT")
  MODULE_NAME=$(echo "$EXT" | cut -d "." -f 1)
  RELATIVE_EXT=${FULL_EXT#"$DEST"/}
  PYTHON_EXT=${RELATIVE_EXT/"$INSTALL_BASE"/}
  FULL_MODULE_NAME=$(echo "$PYTHON_EXT" | cut -d "." -f 1 | tr "/" ".")
  FRAMEWORK_BUNDLE_ID=$(echo "${PRODUCT_BUNDLE_IDENTIFIER}.${FULL_MODULE_NAME}" | tr "_" "-")
  FRAMEWORK_FOLDER="Frameworks/${FULL_MODULE_NAME}.framework"

  if [ ! -d "$DEST/$FRAMEWORK_FOLDER" ]; then
    mkdir -p "$DEST/$FRAMEWORK_FOLDER"
    cp "$TEMPLATE" "$DEST/$FRAMEWORK_FOLDER/Info.plist"
    plutil -replace CFBundleExecutable -string "$FULL_MODULE_NAME" "$DEST/$FRAMEWORK_FOLDER/Info.plist"
    plutil -replace CFBundleIdentifier -string "$FRAMEWORK_BUNDLE_ID" "$DEST/$FRAMEWORK_FOLDER/Info.plist"
  fi

  mv "$FULL_EXT" "$DEST/$FRAMEWORK_FOLDER/$FULL_MODULE_NAME"
  echo "$FRAMEWORK_FOLDER/$FULL_MODULE_NAME" > "${FULL_EXT%.so}.fwork"
  echo "${RELATIVE_EXT%.so}.fwork" > "$DEST/$FRAMEWORK_FOLDER/$FULL_MODULE_NAME.origin"

  if [ -e "$MODULE_PATH/$MODULE_NAME.xcprivacy" ]; then
    rm -f "$DEST/$FRAMEWORK_FOLDER/PrivacyInfo.xcprivacy"
    mv "$MODULE_PATH/$MODULE_NAME.xcprivacy" "$DEST/$FRAMEWORK_FOLDER/PrivacyInfo.xcprivacy"
  fi

  sign_framework "$DEST/$FRAMEWORK_FOLDER"
}

process_dylibs() {
  local BASE="$1"
  if [ ! -d "$DEST/$BASE" ]; then return; fi
  find "$DEST/$BASE" -name "*.so" | while read -r FULL_EXT; do
    install_dylib "$FULL_EXT" "$BASE/"
  done
}

echo "converting extension modules to frameworks"
process_dylibs "python/lib/$LIBDIR/lib-dynload"
process_dylibs "python/lib/$LIBDIR/site-packages"

LEFTOVER=$(find "$DEST/python" -name "*.so" 2>/dev/null | head -5 || true)
if [ -n "$LEFTOVER" ]; then
  echo "error: unconverted extension modules left behind:"
  echo "$LEFTOVER"
  exit 1
fi

# Every .fwork must point at a framework that actually exists.
BROKEN=0
while read -r FW; do
  TARGET=$(cat "$FW")
  if [ ! -f "$DEST/$TARGET" ]; then
    echo "error: $FW points at a missing $TARGET"
    BROKEN=1
  fi
done < <(find "$DEST/python" -name "*.fwork")
if [ "$BROKEN" != "0" ]; then exit 1; fi

echo "python embedded: stdlib $(du -sh "$DEST/python/lib/$LIBDIR" | cut -f1), frameworks $(ls -1 "$DEST/Frameworks" | grep -c framework)"
