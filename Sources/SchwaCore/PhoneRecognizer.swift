import COnnxRuntime
import Foundation

public enum OutputFormat: String, CaseIterable, Identifiable, Sendable {
    case slashes = "slashes"
    case llmTag = "llm_tag"
    case raw = "raw"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .slashes: return "/ipa/"
        case .llmTag: return "[spoken IPA: …]"
        case .raw: return "Raw IPA"
        }
    }

    public func apply(to ipa: String) -> String {
        let trimmed = ipa.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        switch self {
        case .slashes:
            return "/\(trimmed)/"
        case .llmTag:
            return "[spoken IPA: \(trimmed)]"
        case .raw:
            return trimmed
        }
    }
}

public struct PhoneToken: Sendable, Equatable {
    public let symbol: String
    public let timestamp: Double
}

public struct RecognitionResult: Sendable, Equatable {
    public let ipa: String
    public let rawText: String
    public let tokens: [PhoneToken]
    public let audioDurationSeconds: Double
    public let inferenceDurationSeconds: Double

    public var inferenceMilliseconds: Double { inferenceDurationSeconds * 1000.0 }
    public var realTimeFactor: Double {
        audioDurationSeconds > 0 ? inferenceDurationSeconds / audioDurationSeconds : 0
    }
}

public enum PhoneRecognizerError: Error, LocalizedError {
    case modelNotFound
    case failedToLoadVocab(String)
    case failedToCreateRecognizer(String)
    case inferenceFailed(String)

    public var errorDescription: String? {
        switch self {
        case .modelNotFound:
            return "PhoneticXEUS model files not found. Run scripts/setup.sh."
        case .failedToLoadVocab(let detail):
            return "Failed to load ipa_vocab.json: \(detail)"
        case .failedToCreateRecognizer(let detail):
            return "Failed to initialize ONNX Runtime session: \(detail)"
        case .inferenceFailed(let detail):
            return "ONNX Runtime inference failed: \(detail)"
        }
    }
}

public final class PhoneRecognizer: @unchecked Sendable {
    private let engine: OpaquePointer
    private let idToSymbol: [Int32: String]
    private let blankId: Int32
    private let queue = DispatchQueue(label: "com.schwa.recognizer", qos: .userInitiated)
    public let modelPaths: ModelPaths

    public init(modelPaths: ModelPaths, numThreads: Int32 = Int32(min(8, max(4, ProcessInfo.processInfo.activeProcessorCount)))) throws {
        self.modelPaths = modelPaths

        // Load symbol -> id map from ipa_vocab.json
        let vocabData: Data
        do {
            vocabData = try Data(contentsOf: modelPaths.vocabURL)
        } catch {
            throw PhoneRecognizerError.failedToLoadVocab(error.localizedDescription)
        }

        guard let symbolToId = try? JSONDecoder().decode([String: Int32].self, from: vocabData) else {
            throw PhoneRecognizerError.failedToLoadVocab("Invalid JSON map at \(modelPaths.vocabURL.path)")
        }

        var reverse: [Int32: String] = [:]
        reverse.reserveCapacity(symbolToId.count)
        for (sym, id) in symbolToId {
            reverse[id] = sym
        }
        self.idToSymbol = reverse
        self.blankId = symbolToId["<blank>"] ?? 0

        var cError: UnsafeMutablePointer<CChar>?
        let handle = modelPaths.modelURL.path.withCString { pathCStr in
            schwa_ort_create(pathCStr, numThreads, &cError)
        }

        if let cError {
            let msg = String(cString: cError)
            schwa_ort_free_string(cError)
            throw PhoneRecognizerError.failedToCreateRecognizer(msg)
        }

        guard let handle else {
            throw PhoneRecognizerError.failedToCreateRecognizer(modelPaths.modelURL.path)
        }
        self.engine = handle
    }

    deinit {
        schwa_ort_destroy(engine)
    }

