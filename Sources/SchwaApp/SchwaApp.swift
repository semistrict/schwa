import AppKit
import SwiftUI

@main
struct SchwaMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var appState: AppState!
    private var hudController: RecordingHUDController!

    func applicationDidFinishLaunching(_ notification: Notification) {
        appState = AppState()
        hudController = RecordingHUDController(appState: appState)

        popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: MenuBarPopoverView(state: appState))

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusIcon()

        if let button = statusItem.button {
            button.action = #selector(togglePopover(_:))
            button.target = self
        }

        appState.onStatusIconChange = { [weak self] in
            self?.updateStatusIcon()
        }
        appState.onHUDStateChange = { [weak self] in
            self?.hudController.update()
        }
    }

    private func updateStatusIcon() {
        guard let button = statusItem.button else { return }

        let font = NSFont.systemFont(ofSize: 16, weight: .semibold)
        let title: NSAttributedString
        switch appState.phase {
        case .recording:
            let s = NSMutableAttributedString(
                string: "ə ",
                attributes: [.font: font]
            )
            s.append(
                NSAttributedString(
                    string: "●",
                    attributes: [
                        .font: NSFont.systemFont(ofSize: 9, weight: .bold),
                        .foregroundColor: NSColor.systemRed,
                        .baselineOffset: 2.0,
                    ]
                )
            )
            title = s
        case .downloading, .loading, .decoding:
            title = NSAttributedString(
                string: "ə…",
                attributes: [.font: font]
            )
        case .error:
            title = NSAttributedString(
                string: "ə!",
                attributes: [
                    .font: font,
                    .foregroundColor: NSColor.systemOrange,
                ]
            )
        case .ready:
            title = NSAttributedString(
                string: "ə",
                attributes: [.font: font]
            )
        }

        button.attributedTitle = title
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            appState.refreshPermissions()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }
}
