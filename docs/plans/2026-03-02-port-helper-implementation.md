# PortHelper Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Build a macOS menu bar app that lists processes listening on ports ≥1024 and allows graceful/force killing them.

**Architecture:** Single-target SwiftUI `.app` bundle using `NSStatusItem` for the menu bar. Port data is gathered by shelling out to `lsof`. No sandbox, personal code signing, no Dock icon (`LSUIElement = YES`).

**Tech Stack:** Swift 6, SwiftUI, AppKit (`NSStatusItem`, `NSMenu`), Foundation (`Process`, `Timer`), Darwin (`kill()`)

---

## Prerequisites

- Install Xcode from the Mac App Store (free). Open it once to accept the license agreement.
- Verify: `xcodebuild -version` should print `Xcode 16.x` or similar.

---

### Task 1: Create the Xcode project

**Files:**
- Create: `PortHelper/PortHelper.xcodeproj` (via Xcode UI)

**Step 1: Create the project**

Open Xcode → File → New → Project → macOS → App.

Settings:
- Product Name: `PortHelper`
- Team: None (or your personal team)
- Organization Identifier: `com.local` (or anything)
- Interface: **SwiftUI**
- Language: **Swift**
- Uncheck "Include Tests" for now
- Save to `/Users/msedlik/repos/msedlik/port-helper/`

**Step 2: Disable sandbox**

In the project navigator, select the `PortHelper` target → Signing & Capabilities.
Remove the "App Sandbox" capability by clicking the `–` button next to it.
(Without this, `lsof` will be blocked.)

**Step 3: Set LSUIElement in Info.plist**

In the project navigator, open `PortHelper/Info.plist` (or create it if using the new Xcode plist editor).
Add key: `Application is agent (UIElement)` = `YES`
(This hides the app from the Dock and App Switcher.)

**Step 4: Build and run to verify empty app works**

`Cmd+R` in Xcode. The app should launch with no Dock icon and no window. Quit via the Xcode stop button.

**Step 5: Commit**

```bash
cd /Users/msedlik/repos/msedlik/port-helper
git add PortHelper/
git commit -m "feat: scaffold Xcode project, disable sandbox, set LSUIElement"
```

---

### Task 2: Create the PortEntry data model

**Files:**
- Create: `PortHelper/PortHelper/PortEntry.swift`

**Step 1: Write the file**

```swift
import Foundation

struct PortEntry: Identifiable, Equatable {
    var id: String { "\(pid):\(port)" }
    let pid: Int
    let processName: String
    let port: Int
    let proto: String   // "TCP" or "UDP"
    let address: String // "*", "127.0.0.1", "::1", etc.
}
```

**Step 2: Verify it compiles**

`Cmd+B` in Xcode. Should succeed with no errors.

**Step 3: Commit**

```bash
git add PortHelper/PortHelper/PortEntry.swift
git commit -m "feat: add PortEntry data model"
```

---

### Task 3: Implement PortScanner

**Files:**
- Create: `PortHelper/PortHelper/PortScanner.swift`

**Step 1: Write the file**

```swift
import Foundation

final class PortScanner {

    /// Runs `lsof` synchronously and returns deduplicated PortEntry list,
    /// filtering to ports >= 1024 only.
    func scan() -> [PortEntry] {
        let output = runLsof()
        let parsed = parse(output: output)
        return deduplicated(parsed)
    }

    // MARK: - Private

    private func runLsof() -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = ["-nP", "-iTCP", "-sTCP:LISTEN"]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe() // discard stderr

        do {
            try process.run()
        } catch {
            return ""
        }

        process.waitUntilExit()

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func parse(output: String) -> [PortEntry] {
        var entries: [PortEntry] = []
        let lines = output.components(separatedBy: "\n").dropFirst() // skip header

        for line in lines {
            let cols = line.split(separator: " ", omittingEmptySubsequences: true)
            // lsof columns: COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME
            // NAME format: address:port (LISTEN)
            guard cols.count >= 9 else { continue }

            let command = String(cols[0])
            guard let pid = Int(cols[1]) else { continue }

            // NAME is the last column, format: address:port
            let name = String(cols[cols.count - 1])
            guard let colonIdx = name.lastIndex(of: ":") else { continue }

            let address = String(name[name.startIndex..<colonIdx])
            let portStr = String(name[name.index(after: colonIdx)...])
            guard let port = Int(portStr), port >= 1024 else { continue }

            entries.append(PortEntry(
                pid: pid,
                processName: command,
                port: port,
                proto: "TCP",
                address: address
            ))
        }

        return entries
    }

    /// Collapses duplicate (pid, port) pairs (e.g. IPv4 + IPv6) into one entry.
    private func deduplicated(_ entries: [PortEntry]) -> [PortEntry] {
        var seen = Set<String>()
        var result: [PortEntry] = []
        for entry in entries {
            let key = "\(entry.pid):\(entry.port)"
            if seen.insert(key).inserted {
                result.append(entry)
            }
        }
        return result.sorted { $0.port < $1.port }
    }
}
```

