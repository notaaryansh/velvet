<p align="center">
  <img src="Assets/icon-256.png" width="140" alt="Velvet icon">
</p>

<h1 align="center">Velvet</h1>

<p align="center">Unofficial YouTube Music client for Mac.</p>

<p align="center">
  <a href="https://github.com/notaaryansh/velvet/releases/latest"><img src="https://img.shields.io/github/v/release/notaaryansh/velvet?label=download&color=8C1F3C" alt="Latest release"></a>
  <a href="https://github.com/notaaryansh/velvet/releases"><img src="https://img.shields.io/github/downloads/notaaryansh/velvet/total?color=8C1F3C" alt="Downloads"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/notaaryansh/velvet?color=8C1F3C" alt="License"></a>
</p>

<p align="center">
  <img src="Assets/screenshot.png" width="820" alt="Velvet showing the Discover page">
</p>

## Install

[**Download Velvet.dmg**](https://github.com/notaaryansh/velvet/releases/latest/download/Velvet.dmg), open it, drag Velvet to Applications. Signed and notarized.

Or with Homebrew:

```sh
brew install --cask notaaryansh/tap/velvet
```

Needs macOS 15 or later (Apple Silicon). Sign in with your own YouTube account. Free accounts work; Premium accounts get no ads, same as the website.

## Why

I listen to YouTube Music and wanted it to feel like a real Mac app instead of a browser tab. So I built one. It is written in SwiftUI and talks to YouTube Music directly for everything except playback, which runs through YouTube's own player so your account, your ads or lack of them, and your history all behave exactly as YouTube intends.

## What's here right now

**Discover**
- Home feed with your personal shelves: Recently Played, On Repeat, Your Top Artists, Suggested for You
- Charts and New Releases tabs
- Search that expands from a button (⌘F), with live suggestions and persisted recent searches

**Library**
- Liked Songs (full library, synced in about a second), your Playlists, listening History, and the play Queue
- Hover a track to like or unlike it; artist pages show subscriber counts and per-song play counts

**Playback**
- Plays through YouTube Music's own web player, so streams stay signed and account-safe
- Shuffle with autoplay continuation, volume that stays where you set it, draggable always-on-top mini player
- Closing the window keeps the music playing; the Dock brings it back; quit is explicit

**Feel**
- Everything preloads behind a launch splash, so pages render instantly from memory
- Static velvet wave backdrop derived from the app icon (toggleable in Settings)

## Build from source

```sh
./build.sh
open dist/Velvet.app
```

Requires a Swift 6.2 toolchain. The app icon is generated from code: `swift Scripts/make-icon.swift icon.png`.

## Request a feature

[Open an issue](https://github.com/notaaryansh/velvet/issues/new). Every request gets read.

## License

AGPL-3.0. See [LICENSE](LICENSE).
