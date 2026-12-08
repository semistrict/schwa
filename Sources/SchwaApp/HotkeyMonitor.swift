import AppKit
import Foundation

enum PushToTalkKey: String, CaseIterable, Identifiable {
    case rightCommand = "right_command"
    case rightOption = "right_option"
    case fnKey = "fn"
    case none = "none"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .rightCommand: return "Right ⌘"
        case .rightOption: return "Right ⌥"
        case .fnKey: return "Fn"
        case .none: return "None"
        }
    }

    var keyCode: UInt16? {
        switch self {
        case .rightCommand: return 54
        case .rightOption: return 61
        case .fnKey: return 63
        case .none: return nil
        }
    }

    var modifierFlag: NSEvent.ModifierFlags? {
        switch self {
        case .rightCommand: return .command
        case .rightOption: return .option
        case .fnKey: return .function
        case .none: return nil
        }
    }
}

@MainActor
final class HotkeyMonitor {
    var key: PushToTalkKey = .rightCommand {
        didSet {
            if isPressed {
                isPressed = false
                pressedAt = nil
                onCancel?()
            }
            if key == .none {
                stop()
            } else if globalFlagsMonitor == nil {
                start()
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
        guard key != .none else { return }

        globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleFlagsChanged(event)
            }
        }

        localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handleFlagsChanged(event)
            return event
        }

        // If user presses a regular key shortly after holding the modifier (e.g. Right Command + C),
        // cancel recording so normal macOS shortcuts aren't hijacked.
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
        pressedAt = nil
    }

    private func handleFlagsChanged(_ event: NSEvent) {
        guard let targetCode = key.keyCode, let targetFlag = key.modifierFlag else { return }
        guard event.keyCode == targetCode else { return }

        let nowDown = event.modifierFlags.contains(targetFlag)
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
