#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app=.build/Check.app/Contents
mkdir -p "$app/Helpers" "$app/MacOS"
cp dist/AltCodex.app/Contents/Helpers/cockpit-auth "$app/Helpers/"
sed 's/AltCodex/Check/g;s/local.altcodex.mac/local.altcodex.check/g' dist/AltCodex.app/Contents/Info.plist > "$app/Info.plist"
swiftc Sources/Server.swift Tests/Bridge.swift -o "$app/MacOS/Check"
"$app/MacOS/Check"
