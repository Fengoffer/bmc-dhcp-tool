#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

APP_NAME="${APP_NAME:-DHCP 工具}"
BUNDLE_ID="${BUNDLE_ID:-com.dhcp-tool.app}"
VERSION="${VERSION:-1.1.0}"
BUILD_NUMBER="${BUILD_NUMBER:-6}"
DIST_DIR="${DIST_DIR:-$ROOT_DIR/dist}"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"
DMG_ROOT="$DIST_DIR/dmg-root"
DMG_PATH="$DIST_DIR/DHCP工具.dmg"
SIGN_IDENTITY="${CODE_SIGN_IDENTITY:--}"
CLIENT_REQUIREMENT="${DHCP_HELPER_CLIENT_REQUIREMENT:-}"
HELPER_PLIST="$APP_BUNDLE/Contents/Library/LaunchDaemons/com.dhcp-tool.helper.plist"

bash "$ROOT_DIR/scripts/check-macos-signing-policy.sh"

require_tool() {
    if ! command -v "$1" >/dev/null 2>&1; then
        echo "Missing required tool: $1" >&2
        exit 1
    fi
}

generate_icon_if_needed() {
    local composer_source="$ROOT_DIR/Resources/AppIcon.icon"
    local icon_source="$ROOT_DIR/Resources/AppIcon.svg"
    local icon_output="$ROOT_DIR/Resources/AppIcon.icns"
    local source_reference="$icon_source"
    if [[ -d "$composer_source" ]]; then
        source_reference="$composer_source/icon.json"
    fi
    if [[ -f "$icon_output" && ! "$source_reference" -nt "$icon_output" ]]; then
        return
    fi

    require_tool sips
    require_tool iconutil

    local icon_work="$DIST_DIR/.icon-build"
    local thumbnail_dir="$icon_work/source"
    local iconset="$icon_work/AppIcon.iconset"
    rm -rf "$icon_work"
    mkdir -p "$thumbnail_dir" "$iconset"

    local source_png="$thumbnail_dir/AppIcon-1024.png"
    if [[ -d "$composer_source" ]]; then
        local ictool="/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool"
        if [[ ! -x "$ictool" ]]; then
            echo "Missing required tool: Icon Composer ictool" >&2
            exit 1
        fi
        "$ictool" "$composer_source" \
            --export-image \
            --output-file "$source_png" \
            --platform macOS \
            --rendition Default \
            --width 1024 \
            --height 1024 \
            --scale 1 >/dev/null
    else
        require_tool qlmanage
        qlmanage -t -s 1024 -o "$thumbnail_dir" "$icon_source" >/dev/null
        source_png="$(find "$thumbnail_dir" -maxdepth 1 -type f -name '*.png' | head -1)"
    fi
    if [[ -z "$source_png" ]]; then
        echo "Failed to render icon from $source_reference" >&2
        exit 1
    fi

    sips -z 16 16 "$source_png" --out "$iconset/icon_16x16.png" >/dev/null
    sips -z 32 32 "$source_png" --out "$iconset/icon_16x16@2x.png" >/dev/null
    sips -z 32 32 "$source_png" --out "$iconset/icon_32x32.png" >/dev/null
    sips -z 64 64 "$source_png" --out "$iconset/icon_32x32@2x.png" >/dev/null
    sips -z 128 128 "$source_png" --out "$iconset/icon_128x128.png" >/dev/null
    sips -z 256 256 "$source_png" --out "$iconset/icon_128x128@2x.png" >/dev/null
    sips -z 256 256 "$source_png" --out "$iconset/icon_256x256.png" >/dev/null
    sips -z 512 512 "$source_png" --out "$iconset/icon_256x256@2x.png" >/dev/null
    sips -z 512 512 "$source_png" --out "$iconset/icon_512x512.png" >/dev/null
    cp "$source_png" "$iconset/icon_512x512@2x.png"

    iconutil -c icns "$iconset" -o "$icon_output"
}

write_info_plist() {
    local plist_path="$APP_BUNDLE/Contents/Info.plist"
    cat > "$plist_path" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>$APP_NAME</string>
    <key>CFBundleExecutable</key>
    <string>DHCPToolApp</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleVersion</key>
    <string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST
}

