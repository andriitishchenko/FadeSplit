#!/bin/bash
# Makes build/export/FadeSplit.app, signed with Developer ID. Run by `make release`.
set -euo pipefail
cd "$(dirname "$0")/.."

team=$(sed -n 's/^ *DEVELOPMENT_TEAM: *//p' project.yml)
identity=$(scripts/identity.sh "Developer ID Application" "$team")
rm -rf build/export
xcodebuild -project FadeSplit.xcodeproj -scheme FadeSplit -configuration Release -derivedDataPath build/derived \
	-destination generic/platform=macOS CODE_SIGNING_ALLOWED=NO -quiet build
mkdir -p build/export
ditto build/derived/Build/Products/Release/FadeSplit.app build/export/FadeSplit.app
codesign -f -s "$identity" -o runtime --timestamp build/export/FadeSplit.app
codesign --verify --deep --strict build/export/FadeSplit.app
