@preconcurrency import AVFoundation
import Foundation

public struct RecordedAudio: Sendable {
    public let samples: [Float]
    public let sampleRate: Int32

    public var durationSeconds: Double {
        sampleRate > 0 ? Double(samples.count) / Double(sampleRate) : 0
    }
}

public enum AudioRecorderError: Error, LocalizedError {
    case permissionDenied
    case noInputDevice
    case engineStartFailed(Error)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Microphone access is denied. Enable Schwa in System Settings → Privacy & Security → Microphone."
        case .noInputDevice:
            return "No audio input device available."
        case .engineStartFailed(let err):
            return "Failed to start audio engine: \(err.localizedDescription)"
        }
    }
}

public final class AudioRecorder: @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var samples: [Float] = []
    private var currentSampleRate: Int32 = 16000
    private var isRecording = false

    public var onLevelUpdate: (@Sendable (Float) -> Void)?
    public var onAudioChunk: (@Sendable ([Float], Int32) -> Void)?

    public init() {}

    public static func checkPermission() -> AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    public static func requestPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    public func start() throws {
        lock.lock()
        guard !isRecording else {
            lock.unlock()
            return
        }
        samples.removeAll(keepingCapacity: true)
        lock.unlock()

        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw AudioRecorderError.noInputDevice
        }

        lock.lock()
        currentSampleRate = Int32(inputFormat.sampleRate.rounded())
        isRecording = true
        lock.unlock()

        let levelCallback = onLevelUpdate
        let chunkCallback = onAudioChunk
        let sampleRate = Int32(inputFormat.sampleRate.rounded())
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            guard let self else { return }
            guard let channelData = buffer.floatChannelData else { return }
            let frameLength = Int(buffer.frameLength)
            guard frameLength > 0 else { return }

            let channels = Int(buffer.format.channelCount)
            var mono = [Float](repeating: 0, count: frameLength)
            var sumSq: Float = 0

            if channels == 1 {
                let src = channelData[0]
                for i in 0..<frameLength {
                    let v = src[i]
                    mono[i] = v
                    sumSq += v * v
                }
            } else {
                let invCh = 1.0 / Float(channels)
                for i in 0..<frameLength {
                    var s: Float = 0
                    for ch in 0..<channels {
                        s += channelData[ch][i]
                    }
                    let v = s * invCh
                    mono[i] = v
                    sumSq += v * v
                }
            }

            let rms = sqrtf(sumSq / Float(frameLength))
            // Map RMS roughly to 0...1 for UI visualizer
            let normalized = min(1.0, max(0.0, (log10f(max(rms, 1e-5)) + 2.6) / 2.1))

            var active = false
            self.lock.lock()
            if self.isRecording {
                self.samples.append(contentsOf: mono)
                active = true
            }
            self.lock.unlock()

            if active {
                levelCallback?(normalized)
                chunkCallback?(mono, sampleRate)
            }
        }

        do {
            engine.prepare()
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            lock.lock()
            isRecording = false
            lock.unlock()
            throw AudioRecorderError.engineStartFailed(error)
        }
    }

    public func stop() -> RecordedAudio {
        lock.lock()
        let wasRecording = isRecording
        isRecording = false
        let captured = samples
        let sr = currentSampleRate
        samples.removeAll(keepingCapacity: false)
        lock.unlock()

        if wasRecording {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }

        // Trim leading/trailing near-silence? Keep a small margin so ZIPA gets clean onset/offset.
        return RecordedAudio(samples: captured, sampleRate: sr)
    }
}
