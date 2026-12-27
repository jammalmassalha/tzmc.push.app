#!/bin/bash
set -euo pipefail

ios_dir="$(cd "$(dirname "$0")" && pwd)"
app_dir="$(dirname "$ios_dir")"
plugin_dir="$(ruby -rjson -e '
  metadata = JSON.parse(File.read(ARGV[0]))
  plugin = metadata.fetch("plugins").fetch("ios").find { |item| item["name"] == "tesseract_ocr" }
  abort "tesseract_ocr iOS plugin not found; run flutter pub get first" unless plugin
  print File.join(plugin.fetch("path"), "ios")
' "$app_dir/.flutter-plugins-dependencies")"

destination="$ios_dir/.tesseract_ocr"
mkdir -p "$destination"
cp "$plugin_dir/libtesseract.podspec" "$destination/libtesseract.podspec"

# The published 0.6.0 podspec expects Sources inside ios, but pub.dev places
# it at the plugin root. Keep the workaround in a local copy, not the pub cache.
mkdir -p "$destination/plugin/ios/Sources"
cp -R "$plugin_dir/." "$destination/plugin/ios/"
cp -R "$plugin_dir/../Sources/tesseract_ocr" "$destination/plugin/ios/Sources/"
cp "$plugin_dir/../LICENSE" "$destination/plugin/LICENSE"
patch -d "$destination/plugin/ios" -p0 < "$ios_dir/tesseract_ocr.patch"

if [ -f "$destination/libtesseract.xcframework/Info.plist" ]; then
  echo "libtesseract XCFramework already prepared."
  exit 0
fi

tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/tzmc-tesseract.XXXXXXXX")"
trap 'rm -rf "$tmp_dir"' EXIT
archive="$tmp_dir/libtesseract.zip"
curl -fL --retry 3 -o "$archive" \
  'https://github.com/SwiftyTesseract/libtesseract/releases/download/0.2.0/libtesseract-0.2.0.xcframework.zip'
echo "cc42f3424047adc7064e6bb67d5039385629ee42199fcbb0553f57f1110d8c90  $archive" | shasum -a 256 -c -
unzip -q "$archive" -d "$tmp_dir"
test -f "$tmp_dir/libtesseract.xcframework/Info.plist"
if [ -e "$destination/libtesseract.xcframework" ]; then
  echo "Incomplete XCFramework at $destination/libtesseract.xcframework; remove it and retry." >&2
  exit 1
fi
mv "$tmp_dir/libtesseract.xcframework" "$destination/"
