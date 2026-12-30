# The App Store Connect API key for notarization: ASC_KEY_PATH, ASC_KEY_ID, ASC_ISSUER_ID.
-include .env

# The notarytool profile in the keychain. Once before:
# xcrun notarytool store-credentials fadesplit --team-id J4NANQ9H36
NOTARY := fadesplit
# With an App Store Connect API key, that key instead.
NOTARY_AUTH = $(if $(ASC_KEY_PATH),--key "$(ASC_KEY_PATH)" --key-id "$(ASC_KEY_ID)" --issuer "$(ASC_ISSUER_ID)",--keychain-profile $(NOTARY))
RELEASE = build/export/FadeSplit.app

.PHONY: gen release notarize pkg

## The Xcode project is made from project.yml.
gen:
	xcodegen generate

## Signed with Developer ID.
release: gen
	scripts/release.sh

## Apple's check of the release build.
notarize: release
	ditto -c -k --keepParent "$(RELEASE)" build/notarize.zip
	xcrun notarytool submit build/notarize.zip $(NOTARY_AUTH) --wait
	xcrun stapler staple "$(RELEASE)"

## The installer for a release on GitHub, build/FadeSplit-<version>.pkg: signed and notarized, like the app in it.
## Also updates the Homebrew cask, Casks/fadesplit.rb.
pkg: notarize
	scripts/package.sh
	set -e; for p in build/FadeSplit-*.pkg; do \
		xcrun notarytool submit "$$p" $(NOTARY_AUTH) --wait; xcrun stapler staple "$$p"; done
	scripts/cask.sh
