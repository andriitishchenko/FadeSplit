<p align="center"><img src="docs/icon.png" width="128" alt=""></p>

<h1 align="center">FadeSplit</h1>

<p align="center">Splits long music mixes back into songs, at the fade-outs, without quality loss.<br>
A free, native macOS app.</p>

<p align="center"><a href="https://andriitishchenko.github.io/FadeSplit/">Website</a> · <a href="https://github.com/andriitishchenko/FadeSplit/releases/latest">Download</a></p>

<p align="center"><a href="https://ko-fi.com/W3R22DEK1W"><img src="https://ko-fi.com/img/githubbutton_sm.svg" alt="Support me on Ko-fi"></a></p>

<p align="center"><img src="docs/images/done.png" width="520" alt="FadeSplit has saved 94 tracks and lists the duplicates it skipped"></p>

## Install

Needs macOS 14 or later. Download the `.pkg` file from the [latest release](https://github.com/andriitishchenko/FadeSplit/releases/latest) and open it, or use Homebrew:

```bash
brew tap andriitishchenko/fadesplit https://github.com/andriitishchenko/FadeSplit
brew install --cask fadesplit
```

The app looks for a new version when it opens, and in its menu under **Check for Updates…**

## Use

1. Drop one or more mixes on the window.
2. Choose whether the tracks go into one folder or into a folder for each mix.
3. Press **Split** and choose where to save them.

## What to expect

- **Boundaries** are found by the music fading out, not only by silence.
- **Quality**: MP3, AAC and Apple Lossless are cut without encoding them again. WAV and AIFF stay as they are. Other formats macOS can read are saved as FLAC.
- **Repeated songs** are recognised across all mixes and saved once. You can turn this off.
- **Your files** stay on your Mac, and existing tracks are never overwritten.

## Limits

- Songs blended into each other at full volume, as in many DJ sets, stay in one track.
- A track is never shorter than 1 minute 45 seconds.
- Tracks are numbered; their titles are not looked up.

## Use it from an MCP client

The app can be controlled by an MCP client over standard input and output. The command to give the client:

```bash
/Applications/FadeSplit.app/Contents/MacOS/FadeSplit --mcp
```

## Build

Needs Xcode with Swift 6 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
xcodegen
xcodebuild -project FadeSplit.xcodeproj -scheme FadeSplit build
```

## Support

FadeSplit is free. If it is useful to you, you can support it:

<a href="https://ko-fi.com/W3R22DEK1W"><img src="https://ko-fi.com/img/githubbutton_sm.svg" alt="Support me on Ko-fi"></a>
