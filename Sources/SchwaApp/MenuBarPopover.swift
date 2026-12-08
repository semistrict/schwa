import AppKit
import SchwaCore
import SwiftUI

struct MenuBarPopoverView: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            downloadBanner
            permissionsBanner
            recordActionRow
            Divider()
            settingsSection
            Divider()
            historySection
            Divider()
            footer
        }
        .padding(14)
        .frame(width: 340)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            Text("ə")
                .font(.system(size: 24, weight: .bold, design: .rounded))
                .frame(width: 28, height: 28)
                .background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 7))

            VStack(alignment: .leading, spacing: 1) {
                Text("Schwa")
                    .font(.system(size: 14, weight: .semibold))
                Text(statusSubtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
        }
    }

    @ViewBuilder
    private var downloadBanner: some View {
        switch state.phase {
        case .downloading(let fraction, let downloadedMB, let totalMB):
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Downloading PhoneticXEUS…")
                        .font(.system(size: 11.5, weight: .medium))
                    Spacer()
                    Text(String(format: "%.0f / %.0f MB", downloadedMB, totalMB))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
            }
            .padding(8)
            .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))

        case .error(let msg):
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(msg)
                    .font(.system(size: 11))
                    .lineLimit(2)
                Spacer()
                Button("Retry") {
                    state.loadModelAsync()
                }
                .controlSize(.small)
            }
            .padding(8)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))

        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var permissionsBanner: some View {
        if !state.micAuthorized || (!state.accessibilityAuthorized && state.autoPaste) {
            VStack(alignment: .leading, spacing: 6) {
                if !state.micAuthorized {
                    HStack {
                        Image(systemName: "mic.slash.fill")
                            .foregroundStyle(.orange)
                        Text("Microphone access needed")
                            .font(.system(size: 11, weight: .medium))
                        Spacer()
                        Button("Grant") {
                            state.requestMicPermission()
                        }
                        .controlSize(.small)
                    }
                }
                if !state.accessibilityAuthorized && state.autoPaste {
                    HStack {
                        Image(systemName: "hand.raised.fill")
                            .foregroundStyle(.orange)
                        Text("Accessibility needed for auto-paste")
                            .font(.system(size: 11, weight: .medium))
                        Spacer()
                        Button("Enable") {
                            state.requestAccessibilityPermission()
                        }
                        .controlSize(.small)
                    }
                }
            }
            .padding(8)
            .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private var recordActionRow: some View {
        Button {
            state.toggleManualRecording()
        } label: {
            HStack {
                Image(systemName: isRecording ? "stop.circle.fill" : "mic.fill")
                    .foregroundStyle(isRecording ? .red : .accentColor)
                if isRecording {
                    Text(String(format: "Listening… %.1fs (click to stop)", state.recordingElapsed))
                        .font(.system(size: 12, weight: .medium))
                } else {
                    Text("Hold \(state.pushToTalkKey.label) to talk — or click here")
                        .font(.system(size: 12, weight: .medium))
                }
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                (isRecording ? Color.red.opacity(0.14) : Color.primary.opacity(0.06)),
                in: RoundedRectangle(cornerRadius: 8)
            )
        }
        .buttonStyle(.plain)
        .disabled(!isEngineReady && !isRecording)
    }

    private var settingsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Push-to-talk")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: $state.pushToTalkKey) {
                    ForEach(PushToTalkKey.allCases) { key in
                        Text(key.label).tag(key)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 200)
                .labelsHidden()
            }

            HStack {
                Text("Format")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Spacer()
                Picker("", selection: $state.outputFormat) {
                    ForEach(OutputFormat.allCases) { fmt in
                        Text(fmt.label).tag(fmt)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 200)
                .labelsHidden()
            }

            HStack(spacing: 14) {
                Toggle("Auto-paste (⌘V)", isOn: $state.autoPaste)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11.5))

                Toggle("Phrase pauses", isOn: $state.insertPauses)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11.5))
            }
        }
    }

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Recent")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                Spacer()
                if !state.history.isEmpty {
                    Button("Clear") {
                        state.clearHistory()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                }
            }

            if state.history.isEmpty {
                Text("Hold \(state.pushToTalkKey.label) anywhere and speak — Schwa emits universal IPA directly for your LLM.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(state.history.prefix(8)) { item in
                            Button {
                                state.copyItem(item)
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.formattedText)
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)

                                    HStack(spacing: 8) {
                                        Text(String(format: "%.1fs → %.0fms", item.audioSeconds, item.decodeMilliseconds))
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.green)
                                        Text("\(item.phoneCount) phones")
                                            .font(.system(size: 10))
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        Text("Click to copy")
                                            .font(.system(size: 10))
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                                .padding(7)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 190)
            }
        }
    }

    private var footer: some View {
        HStack {
            Text("PhoneticXEUS · 4,000+ langs")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
            Spacer()
            Button("Quit") {
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q", modifiers: .command)
            .controlSize(.small)
        }
    }

    private var isRecording: Bool {
        if case .recording = state.phase { return true }
        return false
    }

    private var isEngineReady: Bool {
        if case .ready = state.phase { return true }
        return false
    }

    private var statusSubtitle: String {
        switch state.phase {
        case .downloading(let fraction, _, _):
            return String(format: "Downloading model… %.0f%%", fraction * 100)
        case .loading:
            return "Loading PhoneticXEUS…"
        case .ready(_, let loadMs):
            return String(format: "Ready · loaded in %.0fms", loadMs)
        case .recording:
            return "Recording speech…"
        case .decoding:
            return "Decoding phones…"
        case .error:
            return "Model unavailable"
        }
    }

    private var statusColor: Color {
        switch state.phase {
        case .downloading, .loading, .decoding: return .yellow
        case .ready: return .green
        case .recording: return .red
        case .error: return .orange
        }
    }
}
