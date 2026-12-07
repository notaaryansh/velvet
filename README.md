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
  <img src="Assets/demo.gif" width="820" alt="Velvet playing music on the Discover page">
</p>

Velvet is a native macOS client for YouTube Music, written in SwiftUI. It talks to YouTube Music's API for browsing, search, and your library, and plays through YouTube's own player, so your account, Premium, and listening history work the same as on the website.

[Website](https://notaaryansh.github.io/velvet/) · [Download](https://github.com/notaaryansh/velvet/releases/latest/download/Velvet.dmg) · [Request a feature](https://github.com/notaaryansh/velvet/issues/new)

## Install

[Download the DMG](https://github.com/notaaryansh/velvet/releases/latest/download/Velvet.dmg) and drag Velvet to Applications, or:

```sh
brew install --cask notaaryansh/tap/velvet
```

Requires macOS 15+ on Apple Silicon. Sign in with your own YouTube account.

## Features

- Home feed, charts, and new releases
- Search with live suggestions (⌘F)
- Liked Songs, playlists, listening history, and queue
- Shuffle with autoplay continuation
- Always-on-top mini player
- Music keeps playing when the window closes

## Build from source

```sh
./build.sh
open dist/Velvet.app
```

Requires a Swift 6.2 toolchain.

## License

[AGPL-3.0](LICENSE)
