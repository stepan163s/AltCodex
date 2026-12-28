#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../dist"
shasum -a 256 -c SHA256SUMS
check=$(mktemp -d)
trap 'rm -rf "$check"' EXIT
ditto -x -k AltCodex-macOS-arm64.zip "$check"
app="$check/AltCodex.app"
codesign --verify --strict --deep "$app"
plutil -lint "$app/Contents/Info.plist"
for file in MacOS/AltCodex Helpers/cockpit-auth; do
  binary="$app/Contents/$file"
  test -x "$binary"
  test "$(lipo -archs "$binary")" = arm64
  cmp "$binary" "AltCodex.app/Contents/$file"
  if LC_ALL=C grep -aFq "$HOME/" "$binary"; then
    echo "Local home directory path in $file" >&2
    exit 1
  fi
done
cmp ../LICENSE "$app/Contents/Resources/LICENSE"
cmp ../CockpitAuth/NOTICE.md "$app/Contents/Resources/Cockpit-NOTICE.md"
test -s "$app/Contents/Resources/ThirdPartyNotices.txt"
if find "$check" \( -name '*.json' -o -name '*.toml' -o -name '*.log' -o -name '*.sqlite*' -o -type l \) -print | grep .; then
  echo "Unexpected files in archive" >&2
  exit 1
fi
echo "OK · archive, executable architectures, signatures and notices"