configure_helper_client_requirement() {
    if [[ "${USE_PRIVILEGED_HELPER:-0}" != "1" || -z "$CLIENT_REQUIREMENT" ]]; then
        return
    fi

    if ! plutil -extract EnvironmentVariables xml1 -o /dev/null "$HELPER_PLIST" 2>/dev/null; then
        plutil -insert EnvironmentVariables -xml '<dict/>' "$HELPER_PLIST"
    fi
    if plutil -extract EnvironmentVariables.DHCP_HELPER_CLIENT_REQUIREMENT raw "$HELPER_PLIST" >/dev/null 2>&1; then
        plutil -replace EnvironmentVariables.DHCP_HELPER_CLIENT_REQUIREMENT -string "$CLIENT_REQUIREMENT" "$HELPER_PLIST"
    else
        plutil -insert EnvironmentVariables.DHCP_HELPER_CLIENT_REQUIREMENT -string "$CLIENT_REQUIREMENT" "$HELPER_PLIST"
    fi
}

sign_bundle() {
    if [[ "${SKIP_CODESIGN:-0}" == "1" ]]; then
        echo "Skipping codesign"
        return
    fi

    require_tool codesign
    codesign --force --sign "$SIGN_IDENTITY" "$APP_BUNDLE/Contents/MacOS/DHCPHelper"
    codesign --force --sign "$SIGN_IDENTITY" "$APP_BUNDLE/Contents/MacOS/DHCPToolApp"
    codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
    codesign --verify --deep --strict "$APP_BUNDLE"
}

require_tool swift
require_tool hdiutil
require_tool plutil
generate_icon_if_needed

build_args=(-c release)
if [[ "${UNIVERSAL:-0}" == "1" ]]; then
    require_tool lipo
    build_args+=(--arch arm64 --arch x86_64)
fi

if [[ "${USE_PRIVILEGED_HELPER:-0}" == "1" ]]; then
    swift build "${build_args[@]}" --product DHCPToolApp -Xswiftc -DRELEASE_APP
else
    swift build "${build_args[@]}" --product DHCPToolApp
fi
swift build "${build_args[@]}" --product DHCPHelper
bin_dir="$(swift build "${build_args[@]}" --show-bin-path)"
if [[ "${UNIVERSAL:-0}" == "1" ]]; then
    for arch in arm64 x86_64; do
        lipo "$bin_dir/DHCPToolApp" -verify_arch "$arch"
        lipo "$bin_dir/DHCPHelper" -verify_arch "$arch"
    done
fi

rm -rf "$APP_BUNDLE" "$DMG_ROOT" "$DMG_PATH"
mkdir -p \
    "$APP_BUNDLE/Contents/MacOS" \
    "$APP_BUNDLE/Contents/Resources" \
    "$APP_BUNDLE/Contents/Library/LaunchDaemons"

cp "$bin_dir/DHCPToolApp" "$APP_BUNDLE/Contents/MacOS/DHCPToolApp"
cp "$bin_dir/DHCPHelper" "$APP_BUNDLE/Contents/MacOS/DHCPHelper"
cp "$ROOT_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
cp "$ROOT_DIR/Resources/VendorOUI.json" "$APP_BUNDLE/Contents/Resources/VendorOUI.json"
cp "$ROOT_DIR/Resources/LaunchDaemons/com.dhcp-tool.helper.plist" \
    "$HELPER_PLIST"
chmod +x "$APP_BUNDLE/Contents/MacOS/DHCPToolApp" "$APP_BUNDLE/Contents/MacOS/DHCPHelper"

write_info_plist
configure_helper_client_requirement
plutil -lint "$APP_BUNDLE/Contents/Info.plist"
plutil -lint "$HELPER_PLIST"
sign_bundle

mkdir -p "$DMG_ROOT"
cp -R "$APP_BUNDLE" "$DMG_ROOT/"
ln -s /Applications "$DMG_ROOT/Applications"
hdiutil create -volname "$APP_NAME" -srcfolder "$DMG_ROOT" -ov -format UDZO "$DMG_PATH" >/dev/null
rm -rf "$DMG_ROOT"

echo "App bundle: $APP_BUNDLE"
echo "Disk image: $DMG_PATH"
