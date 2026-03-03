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
        headerItem.view = makeHeaderView(lastUpdated: lastUpdated, onRefresh: onRefresh)
        menu.addItem(headerItem)

        menu.addItem(.separator())

        if entries.isEmpty {
            let emptyItem = NSMenuItem(title: "No dev ports listening.", action: nil, keyEquivalent: "")
            emptyItem.isEnabled = false
            menu.addItem(emptyItem)
        } else {
            for entry in entries {
                menu.addItem(makePortItem(
                    entry: entry,
                    state: killerStates[entry.pid],
                    onTerminate: onTerminate,
                    onForceKill: onForceKill
                ))
            }
        }

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit PortHelper", action: nil, keyEquivalent: "q")
        quitItem.onAction = { _ in onQuit() }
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

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        container.addArrangedSubview(label)
        container.addArrangedSubview(spacer)
        container.addArrangedSubview(button)
        container.frame = CGRect(x: 0, y: 0, width: 380, height: 24)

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

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private func timeString(_ date: Date) -> String {
        MenuBuilder.timeFormatter.string(from: date)
    }
}

// MARK: - NSButton action closure helper

// `var` required — address used as associated-object key via `&`
// `nonisolated(unsafe)` suppresses Swift 6 concurrency warning; the value is never read/written, only its address is used
private nonisolated(unsafe) var buttonActionKey: UInt8 = 0

extension NSButton {
    var onAction: ((NSButton) -> Void)? {
        get { objc_getAssociatedObject(self, &buttonActionKey) as? (NSButton) -> Void }
        set {
            objc_setAssociatedObject(self, &buttonActionKey, newValue, .OBJC_ASSOCIATION_RETAIN)
            target = self
            action = #selector(buttonTapped)
        }
    }

    @objc private func buttonTapped() {
        onAction?(self)
    }
}

// MARK: - NSMenuItem action closure helper

// `var` required — address used as associated-object key via `&`
// `nonisolated(unsafe)` suppresses Swift 6 concurrency warning; the value is never read/written, only its address is used
private nonisolated(unsafe) var menuItemActionKey: UInt8 = 0

extension NSMenuItem {
    var onAction: ((NSMenuItem) -> Void)? {
        get { objc_getAssociatedObject(self, &menuItemActionKey) as? (NSMenuItem) -> Void }
        set {
            objc_setAssociatedObject(self, &menuItemActionKey, newValue, .OBJC_ASSOCIATION_RETAIN)
            target = self
            action = #selector(menuItemTapped)
        }
    }

    @objc private func menuItemTapped() {
        onAction?(self)
    }
}
