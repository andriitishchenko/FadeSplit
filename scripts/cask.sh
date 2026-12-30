#!/bin/bash
# Writes the version and the checksum of the finished installer into the Homebrew cask. Run by `make pkg`, after
# stapling: that changes the file.
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(plutil -extract CFBundleShortVersionString raw build/export/FadeSplit.app/Contents/Info.plist)
sum=$(shasum -a 256 "build/FadeSplit-$version.pkg" | cut -d' ' -f1)
sed -i '' -e "s/^  version \".*\"/  version \"$version\"/" -e "s/^  sha256 \".*\"/  sha256 \"$sum\"/" Casks/fadesplit.rb