**Step 2: Verify it compiles**

`Cmd+B`. No errors expected.

**Step 3: Quick manual test**

Temporarily add to `PortHelperApp.swift` `init()`:

```swift
let scanner = PortScanner()
let entries = scanner.scan()
print(entries)
```

Run with `Cmd+R`. Check Xcode console for printed entries. Remove the test code after verifying.

**Step 4: Commit**

```bash
git add PortHelper/PortHelper/PortScanner.swift
git commit -m "feat: implement PortScanner with lsof parsing and deduplication"
```

---

### Task 4: Implement ProcessKiller

**Files:**
- Create: `PortHelper/PortHelper/ProcessKiller.swift`

**Step 1: Write the file**

```swift
import Foundation

final class ProcessKiller {

    enum KillState {
        case idle
        case waitingForGrace(pid: Int)
        case readyForForce(pid: Int)
    }

    /// pid -> current kill state
    private(set) var states: [Int: KillState] = [:]
    private var timers: [Int: DispatchWorkItem] = [:]

    var onStateChange: (() -> Void)?

    /// Send SIGTERM. Starts 3-second grace period.
    func terminate(pid: Int) {
        kill(pid_t(pid), SIGTERM)
        states[pid] = .waitingForGrace(pid: pid)
        onStateChange?()

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if self.isAlive(pid: pid) {
                self.states[pid] = .readyForForce(pid: pid)
            } else {
                self.states.removeValue(forKey: pid)
            }
            self.onStateChange?()
        }
        timers[pid] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    /// Send SIGKILL immediately.
    func forceKill(pid: Int) {
        kill(pid_t(pid), SIGKILL)
        states.removeValue(forKey: pid)
        timers.removeValue(forKey: pid)
        onStateChange?()
    }

    /// Clear tracked state for a pid (e.g. it disappeared from lsof naturally).
    func clear(pid: Int) {
        timers[pid]?.cancel()
        timers.removeValue(forKey: pid)
        states.removeValue(forKey: pid)
    }

    // MARK: - Private

    private func isAlive(pid: Int) -> Bool {
        // kill(pid, 0) returns 0 if process exists, -1 if not
        return Darwin.kill(pid_t(pid), 0) == 0
    }
}
```

**Step 2: Verify it compiles**

`Cmd+B`. No errors expected.

**Step 3: Commit**

```bash
git add PortHelper/PortHelper/ProcessKiller.swift
git commit -m "feat: implement ProcessKiller with SIGTERM grace period and SIGKILL fallback"
```

---

### Task 5: Implement MenuBuilder

**Files:**
- Create: `PortHelper/PortHelper/MenuBuilder.swift`

**Step 1: Write the file**