    public func transcribe(
        samples: [Float],
        sampleRate: Int32 = 16000,
        insertPauses: Bool = true
    ) -> RecognitionResult {
        queue.sync {
            guard !samples.isEmpty else {
                return RecognitionResult(
                    ipa: "",
                    rawText: "",
                    tokens: [],
                    audioDurationSeconds: 0,
                    inferenceDurationSeconds: 0
                )
            }

            let pcm16k: [Float]
            if sampleRate == 16000 {
                pcm16k = samples
            } else {
                pcm16k = (try? AudioResampler.resampleTo16kHz(samples: samples, fromSampleRate: sampleRate)) ?? samples
            }

            let audioDuration = Double(pcm16k.count) / 16000.0
            guard pcm16k.count >= 400 else {
                return RecognitionResult(
                    ipa: "",
                    rawText: "",
                    tokens: [],
                    audioDurationSeconds: audioDuration,
                    inferenceDurationSeconds: 0
                )
            }

            let start = CFAbsoluteTimeGetCurrent()
            var cResult = pcm16k.withUnsafeBufferPointer { buf -> SchwaCtcResult in
                guard let base = buf.baseAddress else {
                    return SchwaCtcResult()
                }
                return schwa_ort_decode_ctc(engine, base, Int64(buf.count), blankId)
            }
            let elapsed = CFAbsoluteTimeGetCurrent() - start
            defer { schwa_ort_free_result(&cResult) }

            if cResult.error_message != nil {
                return RecognitionResult(
                    ipa: "",
                    rawText: "",
                    tokens: [],
                    audioDurationSeconds: audioDuration,
                    inferenceDurationSeconds: elapsed
                )
            }

            let totalFrames = max(1, Int(cResult.total_frames))
            let frameDuration = audioDuration / Double(totalFrames)
            let count = Int(cResult.count)

            var phoneTokens: [PhoneToken] = []
            phoneTokens.reserveCapacity(count)

            if count > 0, let ids = cResult.token_ids, let frames = cResult.frame_indices {
                for i in 0..<count {
                    let id = ids[i]
                    guard let sym = idToSymbol[id] else { continue }
                    if sym.hasPrefix("<") && sym.hasSuffix(">") {
                        continue
                    }
                    let trimmed = sym.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    let ts = Double(frames[i]) * frameDuration
                    phoneTokens.append(PhoneToken(symbol: trimmed, timestamp: ts))
                }
            }

            let rawJoined = phoneTokens.map(\.symbol).joined()
            let formatted = insertPauses ? Self.formatWithPauses(phoneTokens) : rawJoined

            return RecognitionResult(
                ipa: formatted,
                rawText: rawJoined,
                tokens: phoneTokens,
                audioDurationSeconds: audioDuration,
                inferenceDurationSeconds: elapsed
            )
        }
    }

    public func transcribeWav(url: URL, insertPauses: Bool = true) throws -> RecognitionResult {
        let samples16k = try AudioResampler.loadMono16kHz(url: url)
        return transcribe(samples: samples16k, sampleRate: 16000, insertPauses: insertPauses)
    }

    /// Inserts rhythmic phrase pauses derived from CTC token timestamps.
    /// Gaps <350ms stay joined so long stressed vowels aren't split mid-word;
    /// medium pauses (>=350ms) become spaces and longer pauses (>=650ms) become `|`.
    public static func formatWithPauses(
        _ tokens: [PhoneToken],
        spaceThreshold: Double = 0.35,
        clauseThreshold: Double = 0.65
    ) -> String {
        guard !tokens.isEmpty else { return "" }
        var out = ""
        out.reserveCapacity(tokens.count * 2)

        var prevTS: Double?
        for token in tokens {
            if let prev = prevTS {
                let gap = token.timestamp - prev
                if gap >= clauseThreshold {
                    out.append(" | ")
                } else if gap >= spaceThreshold {
                    out.append(" ")
                }
            }
            out.append(token.symbol)
            prevTS = token.timestamp
        }
        return out
    }
}
