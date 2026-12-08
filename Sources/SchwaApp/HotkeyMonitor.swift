import AppKit
import Foundation

enum PushToTalkKey: String, CaseIterable, Identifiable {
    case rightOption = "right_option"
    case fnKey = "fn"
    case rightCommand = "right_command"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .rightOption: return "Right ⌥"
        case .fnKey: return "Fn / 🌐"
        case .rightCommand: return "Right ⌘"
        }
    }

    var keyCode: UInt16 {
        switch self {
        case .rightOption: return 61
        case .fnKey: return 63
        case .rightCommand: return 54
        }
    }

    var modifierFlag: NSEvent.ModifierFlags {
        switch self {
        case .rightOption: return .option
        case .fnKey: return .function
        case .rightCommand: return .command
        }
    }
}

@MainActor
final class HotkeyMonitor {
    var key: PushToTalkKey = .rightOption {
        didSet {
            if isPressed {
                isPressed = false
                onCancel?()
            }
        }
    }

    var onPress: (() -> Void)?
    var onRelease: (() -> Void)?
    var onCancel: (() -> Void)?

    private var globalFlagsMonitor: Any?
    private var localFlagsMonitor: Any?
    private var globalKeyDownMonitor: Any?
    private var localKeyDownMonitor: Any?
    private var isPressed = false
    private var pressedAt: Date?

    func start() {
        stop()

        globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleFlagsChanged(event)
            }
        }

        localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handleFlagsChanged(event)
            return event
        }

        // If user presses a regular key shortly after holding the modifier (e.g. Right Option + E),
        // cancel recording so normal macOS shortcuts/diacritics aren't hijacked.
        globalKeyDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleInterferingKeyDown()
            }
        }

        localKeyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleInterferingKeyDown()
            return event
        }
    }

    func stop() {
        if let m = globalFlagsMonitor { NSEvent.removeMonitor(m) }
        if let m = localFlagsMonitor { NSEvent.removeMonitor(m) }
        if let m = globalKeyDownMonitor { NSEvent.removeMonitor(m) }
        if let m = localKeyDownMonitor { NSEvent.removeMonitor(m) }
        globalFlagsMonitor = nil
        localFlagsMonitor = nil
        globalKeyDownMonitor = nil
        localKeyDownMonitor = nil
        isPressed = false
    }

    private func handleFlagsChanged(_ event: NSEvent) {
        let targetKey = key
        guard event.keyCode == targetKey.keyCode else { return }

        let nowDown = event.modifierFlags.contains(targetKey.modifierFlag)
        if nowDown && !isPressed {
            isPressed = true
            pressedAt = Date()
            onPress?()
        } else if !nowDown && isPressed {
            isPressed = false
            pressedAt = nil
            onRelease?()
        }
    }

    private func handleInterferingKeyDown() {
        guard isPressed, let start = pressedAt else { return }
        // If another key was struck within 400ms of pressing the modifier, treat it as a keyboard chord.
        if Date().timeIntervalSince(start) < 0.4 {
            isPressed = false
            pressedAt = nil
            onCancel?()
        }
    }
}
