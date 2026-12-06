#!/bin/bash
set -e

APP_NAME="SwiftViewer"
APP_BUNDLE="$APP_NAME.app"
BUILD_CONFIGURATION="${SWIFTVIEWER_BUILD_CONFIGURATION:-debug}"
BUILD_DIR=".build/$BUILD_CONFIGURATION"
BINARY="$BUILD_DIR/$APP_NAME"

swift build --configuration "$BUILD_CONFIGURATION"

if [ ! -f "$BINARY" ]; then
    echo "Error: Binary not found at $BINARY. Please run 'swift build' first."
    exit 1
fi

# clean
rm -rf "$APP_BUNDLE"

# create structure
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

# copy binary
cp "$BINARY" "$APP_BUNDLE/Contents/MacOS/"

# SwiftViewerCore のリソース（Core Data モデル）。
# 署名が通るよう Contents/Resources に置き、アプリ側は CoreResourceBundle でここを探す。
CORE_BUNDLE="$BUILD_DIR/${APP_NAME}_SwiftViewerCore.bundle"
if [ ! -d "$CORE_BUNDLE" ]; then
    echo "Error: $CORE_BUNDLE が見つかりません。"
    exit 1
fi
cp -R "$CORE_BUNDLE" "$APP_BUNDLE/Contents/Resources/"

# Lightroom から移行するためのプラグインをアプリと一緒に配布する。
cp -R "Lightroom/SwiftViewer.lrplugin" "$APP_BUNDLE/Contents/Resources/"

# create Info.plist
# create Info.plist
# Compile Assets
if [ -d "Sources/SwiftViewer/Assets.xcassets" ]; then
    echo "Compiling Assets.xcassets..."
    # Ensure we use Xcode's actool if available
    if [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
        export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
    fi
    xcrun actool "Sources/SwiftViewer/Assets.xcassets" --compile "$APP_BUNDLE/Contents/Resources" --platform macosx --minimum-deployment-target 13.0 --app-icon AppIcon --output-partial-info-plist /tmp/partial.plist
fi

# copy Info.plist
if [ -f "Info.plist" ]; then
    cp "Info.plist" "$APP_BUNDLE/Contents/Info.plist"
else
    echo "Error: Info.plist not found."
    exit 1
fi

# Set permissions
chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

# Re-sign the executable and resources as a single app bundle.
codesign --force --sign - "$APP_BUNDLE"
echo "$APP_BUNDLE を作成しました。"
