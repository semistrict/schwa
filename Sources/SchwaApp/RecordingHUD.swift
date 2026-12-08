import AppKit
import SwiftUI

private struct RecordingHUDView: View {
    @ObservedObject var state: AppState
    let mode: HUDMode

    enum HUDMode {
        case recording
        case decoding
        case result(UtteranceItem)
        case notice(String)
    }

    var body: some View {
        HStack(spacing: 10) {
            switch mode {
            case .recording:
                Circle()
                    .fill(Color(red: 1.0, green: 0.32, blue: 0.28))
                    .frame(width: 8, height: 8)
                    .shadow(color: Color.red.opacity(0.7), radius: 4)

                Text("ə")
                    .font(.system(size: 18, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary)

                WaveformBars(level: state.audioLevel)
                    .frame(width: 44, height: 18)

                if !state.livePreviewIPA.isEmpty {
                    Text(String(state.livePreviewIPA.suffix(28)))
                        .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .frame(maxWidth: 200, alignment: .leading)
                }

                Text(String(format: "%.1fs", state.recordingElapsed))
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 34, alignment: .trailing)

            case .decoding:
                Text("ə")
                    .font(.system(size: 18, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary)
                ProgressView()
                    .controlSize(.small)
                Text("decoding")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)

            case .result(let item):
                Text("ə")
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)

                Text(item.formattedText)
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 340, alignment: .leading)

                Text(String(format: "%.0fms", item.decodeMilliseconds))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.green.opacity(0.22), in: Capsule())
                    .foregroundStyle(.green)

                if item.delivery == .copiedOnly {
                    Text("copied")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                }

            case .notice(let message):
                Text("ə")
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
                Text(message)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.28), radius: 14, y: 6)
        .padding(16)
    }
}

private struct WaveformBars: View {
    let level: Float
    private let weights: [CGFloat] = [0.45, 0.75, 1.0, 0.85, 0.95, 0.65, 0.4]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<weights.count, id: \.self) { idx in
                let dynamic = max(0.16, min(1.0, CGFloat(level) * weights[idx] + 0.14))
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.primary.opacity(0.88))
                    .frame(width: 3, height: 18 * dynamic)
                    .animation(.easeOut(duration: 0.08), value: level)
            }
        }
    }
}

@MainActor
final class RecordingHUDController {
    private var panel: NSPanel?
    private var hideWorkItem: DispatchWorkItem?
    private weak var appState: AppState?
    private var lastShownUtteranceID: UUID?

    init(appState: AppState) {
        self.appState = appState
    }

    func update() {
        guard let state = appState else { return }
        hideWorkItem?.cancel()
        hideWorkItem = nil

        switch state.phase {
        case .recording:
            show(mode: .recording, autoHideAfter: nil)
        case .decoding:
            show(mode: .decoding, autoHideAfter: nil)
        case .ready:
            if let latest = state.history.first, latest.id != lastShownUtteranceID {
                lastShownUtteranceID = latest.id
                show(mode: .result(latest), autoHideAfter: 2.0)
            } else if let notice = state.lastBannerMessage {
                show(mode: .notice(notice), autoHideAfter: 1.8)
            } else {
                hide()
            }
        case .downloading, .loading, .error:
            hide()
        }
    }

    private func show(mode: RecordingHUDView.HUDMode, autoHideAfter: TimeInterval?) {
        guard let state = appState else { return }
        let view = RecordingHUDView(state: state, mode: mode)
        let hosting = NSHostingController(rootView: view)
        let size = hosting.sizeThatFits(in: NSSize(width: 560, height: 80))

        let panel: NSPanel
        if let existing = self.panel {
            panel = existing
            panel.contentViewController = hosting
        } else {
            let p = NSPanel(
                contentRect: NSRect(origin: .zero, size: size),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.level = .floating
            p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            p.contentViewController = hosting
            self.panel = p
            panel = p
        }

        let targetScreen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first

        if let screen = targetScreen {
            let visible = screen.visibleFrame
            let x = visible.midX - size.width / 2
            let y = visible.minY + 34
            panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        }

        panel.alphaValue = 1.0
        panel.orderFrontRegardless()

        if let delay = autoHideAfter {
            let work = DispatchWorkItem { [weak self] in
                self?.hide()
            }
            hideWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    func hide() {
        hideWorkItem?.cancel()
        hideWorkItem = nil
        guard let panel else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            panel.animator().alphaValue = 0
        } completionHandler: {
            Task { @MainActor in
                if panel.alphaValue <= 0.01 {
                    panel.orderOut(nil)
                }
            }
        }
    }
}
