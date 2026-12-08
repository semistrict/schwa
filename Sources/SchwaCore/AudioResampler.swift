import AVFoundation
import Foundation

public enum AudioResamplerError: Error, LocalizedError {
    case failedToOpenAudioFile(String)
    case failedToCreateFormat
    case failedToCreateConverter
    case conversionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .failedToOpenAudioFile(let path):
            return "Failed to open audio file at \(path)"
        case .failedToCreateFormat:
            return "Failed to create 16 kHz mono audio format"
        case .failedToCreateConverter:
            return "Failed to create AVAudioConverter"
        case .conversionFailed(let detail):
            return "Audio resampling failed: \(detail)"
        }
    }
}

public enum AudioResampler {
    public static let targetSampleRate: Double = 16000.0

    public static func loadMono16kHz(url: URL) throws -> [Float] {
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: url)
        } catch {
            throw AudioResamplerError.failedToOpenAudioFile(url.path)
        }

        let inputFormat = file.processingFormat
        let frameCount = AVAudioFrameCount(file.length)
        guard frameCount > 0,
              let inputBuffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: frameCount)
        else {
            return []
        }

        try file.read(into: inputBuffer)

        if inputFormat.sampleRate == targetSampleRate,
           inputFormat.channelCount == 1,
           let channel = inputBuffer.floatChannelData?[0]
        {
            return Array(UnsafeBufferPointer(start: channel, count: Int(inputBuffer.frameLength)))
        }

        return try convertBufferToMono16kHz(inputBuffer)
    }

    public static func resampleTo16kHz(samples: [Float], fromSampleRate: Int32) throws -> [Float] {
        guard !samples.isEmpty else { return [] }
        if fromSampleRate == Int32(targetSampleRate) {
            return samples
        }

        guard let srcFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Double(fromSampleRate),
            channels: 1,
            interleaved: false
        ),
            let srcBuffer = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: AVAudioFrameCount(samples.count)),
            let dst = srcBuffer.floatChannelData?[0]
        else {
            throw AudioResamplerError.failedToCreateFormat
        }

        samples.withUnsafeBufferPointer { buf in
            if let base = buf.baseAddress {
                dst.update(from: base, count: samples.count)
            }
        }
        srcBuffer.frameLength = AVAudioFrameCount(samples.count)

        return try convertBufferToMono16kHz(srcBuffer)
    }

    private static func convertBufferToMono16kHz(_ inputBuffer: AVAudioPCMBuffer) throws -> [Float] {
        guard let outputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: targetSampleRate,
            channels: 1,
            interleaved: false
        ) else {
            throw AudioResamplerError.failedToCreateFormat
        }

        guard let converter = AVAudioConverter(from: inputBuffer.format, to: outputFormat) else {
            throw AudioResamplerError.failedToCreateConverter
        }

        let ratio = targetSampleRate / inputBuffer.format.sampleRate
        let estimatedFrames = AVAudioFrameCount(ceil(Double(inputBuffer.frameLength) * ratio)) + 64
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: estimatedFrames) else {
            throw AudioResamplerError.failedToCreateFormat
        }

        var error: NSError?
        var providedInput = false
        let status = converter.convert(to: outputBuffer, error: &error) { _, outStatus in
            if providedInput {
                outStatus.pointee = .endOfStream
                return nil
            }
            providedInput = true
            outStatus.pointee = .haveData
            return inputBuffer
        }

        if status == .error {
            throw AudioResamplerError.conversionFailed(error?.localizedDescription ?? "Unknown converter error")
        }

        let outCount = Int(outputBuffer.frameLength)
        guard outCount > 0, let channel = outputBuffer.floatChannelData?[0] else {
            return []
        }
        return Array(UnsafeBufferPointer(start: channel, count: outCount))
    }
}
