import AppKit
import AVFoundation
import Combine
import Foundation
import SchwaCore

struct UtteranceItem: Identifiable, Equatable {
    let id = UUID()
    let timestamp: Date
    let formattedText: String
    let rawIPA: String
    let audioSeconds: Double
    let decodeMilliseconds: Double
    let phoneCount: Int
    let delivery: DeliveryOutcome
}

enum EnginePhase: Equatable {
    case downloading(fraction: Double, downloadedMB: Double, totalMB: Double)
    case loading
    case ready(modelName: String, loadMs: Double)
    case recording
    case decoding
    case error(String)
}

@MainActor
final class AppState: ObservableObject {
    @Published var phase: EnginePhase = .loading
    @Published var audioLevel: Float = 0
    @Published var recordingElapsed: Double = 0
    @Published var livePreviewIPA: String = ""
    @Published var liveCompletedChunks: Int = 0
    @Published var history: [UtteranceItem] = []
    @Published var lastBannerMessage: String?

    @Published var micAuthorized: Bool = false
    @Published var accessibilityAuthorized: Bool = false

    @Published var pushToTalkKey: PushToTalkKey {
        didSet {
            UserDefaults.standard.set(pushToTalkKey.rawValue, forKey: "schwa.hotkey.v2")
            hotkeyMonitor.key = pushToTalkKey
        }
    }

    @Published var insertPauses: Bool {
        didSet {
            UserDefaults.standard.set(insertPauses, forKey: "schwa.insertPauses")
        }
    }

    @Published var autoPaste: Bool {
        didSet {
            UserDefaults.standard.set(autoPaste, forKey: "schwa.autoPaste")
        }
    }

    @Published var restoreClipboard: Bool {
        didSet {
            UserDefaults.standard.set(restoreClipboard, forKey: "schwa.restoreClipboard")
        }
    }

    private var recognizer: PhoneRecognizer?
    private let recorder = AudioRecorder()
    private var activeTranscriber: IncrementalTranscriber?
    private let hotkeyMonitor = HotkeyMonitor()
    private var recordingStartTime: Date?
    private var elapsedTimer: Timer?
    private var permissionTimer: Timer?
    private var loadedModelName: String = ""
    private var loadedMs: Double = 0

    var onHUDStateChange: (() -> Void)?
    var onStatusIconChange: (() -> Void)?

    init() {
        let defaults = UserDefaults.standard
        self.pushToTalkKey = PushToTalkKey(rawValue: defaults.string(forKey: "schwa.hotkey.v2") ?? "") ?? .rightCommand
        self.insertPauses = defaults.object(forKey: "schwa.insertPauses") as? Bool ?? true
        self.autoPaste = defaults.object(forKey: "schwa.autoPaste") as? Bool ?? true
        self.restoreClipboard = defaults.object(forKey: "schwa.restoreClipboard") as? Bool ?? false

        refreshPermissions()
        configureCallbacks()
        loadModelAsync()
        startPermissionWatcher()
    }

    func refreshPermissions() {
        micAuthorized = (AudioRecorder.checkPermission() == .authorized)
        accessibilityAuthorized = TextInjector.hasAccessibilityPermission
    }

    func requestMicPermission() {
        Task {
            let granted = await AudioRecorder.requestPermission()
            self.micAuthorized = granted
            if !granted {
                TextInjector.openMicrophoneSettings()
            }
        }
    }

    func requestAccessibilityPermission() {
        _ = TextInjector.requestAccessibilityPermission()
        refreshPermissions()
    }

