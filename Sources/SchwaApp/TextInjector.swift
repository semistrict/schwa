import AppKit
import ApplicationServices
import Foundation

enum DeliveryOutcome: Sendable {
    case pasted
    case copiedOnly
}

enum TextInjector {
    static var hasAccessibilityPermission: Bool {
        AXIsProcessTrusted()
    }

    @discardableResult
    static func requestAccessibilityPermission() -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    static func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    @MainActor
    static func deliver(
        _ text: String,
        autoPaste: Bool,
        restoreClipboard: Bool
    ) -> DeliveryOutcome {
        let pasteboard = NSPasteboard.general
        let previousString = restoreClipboard ? pasteboard.string(forType: .string) : nil

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)

        guard autoPaste, hasAccessibilityPermission else {
            return .copiedOnly
        }

        // Small delay ensures pasteboard update is visible to the frontmost app before Cmd+V.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
            postCmdV()

            if restoreClipboard, let previousString {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                    pasteboard.clearContents()
                    pasteboard.setString(previousString, forType: .string)
                }
            }
        }

        return .pasted
    }

    private static func postCmdV() {
        let vKeyCode: CGKeyCode = 9
        guard let source = CGEventSource(stateID: .hidSystemState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false)
        else {
            return
        }

        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand

        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }
}
