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
            button.image = NSImage(systemSymbolName: "cable.connector", accessibilityDescription: "PortHelper")
        }

        killer.onStateChange = { [weak self] in
            DispatchQueue.main.async { self?.rebuildMenu() }
        }

        startTimer()
        refresh()
    }

    func applicationWillTerminate(_ notification: Notification) {
        refreshTimer?.invalidate()
    }

    // MARK: - Refresh

    @objc func refresh() {
        let killerKeys = Array(killer.states.keys)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let newEntries = self.scanner.scan()

            // Clear kill states for pids that no longer appear in lsof
            let livePids = Set(newEntries.map(\.pid))
            let stalePids = killerKeys.filter { !livePids.contains($0) }

            DispatchQueue.main.async {
                for pid in stalePids {
                    self.killer.clear(pid: pid)
                }
                self.entries = newEntries
                self.lastUpdated = Date()
                self.rebuildMenu()
            }
        }
    }

    // MARK: - Private

    private func startTimer() {
        refreshTimer = Timer.scheduledTimer(
            timeInterval: 5,
            target: self,
            selector: #selector(refresh),
            userInfo: nil,
            repeats: true
        )
    }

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