    private func startPermissionWatcher() {
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshPermissions()
            }
        }
    }

    private func configureCallbacks() {
        recorder.onLevelUpdate = { [weak self] level in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // Smooth slightly for crisp bar motion
                self.audioLevel = self.audioLevel * 0.45 + level * 0.55
            }
        }

        hotkeyMonitor.key = pushToTalkKey
        hotkeyMonitor.onPress = { [weak self] in
            self?.beginRecording()
        }
        hotkeyMonitor.onRelease = { [weak self] in
            self?.finishRecordingAndDecode()
        }
        hotkeyMonitor.onCancel = { [weak self] in
            self?.cancelRecording()
        }
        hotkeyMonitor.start()
    }

    func loadModelAsync() {
        phase = .loading
        onStatusIconChange?()

        Task.detached(priority: .userInitiated) {
            let paths: ModelPaths
            if let existing = ModelLocator.locate() {
                paths = existing
            } else {
                await MainActor.run {
                    self.phase = .downloading(fraction: 0, downloadedMB: 0, totalMB: 582)
                    self.onStatusIconChange?()
                }
                do {
                    paths = try await ModelDownloader.downloadDefaultModel { progress in
                        Task { @MainActor in
                            self.phase = .downloading(
                                fraction: progress.fraction,
                                downloadedMB: progress.downloadedMB,
                                totalMB: progress.totalMB
                            )
                        }
                    }
                } catch {
                    await MainActor.run {
                        self.phase = .error(error.localizedDescription)
                        self.onStatusIconChange?()
                    }
                    return
                }
            }

            await MainActor.run {
                self.phase = .loading
                self.onStatusIconChange?()
            }

            let start = CFAbsoluteTimeGetCurrent()
            do {
                let rec = try PhoneRecognizer(modelPaths: paths)
                let loadMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
                await MainActor.run {
                    self.recognizer = rec
                    self.loadedModelName = paths.name
                    self.loadedMs = loadMs
                    self.phase = .ready(modelName: paths.name, loadMs: loadMs)
                    self.onStatusIconChange?()
                }
            } catch {
                await MainActor.run {
                    self.phase = .error(error.localizedDescription)
                    self.onStatusIconChange?()
                }
            }
        }
    }

    func toggleManualRecording() {
        if case .recording = phase {
            finishRecordingAndDecode()
        } else {
            beginRecording()
        }
    }

    func beginRecording() {
        guard let recognizer else { return }
        if case .recording = phase { return }
        if case .decoding = phase { return }

        let micStatus = AudioRecorder.checkPermission()
        if micStatus == .notDetermined {
            requestMicPermission()
            return
        }
        if micStatus != .authorized {
            micAuthorized = false
            lastBannerMessage = "Microphone permission needed"
            TextInjector.openMicrophoneSettings()
            return
        }
        micAuthorized = true

        var chunkConfig = IncrementalTranscriber.Config()
        chunkConfig.insertPauses = self.insertPauses
        let transcriber = IncrementalTranscriber(recognizer: recognizer, config: chunkConfig) { [weak self] progress in
            Task { @MainActor [weak self] in
                guard let self, case .recording = self.phase else { return }
                self.liveCompletedChunks = progress.completedChunks
                self.livePreviewIPA = progress.previewIPA
                self.onHUDStateChange?()
            }
        }
        self.activeTranscriber = transcriber
        self.recorder.onAudioChunk = { samples, sr in
            transcriber.append(samples: samples, sampleRate: sr)
        }

        do {
            try recorder.start()
            recordingStartTime = Date()
            recordingElapsed = 0
            audioLevel = 0
            livePreviewIPA = ""
            liveCompletedChunks = 0
            lastBannerMessage = nil
            phase = .recording
            onStatusIconChange?()
            onHUDStateChange?()

            elapsedTimer?.invalidate()
            elapsedTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, let start = self.recordingStartTime else { return }
                    self.recordingElapsed = Date().timeIntervalSince(start)
                }
            }
        } catch {
            self.recorder.onAudioChunk = nil
            transcriber.cancel()
            self.activeTranscriber = nil
            lastBannerMessage = error.localizedDescription
            phase = .ready(modelName: loadedModelName, loadMs: loadedMs)
            onStatusIconChange?()
            onHUDStateChange?()
        }
    }

    func cancelRecording() {
        guard case .recording = phase else { return }
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        recorder.onAudioChunk = nil
        _ = recorder.stop()
        activeTranscriber?.cancel()
        activeTranscriber = nil
        recordingStartTime = nil
        recordingElapsed = 0
        audioLevel = 0
        livePreviewIPA = ""
        liveCompletedChunks = 0
        phase = .ready(modelName: loadedModelName, loadMs: loadedMs)
        onStatusIconChange?()
        onHUDStateChange?()
    }

    func finishRecordingAndDecode() {
        guard case .recording = phase else { return }
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        recorder.onAudioChunk = nil
        let audio = recorder.stop()
        let transcriber = activeTranscriber
        activeTranscriber = nil
        let heldSeconds = recordingStartTime.map { Date().timeIntervalSince($0) } ?? audio.durationSeconds
        recordingStartTime = nil
        audioLevel = 0
        livePreviewIPA = ""
        liveCompletedChunks = 0

        // Ignore brief accidental key taps (< 180ms)
        guard heldSeconds >= 0.18, audio.durationSeconds >= 0.15, let transcriber else {
            transcriber?.cancel()
            phase = .ready(modelName: loadedModelName, loadMs: loadedMs)
            onStatusIconChange?()
            onHUDStateChange?()
            return
        }

        phase = .decoding
        onStatusIconChange?()
        onHUDStateChange?()

        let autoPaste = self.autoPaste
        let restoreClipboard = self.restoreClipboard

        Task.detached(priority: .userInitiated) {
            let result = await transcriber.finish()

            await MainActor.run {
                let formatted = IPAFormatting.wrap(result.ipa)
                if !formatted.isEmpty {
                    let outcome = TextInjector.deliver(
                        formatted,
                        autoPaste: autoPaste,
                        restoreClipboard: restoreClipboard
                    )
                    let item = UtteranceItem(
                        timestamp: Date(),
                        formattedText: formatted,
                        rawIPA: result.ipa,
                        audioSeconds: result.audioDurationSeconds,
                        decodeMilliseconds: result.inferenceMilliseconds,
                        phoneCount: result.tokens.count,
                        delivery: outcome
                    )
                    self.history.insert(item, at: 0)
                    if self.history.count > 20 {
                        self.history.removeLast(self.history.count - 20)
                    }
                    self.lastBannerMessage = nil
                } else {
                    self.lastBannerMessage = "No speech detected"
                }

                self.phase = .ready(modelName: self.loadedModelName, loadMs: self.loadedMs)
                self.onStatusIconChange?()
                self.onHUDStateChange?()
            }
        }
    }

    func copyItem(_ item: UtteranceItem) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(item.formattedText, forType: .string)
    }

    func clearHistory() {
        history.removeAll()
    }
}
