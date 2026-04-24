# SideDock

[![macOS](https://img.shields.io/badge/macOS-13%2B-111111?style=flat-square&logo=apple)](https://www.apple.com/macos/)
[![Swift](https://img.shields.io/badge/Swift-5-orange?style=flat-square&logo=swift)](https://www.swift.org/)
[![AppKit](https://img.shields.io/badge/UI-AppKit%20%2B%20SwiftUI-0A84FF?style=flat-square)](#)
[![WebKit](https://img.shields.io/badge/Browser-WebKit-34C759?style=flat-square)](#)

SideDock is a lightweight macOS side panel for web apps. It slides in from the edge of the screen, stays out of the way when you do not need it, and keeps tools like ChatGPT, Gmail, Notion, and GitHub one shortcut away.

Built with AppKit, SwiftUI, and WebKit, SideDock focuses on fast access, low interruption, and better session handling than keeping a full browser window open all day.

## Preview

<p align="center">
  <img src="assets/readme/example.gif" alt="SideDock showcase GIF" width="900" />
</p>

## Features

- Edge-docked floating panel with auto-hide support
- Global hotkey and menu bar access
- One web session per page, with independent navigation state
- Fast switching with recently used tabs kept warm
- Automatic light sleep for older tabs to reduce memory usage
- Snapshot-based restore, so waking a tab feels smoother than a blank reload
- Persistent page list and last selected page restore on relaunch
- Optional address bar, back/forward/reload controls, and popup handling
- Manual sleep controls for individual pages
- Chrome cookie import for faster sign-in reuse
- Simple website data controls in Settings

## Advantages

- Faster access to frequently used web apps than reopening full browser windows
- Less screen disruption than keeping a browser permanently visible
- Better balance between responsiveness and hardware usage through warm tabs and light sleep
- Smoother restore experience with page snapshots instead of obvious white flashes
- Better suited to utility-style web apps that you open many times per day

## Stack

- `AppKit` for window and status bar management
- `SwiftUI` for the panel UI
- `WebKit` for embedded browsing
- `WKWebView` session orchestration for warm tabs, light sleep, and restore flow

## Run

```bash
sudo xattr -rd com.apple.quarantine /Applications/SideDock.app
open /Applications/SideDock.app
```


## Open In Xcode

```bash
open SideDock.xcodeproj
```

## Project Notes

- App name: `SideDock`
- Bundle ID: `com.sidedock.app`
- Minimum macOS version: `13.0`