```swift
import AppKit
import Foundation

final class MenuBuilder {

    func build(
        entries: [PortEntry],
        killerStates: [Int: ProcessKiller.KillState],
        lastUpdated: Date?,
        onRefresh: @escaping () -> Void,
        onTerminate: @escaping (Int) -> Void,
        onForceKill: @escaping (Int) -> Void,
        onQuit: @escaping () -> Void
    ) -> NSMenu {
        let menu = NSMenu()

        // Header: last updated + refresh button
        let headerItem = NSMenuItem()
        let headerView = makeHeaderView(lastUpdated: lastUpdated, onRefresh: onRefresh)
        headerItem.view = headerView
        menu.addItem(headerItem)

        menu.addItem(.separator())

        if entries.isEmpty {
            let emptyItem = NSMenuItem(title: "No dev ports listening.", action: nil, keyEquivalent: "")
            emptyItem.isEnabled = false
            menu.addItem(emptyItem)
        } else {
            for entry in entries {
                let item = makePortItem(
                    entry: entry,
                    state: killerStates[entry.pid],
                    onTerminate: onTerminate,
                    onForceKill: onForceKill
                )
                menu.addItem(item)
            }
        }

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit PortHelper", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quitItem)

        return menu
    }

    // MARK: - Private

    private func makeHeaderView(lastUpdated: Date?, onRefresh: @escaping () -> Void) -> NSView {
        let container = NSStackView()
        container.orientation = .horizontal
        container.spacing = 8
        container.edgeInsets = NSEdgeInsets(top: 4, left: 12, bottom: 4, right: 12)

        let label = NSTextField(labelWithString: lastUpdated.map { "Updated: \(timeString($0))" } ?? "Not yet scanned")
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor

        let button = NSButton(title: "Refresh", target: nil, action: nil)
        button.bezelStyle = .inline
        button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        button.onAction = { _ in onRefresh() }

        container.addArrangedSubview(label)
        container.addArrangedSubview(NSView()) // spacer
        container.addArrangedSubview(button)
        container.frame = CGRect(x: 0, y: 0, width: 280, height: 24)

        return container
    }

    private func makePortItem(
        entry: PortEntry,
        state: ProcessKiller.KillState?,
        onTerminate: @escaping (Int) -> Void,
        onForceKill: @escaping (Int) -> Void
    ) -> NSMenuItem {
        switch state {
        case .waitingForGrace:
            let item = NSMenuItem(title: ":\(entry.port)  \(entry.processName) — waiting...", action: nil, keyEquivalent: "")
            item.isEnabled = false
            return item

        case .readyForForce:
            let item = NSMenuItem(
                title: ":\(entry.port)  \(entry.processName) — Force Kill?",
                action: nil,
                keyEquivalent: ""
            )
            item.isEnabled = true
            let pid = entry.pid
            item.onAction = { _ in onForceKill(pid) }
            return item

        default:
            let title = ":\(entry.port)  \(entry.processName) (\(entry.pid))"
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let pid = entry.pid
            item.onAction = { _ in onTerminate(pid) }
            return item
        }
    }

    private func timeString(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: date)
    }
}

// MARK: - NSButton action closure helper

private var actionKey = "actionKey"

extension NSButton {
    var onAction: ((NSButton) -> Void)? {
        get { objc_getAssociatedObject(self, &actionKey) as? (NSButton) -> Void }
        set {
            objc_setAssociatedObject(self, &actionKey, newValue, .OBJC_ASSOCIATION_RETAIN)
            target = self
            action = #selector(buttonTapped)
        }
    }

    @objc private func buttonTapped() {
        onAction?(self)
    }
}

// MARK: - NSMenuItem action closure helper

private var menuActionKey = "menuActionKey"

extension NSMenuItem {
    var onAction: ((NSMenuItem) -> Void)? {
        get { objc_getAssociatedObject(self, &menuActionKey) as? (NSMenuItem) -> Void }
        set {
            objc_setAssociatedObject(self, &menuActionKey, newValue, .OBJC_ASSOCIATION_RETAIN)
            target = self
            action = #selector(menuItemTapped)
        }
    }

    @objc private func menuItemTapped() {
        onAction?(self)
    }
}
```

**Step 2: Verify it compiles**

`Cmd+B`. No errors expected.

**Step 3: Commit**

```bash
git add PortHelper/PortHelper/MenuBuilder.swift
git commit -m "feat: implement MenuBuilder for NSMenu construction"
```

---

### Task 6: Implement AppDelegate

**Files:**
- Create: `PortHelper/PortHelper/AppDelegate.swift`

**Step 1: Write the file**

```swift
import AppKit
import Foundation

final class AppDelegate: NSObject, NSApplicationDelegate {

    private var statusItem: NSStatusItem!
    private let scanner = PortScanner()
    private let killer = ProcessKiller()
    private let menuBuilder = MenuBuilder()

    private var entries: [PortEntry] = []
    private var lastUpdated: Date?
    private var refreshTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "network", accessibilityDescription: "PortHelper")
        }

        killer.onStateChange = { [weak self] in
            DispatchQueue.main.async { self?.rebuildMenu() }
        }

        startTimer()
        refresh()
    }

    // MARK: - Refresh

    @objc func refresh() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let newEntries = self.scanner.scan()

            // Clear kill states for pids that no longer appear
            let livePids = Set(newEntries.map(\.pid))
            for pid in self.killer.states.keys where !livePids.contains(pid) {
                self.killer.clear(pid: pid)
            }

            DispatchQueue.main.async {
                self.entries = newEntries
                self.lastUpdated = Date()
                self.rebuildMenu()
            }
        }
    }

    private func startTimer() {
        refreshTimer = Timer.scheduledTimer(
            timeInterval: 5,
            target: self,
            selector: #selector(refresh),
            userInfo: nil,
            repeats: true
        )
    }

    // MARK: - Menu

    private func rebuildMenu() {
        let menu = menuBuilder.build(
            entries: entries,
            killerStates: killer.states,
            lastUpdated: lastUpdated,
            onRefresh: { [weak self] in self?.refresh() },
            onTerminate: { [weak self] pid in self?.killer.terminate(pid: pid) },
            onForceKill: { [weak self] pid in self?.killer.forceKill(pid: pid) },
            onQuit: { NSApplication.shared.terminate(nil) }
        )
        statusItem.menu = menu
    }
}
```

