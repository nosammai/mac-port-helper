# PortHelper — Design Document

**Date:** 2026-03-02  
**Status:** Approved

## Overview

A macOS menu bar app that shows which processes are listening on ports (≥1024) and allows the user to kill them gracefully or forcefully. Solves the problem of leftover local dev processes preventing new servers from binding to a port.

## Constraints

- Personal use only — no Mac App Store, no sandbox
- Personal code signing (no paid Apple Developer account required for local use)
- Requires full Xcode (user will install)
- Target: macOS 15 arm64

## Approach

Single-target native SwiftUI `.app` bundle. No Dock icon (`LSUIElement = YES`). Lives entirely in the menu bar via `NSStatusItem`.

Port data is gathered by running `lsof -nP -iTCP -sTCP:LISTEN` as a subprocess and parsing its output. No elevated privileges required — `lsof` works fine for the current user's processes.

## Architecture

```
AppDelegate
├── NSStatusItem (menu bar icon)
├── PortScanner         — runs lsof, parses, deduplicates, filters
├── ProcessKiller       — SIGTERM → wait 3s → offer SIGKILL
└── MenuBuilder         — constructs NSMenu from PortEntry list
```

## Data Model

```swift
struct PortEntry {
    let pid: Int
    let processName: String   // COMMAND column from lsof
    let port: Int
    let proto: String         // "TCP" or "UDP"
    let address: String       // "*", "127.0.0.1", "::1", etc.
}
```

Multiple sockets for the same (pid, port) pair (e.g. IPv4 + IPv6 dual-stack) are collapsed into a single `PortEntry`.

## Port Filtering

Only ports ≥ 1024 are shown. This excludes well-known system service ports (HTTP 80, HTTPS 443, SSH 22, etc.) and focuses on the ephemeral/dev port range.

## Menu Layout

```
[network icon]
├── Last updated: 12:34:05     [Refresh]
├── ──────────────────────────────────
├── :3000   node (12345)        ← Kill (SIGTERM)
├── :5000   ControlCenter (1314)← Kill (SIGTERM)
├── :8000   com.docker (3754)   ← Kill (SIGTERM)
├── ──────────────────────────────────
└── Quit PortHelper
```

When no ports ≥ 1024 are detected:
```
├── No dev ports listening.
```

## Kill Flow

1. User clicks a port entry
2. `kill(pid, SIGTERM)` is called
3. Entry label changes to `:3000 node — waiting...`
4. After 3 seconds, scanner checks if pid is still alive
5. If dead: entry disappears on next refresh
6. If alive: entry becomes `:3000 node — Force Kill?`; clicking sends `SIGKILL`

## Refresh Behavior

- **Auto-refresh:** `Timer` fires every 5 seconds, re-runs `lsof`, rebuilds menu
- **Manual refresh:** Dedicated "Refresh" button triggers an immediate scan

## Project Structure

```
PortHelper/
├── PortHelper.xcodeproj
└── PortHelper/
    ├── PortHelperApp.swift      # @main, AppDelegate setup
    ├── AppDelegate.swift        # NSStatusItem, menu lifecycle, timer
    ├── PortScanner.swift        # lsof subprocess + parsing + dedup + filter
    ├── ProcessKiller.swift      # SIGTERM/SIGKILL with 3s grace period
    ├── MenuBuilder.swift        # NSMenu construction from [PortEntry]
    ├── PortEntry.swift          # Data model
    ├── Assets.xcassets          # App icon
    └── Info.plist               # LSUIElement = YES
```

## Non-Goals

- No UDP support in v1 (lsof TCP LISTEN is sufficient for dev servers)
- No port-range configuration UI in v1
- No login item setup in v1 (can be added manually in System Settings)
- No notifications for new ports appearing
