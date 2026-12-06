#!/bin/bash
# Builds "Speechly.app" (Apple Silicon + Intel) into ./build and zips it for sharing.
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="Speechly"
BUNDLE_ID="com.speechly.app"
VERSION="2.0"
BUILD_DIR="build"
APP="$BUILD_DIR/$APP_NAME.app"
WHISPER_CPP_BUILD="b5454" # whisper.cpp v1.9.5
XCF="Vendor/whisper.xcframework"

if [ ! -d "$XCF" ]; then
  echo "==> Downloading whisper.cpp ($WHISPER_CPP_BUILD)"
  mkdir -p Vendor
  curl -fL -o Vendor/whisper-xcframework.zip \
    "https://github.com/ggml-org/whisper.cpp/releases/download/$WHISPER_CPP_BUILD/whisper-$WHISPER_CPP_BUILD-xcframework.zip"
  rm -rf Vendor/build-apple
  unzip -q -o Vendor/whisper-xcframework.zip -d Vendor
  mv Vendor/build-apple/whisper.xcframework "$XCF"
  rm -rf Vendor/build-apple Vendor/whisper-xcframework.zip
fi

echo "==> Compiling"
mkdir -p "$BUILD_DIR"
BINS=()
for arch in arm64 x86_64; do
  swift build -c release --triple "$arch-apple-macosx14.0"
  # Both triples may share one output folder, so copy each binary out right away.
  cp "$(swift build -c release --triple "$arch-apple-macosx14.0" --show-bin-path)/WhisperStudio" "$BUILD_DIR/WhisperStudio-$arch"
  BINS+=("$BUILD_DIR/WhisperStudio-$arch")
done

echo "==> Assembling bundle"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
lipo -create "${BINS[@]}" -output "$APP/Contents/MacOS/WhisperStudio"
rm -f "${BINS[@]}"
ditto "$XCF/macos-arm64_x86_64/whisper.framework" "$APP/Contents/Frameworks/whisper.framework"

echo "==> Rendering icon"
ICONSET="$BUILD_DIR/AppIcon.iconset"
rm -rf "$ICONSET"
swift Scripts/make_icon.swift "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleExecutable</key><string>WhisperStudio</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

echo "==> Signing (ad-hoc, no Apple account needed)"
codesign --force --deep --sign - "$APP"

echo "==> Zipping for sharing"
rm -f "$BUILD_DIR/Speechly.zip"
ditto -c -k --keepParent "$APP" "$BUILD_DIR/Speechly.zip"

echo "==> Making drag-to-install disk image"
DMG="$BUILD_DIR/Speechly.dmg"
STAGE="$BUILD_DIR/dmg"
rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/$APP_NAME.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname "$APP_NAME" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG"
rm -rf "$STAGE"

echo "Built: $(pwd)/$APP"
echo "Share: $(pwd)/$DMG"
