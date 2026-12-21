#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
app="$root/build/MyKG.app"
cache="$root/build/module-cache"
frameworks="$app/Contents/Frameworks"
resources="$app/Contents/Resources"

bash Scripts/prepare-ladybug.sh
mkdir -p "$app/Contents/MacOS" "$frameworks" "$resources" "$cache"
swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -module-cache-path "$cache" -O \
  -I Sources/CLadybug -L Vendor/ladybug/lib -llbug -Xlinker -rpath -Xlinker '@executable_path/../Frameworks' \
  Sources/MyKG/*.swift -o "$app/Contents/MacOS/MyKG"
for name in liblbug.0.dylib libssl.3.dylib libcrypto.3.dylib; do
  cp "Vendor/ladybug/lib/$name" "$frameworks/$name"
done
cp Resources/Info.plist "$app/Contents/Info.plist"
cp LICENSE "$resources/MyKG-LICENSE.txt"
cp Vendor/*-LICENSE.txt "$resources/"
if [[ ! -f "$resources/Notebook.icns" || Scripts/Icon.swift -nt "$resources/Notebook.icns" ]]; then
  icons="$root/build/Notebook.iconset"
  mkdir -p "$icons"
  swift -module-cache-path "$cache" Scripts/Icon.swift "$icons"
  iconutil -c icns "$icons" -o "$resources/Notebook.icns"
fi
codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"
printf '빌드 완료　%s\n' "$app"