**Step 2: Verify it compiles**

`Cmd+B`. No errors expected.

**Step 3: Commit**

```bash
git add PortHelper/PortHelper/AppDelegate.swift
git commit -m "feat: implement AppDelegate with status item, timer, and menu coordination"
```

---

### Task 7: Wire up the app entry point

**Files:**
- Modify: `PortHelper/PortHelper/PortHelperApp.swift`

**Step 1: Replace the default SwiftUI App struct**

The default `@main` struct uses SwiftUI's scene lifecycle. We need to replace it to use `AppDelegate` instead.

Replace the entire file contents with:

```swift
import SwiftUI

@main
struct PortHelperApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        // No windows — menu bar only
        Settings { EmptyView() }
    }
}
```

**Step 2: Build and run**

`Cmd+R`. You should see:
- No Dock icon
- A network icon in the menu bar
- Opening the menu shows listening ports ≥ 1024
- Clicking a port entry sends SIGTERM

**Step 3: Test kill flow manually**

1. Start a test server: `python3 -m http.server 9999`
2. Open the PortHelper menu — `:9999 Python` should appear
3. Click it — label should change to "waiting..."
4. After 3 seconds, if still alive, "Force Kill?" appears
5. Click Force Kill — server is killed; next refresh removes the entry

**Step 4: Commit**

```bash
git add PortHelper/PortHelper/PortHelperApp.swift
git commit -m "feat: wire up app entry point with AppDelegate adaptor"
```

---

### Task 8: Polish — app icon and menu bar icon

**Files:**
- Modify: `PortHelper/PortHelper/Assets.xcassets/AppIcon.appiconset/`
- Modify: `PortHelper/PortHelper/AppDelegate.swift` (icon tweak)

**Step 1: Set a reasonable menu bar icon**

The `"network"` SF Symbol is fine for now. Optionally try alternatives:
- `"antenna.radiowaves.left.and.right"` — radio waves
- `"dot.radiowaves.left.and.right"` — similar
- `"cable.connector"` — port/connector metaphor

Update the symbol name in `AppDelegate.swift` if desired:

```swift
button.image = NSImage(systemSymbolName: "cable.connector", accessibilityDescription: "PortHelper")
```

**Step 2: Build and verify icon appears correctly**

`Cmd+R`. Menu bar icon should be visible and crisp.

**Step 3: Commit**

```bash
git add PortHelper/PortHelper/AppDelegate.swift
git commit -m "chore: set menu bar icon SF Symbol"
```

---

### Task 9: Final end-to-end verification

**Step 1: Full clean build**

In Xcode: Product → Clean Build Folder (`Cmd+Shift+K`), then `Cmd+B`.

**Step 2: Run and exercise all features**

1. App launches with no Dock icon ✓
2. Menu bar icon visible ✓
3. Open menu: ports ≥ 1024 listed ✓
4. "Last updated" timestamp shown ✓
5. Click "Refresh" — list updates immediately ✓
6. Auto-refresh: wait 5+ seconds, new port appears if you start a server ✓
7. Kill flow: SIGTERM → waiting → Force Kill → gone ✓
8. "No dev ports listening" shown when nothing is running ✓
9. Quit works ✓

**Step 3: Final commit**

```bash
git add -A
git commit -m "feat: PortHelper v1 complete"
```

---

## Known Limitations / Future Work

- UDP ports not shown (TCP LISTEN is sufficient for dev servers)
- No port range configuration UI
- No login item setup (add manually via System Settings → General → Login Items)
- Process names truncated by `lsof` COMMAND column (max ~15 chars); could use `ps -p <pid> -o comm=` for full name
- No notifications when new ports appear
