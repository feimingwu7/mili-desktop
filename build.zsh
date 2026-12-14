#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"

mkdir -p build
stage=$(mktemp -d "$PWD/build/.mili.XXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/Mili.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
plutil -lint Info.plist
cp -X Info.plist "$app/Contents/"
cp -X Resources/*.{png,json,icns,wav} "$app/Contents/Resources/"

for arch in arm64 x86_64; do
  xcrun --sdk macosx swiftc -O -whole-module-optimization \
    -target "$arch-apple-macosx13.0" -module-name Mili \
    Sources/*.swift -o "$stage/Mili-$arch"
done
xcrun lipo -create "$stage/Mili-arm64" "$stage/Mili-x86_64" -output "$app/Contents/MacOS/Mili"
xcrun lipo "$app/Contents/MacOS/Mili" -verify_arch arm64 x86_64
codesign --force --sign - "$app"
codesign --verify --strict "$app"

if [[ -e build/Mili.app && ! -f build/Mili.app/Contents/MacOS/Mili ]]; then
  print -u2 'build/Mili.app 已被其他文件占用，请先移开该文件。'
  exit 1
fi
if [[ -e build/Mili.app ]]; then
  mv build/Mili.app "$stage/previous.app"
fi
mv "$app" build/Mili.app
print '已生成 build/Mili.app'
