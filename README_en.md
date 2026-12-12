<p align="center">
  <img src="browser/chrome/icons/128.png" width="96" alt="Rainkeep icon">
</p>

<h1 align="center">Rainkeep</h1>

<p align="center">
  A macOS download manager: segmented downloads, resume, auto-sorting and browser takeover.
</p>

<p align="center">
  <a href="https://github.com/git-yafaya/RainKeep/releases/latest"><img src="https://img.shields.io/github/v/release/git-yafaya/RainKeep?label=download" alt="Download"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-lightgrey" alt="macOS 14+">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT"></a>
</p>

<p align="center">
  <a href="README.md">简体中文</a> · English
</p>

<p align="center">
  <img src="docs/images/main-en.png" width="800" alt="Rainkeep main window">
</p>

## Features

- **Multi-connection**: segmented downloads when the server allows it; a connection that finishes early takes over half of the largest remaining segment
- **Resume** works after a pause, disconnection or restart when the server supports byte ranges and provides a matching file version. Otherwise Rainkeep downloads from the beginning to avoid mixing versions. Network errors trigger automatic retries.
- **Auto-sorting**: files go into subfolders of Downloads by type; custom categories learn your habits and can tell apart lorebooks and presets that are both JSON
- **Folder sync**: everything in the download folder is listed, including files Rainkeep didn't download; its subfolders are your categories. Create, rename or delete a folder, or move a file in Finder, and Rainkeep follows in real time, and the other way round
- **Browser takeover**: downloads in Chrome, Edge, Arc and Brave go straight to Rainkeep
- **Themes**: follows the system appearance, plus three built-in themes and a custom background image; Chinese and English UI

## Install

1. Download `Rainkeep-<version>.dmg` from [Releases](https://github.com/git-yafaya/RainKeep/releases/latest)
2. Open it and drag Rainkeep into Applications
3. macOS blocks the first launch because the app isn't notarized: click "Open Anyway" in System Settings → Privacy & Security

## Usage

- ⌘N or the toolbar `+`: paste links (one per line), ⌘Enter to start; or drag links onto the window
- For BitTorrent, paste a magnet link or open a `.torrent` file with Rainkeep. The task row shows when Rainkeep is fetching metadata, verifying files or looking for sources. The connection count includes pending handshakes and HTTP mirrors.
- Hover a task to pause, resume, retry or delete it. Deleting asks first and moves a finished file to the Trash; to clear only the entry, right-click and choose "Remove from List" (not offered for files still in the download folder)
- If you pick another folder in the browser's "Save As" dialog, Rainkeep saves there
- "New Category" at the bottom of the sidebar; right-click a category to add subcategories (up to three levels); drag tasks onto a category. After about three manual moves, similar files are sorted automatically
- The menu bar icon shows progress; while it's on, closing the window keeps downloads running
- ⌘,: Settings (download folder, concurrent downloads, theme, text size, background, language and more)
- The weather icon in the toolbar checks for updates at launch: rain means a new version is out, and clicking it downloads the installer with Rainkeep itself. You can also check in Settings → Updates

## Browser takeover

1. Settings → Take over browser downloads → Connect: Rainkeep prepares the extension and opens Finder and the browser's extensions page
2. Turn on "Developer mode" at the top right of that page and drag "Rainkeep Extension" in as a whole
3. Settings shows "Connected to <browser>" when it works. If browser downloads stop going to Rainkeep, click "Reconnect" and drag it in again

How the extension works and how to troubleshoot it: [extension notes](browser/chrome/README.md) (in Chinese).

## Build from source

Needs Apple Silicon, macOS 14+ and Xcode. The first build downloads and compiles aria2 1.37.0 (used for BitTorrent) and reuses `.build/aria2/` afterwards. If the keychain has a code signing certificate named `Rainkeep`, the build is signed with it; otherwise it is ad-hoc signed.

```bash
./scripts/make-app.sh && open .build/Rainkeep.app   # debug app
./scripts/make-dmg.sh                                # release DMG in dist/
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
node --test Tests/Probes/BrowserTakeover.test.js      # optional, simulates browser handoff and recovery
```

After building the app, you can test DHT bootstrapping and BitTorrent handshake timeouts over loopback. Both tests use temporary folders and run without launching the app.

```bash
/usr/bin/python3 -I Tests/Probes/BTMagnet/dht_bootstrap.py .build/Rainkeep.app/Contents/Helpers/aria2c
/usr/bin/python3 -I Tests/Probes/BTMagnet/handshake_timeout.py .build/Rainkeep.app/Contents/Helpers/aria2c
```

Code layout:

- [Download engine and sorting logic](Sources/RainkeepCore) runs independently of the UI. `swift test` also covers task management and download folder sync.
- [UI](Sources/Rainkeep): SwiftUI
- [Browser host](Sources/RainkeepHost) and [extension](browser/chrome): browser takeover
- [UI prototype](prototype/index.html) and [UI rules](docs/UI.md) (in Chinese): read these before changing the UI

## License

[MIT](LICENSE) © 2026 yafaya

The bundled [aria2](https://github.com/aria2/aria2) is licensed under GPLv2; its license and source location are in `Contents/Resources/aria2/` inside the app bundle.
