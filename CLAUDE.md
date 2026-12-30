# CLAUDE.md

FadeSplit is a macOS 14+ app (SwiftUI, Swift 6) that cuts long music mixes into separate tracks at the
fade-outs between them, without quality loss, and can skip tracks that repeat across mixes. No third-party packages.
It is distributed through GitHub releases, not the App Store, and has no sandbox.

## Commands

The Xcode project and `App/Info.plist` are generated from `project.yml`: change settings there, then run

```bash
xcodegen
```

Build:

```bash
xcodebuild -project FadeSplit.xcodeproj -scheme FadeSplit build
```

All tests:

```bash
xcodebuild -project FadeSplit.xcodeproj -scheme FadeSplit test
```

One test:

```bash
xcodebuild -project FadeSplit.xcodeproj -scheme FadeSplit test -only-testing:FadeSplitTests/FadeSplitTests/testVeryLongNames
```

There is no linter.

Signed and notarized installer for a release, `build/FadeSplit-<version>.pkg` (needs the Developer ID certificates and,
in `.env` or the keychain, the notarization key described in the `Makefile`); it also writes the version and checksum into `Casks/fadesplit.rb`:

```bash
make pkg
```

A tag `v<MARKETING_VERSION>` runs the same on GitHub (`.github/workflows/release.yml`), publishes the release and commits the
cask. It needs an environment `release` with the secrets `CERTIFICATES_P12`, `CERTIFICATES_PASSWORD`, `ASC_KEY_P8`,
`ASC_KEY_ID` and `ASC_ISSUER_ID`. This folder must be the root of the repository.

The website is `docs/`, plain HTML for GitHub Pages (deploy from the branch, folder `/docs`). `README.md` uses its images.

## Architecture

- `Core/` has no UI. The test target compiles `Core` directly instead of importing the app, so `Core` must not depend on `App`.
- `SplitSession.run` is the whole conversion: `Loudness` → `TrackFinder` → `SessionDatabase` → `DuplicateFinder` →
  `AudioSource.write`. It reports through `SplitEvent`; `SplitModel` (`@MainActor`) turns the events into UI state.
- Everything after decoding works on one loudness curve, `Loudness.perSecond` (20) values per second. Positions in
  `TrackFinder` and `DuplicateFinder` are indices into it, not seconds; `SplitSession.analyze` converts them.
- `TrackFinder` scores each loudness dip by depth, fade-out before it and contrast after it, then picks the best set of cuts
  with dynamic programming, so that no track is shorter than `minTrack`. It is not a plain silence detector.
- `DuplicateFinder` compares loudness curves, because copies in different mixes are encoded anew. Its thresholds were
  measured on real mixes (see the comment in the file).
- `AudioSource` chooses how to cut by format: MP3 frames are copied by the app's own `MP3File`, AAC and Apple Lossless
  packets are passed through to `.m4a`, PCM is copied, everything else is written as FLAC.
- `SessionDatabase` is SQLite and holds only the current session: it is deleted and created again on every run. It is not
  thread-safe; only `SplitSession` uses it, never the child tasks.
- `Updates` asks GitHub for the latest release at launch and from the app menu, and opens its installer. `AppRelease` accepts
  only an asset named `FadeSplit-<version>.pkg` in a release tagged `v<version>`, with GitHub's SHA-256 and signed by the
  team that signed the running app. So an ad-hoc build cannot update.
- With `--mcp` the app also serves an MCP client on standard input and output (`MCPServer`); it does not look for updates then.

## Rules the code relies on

- Existing files are never replaced: `checkOutput` refuses a folder that already has tracks of the same name, and
  `AudioSource.write` writes under a hidden name, then moves the file.
- One unreadable mix does not stop the others; its error is stored and shown for that mix only.
- After the first release the bundle id must not change: the installer and the cask refer to it.
