#!/bin/bash
# Builds Ase into a .app bundle.
#   ./build.sh            build into ./build/Ase.app
#   ./build.sh --install  also copy to ~/Applications and (re)launch it
#
# Needs only the Xcode Command Line Tools. For BRAW support, the Blackmagic RAW SDK must be
# installed (free from blackmagicdesign.com, installs to /Applications/Blackmagic RAW); its
# BlackmagicRawAPI.framework is copied into the app. Without it Ase still builds, minus BRAW.
#
# Signing: uses $ASE_SIGN_IDENTITY, else the "Corner Drop Signing" certificate if it's in your
# keychain (a stable signature keeps macOS's drive-access permission across updates), else ad-hoc.
set -euo pipefail
cd "$(dirname "$0")"

# -file-prefix-map keeps this Mac's folder paths out of the compiled app.
# One build per processor type, joined into a universal binary (runs on Intel and Apple silicon).
FLAGS=(-c release -Xswiftc -file-prefix-map -Xswiftc "$PWD/=./"
       -Xcc -ffile-prefix-map="$PWD/=./" -Xcxx -ffile-prefix-map="$PWD/=./")
swift build "${FLAGS[@]}" --triple arm64-apple-macosx14.0
swift build "${FLAGS[@]}" --triple x86_64-apple-macosx14.0
mkdir -p build
BIN="build/Ase-universal"
lipo -create -output "$BIN" .build/arm64-apple-macosx/release/Ase .build/x86_64-apple-macosx/release/Ase

APP="build/Ase.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN" "$APP/Contents/MacOS/Ase"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp LICENSE THIRD-PARTY-NOTICES.md "$APP/Contents/Resources/"

# Sparkle (ditto keeps the framework's symlinks intact).
ditto .build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework \
  "$APP/Contents/Frameworks/Sparkle.framework"

# Blackmagic RAW SDK library: must be the same version as Sources/CBRAW/BlackmagicRawAPI.h.
BRAW_FW="/Applications/Blackmagic RAW/Blackmagic RAW SDK/Mac/Libraries/BlackmagicRawAPI.framework"
if [ -d "$BRAW_FW" ]; then
  ditto "$BRAW_FW" "$APP/Contents/Frameworks/BlackmagicRawAPI.framework"
else
  echo "warning: Blackmagic RAW SDK not installed; this build can't read .braw files" >&2
fi

strip -x "$APP/Contents/MacOS/Ase"

IDENTITY="${ASE_SIGN_IDENTITY:-Corner Drop Signing}"
if ! security find-identity -p codesigning | grep -q "\"$IDENTITY\""; then
  echo "warning: '$IDENTITY' certificate not found; using ad-hoc signature" >&2
  IDENTITY="-"
fi

# Sign inside-out: Sparkle's helpers, the frameworks, then the app.
FW="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
codesign --force --sign "$IDENTITY" "$FW/XPCServices/Installer.xpc"
codesign --force --sign "$IDENTITY" --preserve-metadata=entitlements "$FW/XPCServices/Downloader.xpc"
codesign --force --sign "$IDENTITY" "$FW/Autoupdate"
codesign --force --sign "$IDENTITY" "$FW/Updater.app"
codesign --force --sign "$IDENTITY" "$APP/Contents/Frameworks/Sparkle.framework"
# BlackmagicRawAPI.framework keeps Blackmagic Design's own signature.
codesign --force --sign "$IDENTITY" "$APP"
codesign --verify --deep --strict "$APP"
echo "Built $APP (signed with: $IDENTITY)"

if [[ "${1:-}" == "--install" ]]; then
  pkill -x Ase 2>/dev/null || true
  sleep 1
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/Ase.app"
  ditto "$APP" "$HOME/Applications/Ase.app"
  open "$HOME/Applications/Ase.app"
  echo "Installed to ~/Applications/Ase.app and launched"
fi
