#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p dist .build
stage=$(mktemp -d "$PWD/.build/package.XXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/AltCodex.app"
export CARGO_TARGET_DIR="$PWD/CockpitAuth/target"
export CARGO_ENCODED_RUSTFLAGS="${CARGO_ENCODED_RUSTFLAGS:+$CARGO_ENCODED_RUSTFLAGS$'\x1f'}--remap-path-prefix=$HOME=/home/build"
mkdir -p "$app/Contents/"{MacOS,Resources} .build/AltCodex.iconset
mkdir -p "$app/Contents/Helpers"
cargo build --manifest-path CockpitAuth/Cargo.toml --release --locked
cp CockpitAuth/target/release/cockpit-auth "$app/Contents/Helpers/cockpit-auth"
cp LICENSE "$app/Contents/Resources/LICENSE"
python3 scripts/notices.py "$app/Contents/Resources/ThirdPartyNotices.txt"
cp CockpitAuth/NOTICE.md "$app/Contents/Resources/Cockpit-NOTICE.md"
codesign --force --sign - "$app/Contents/Helpers/cockpit-auth"
swift Tests/Icon.swift .build/AltCodex.iconset
iconutil -c icns .build/AltCodex.iconset -o "$app/Contents/Resources/AltCodex.icns"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>AltCodex</string>
<key>CFBundleIdentifier</key><string>local.altcodex.mac</string>
<key>CFBundleExecutable</key><string>AltCodex</string>
<key>CFBundleIconFile</key><string>AltCodex</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>10</string>
<key>CFBundleShortVersionString</key><string>1.2.6</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>CFBundleDevelopmentRegion</key><string>ru</string>
</dict></plist>
PLIST
swiftc -warnings-as-errors -O -whole-module-optimization -target arm64-apple-macos14.0 Sources/*.swift -o "$app/Contents/MacOS/AltCodex"
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
archive=AltCodex-macOS-arm64.zip
ditto -c -k --norsrc --keepParent "$app" "$stage/$archive"
unzip -tq "$stage/$archive"
if [[ -e dist/AltCodex.app ]]; then mv dist/AltCodex.app "$stage/previous.app"; fi
mv "$app" dist/
mv "$stage/$archive" dist/
(cd dist && shasum -a 256 "$archive" > SHA256SUMS)
