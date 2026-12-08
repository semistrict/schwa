import Foundation

public struct IncrementalProgress: Sendable, Equatable {
    public let completedChunks: Int
    public let previewIPA: String
}

/// Streams incoming microphone audio into speech-bounded chunks and decodes completed chunks
/// in the background while the user is still speaking.
///
/// This eliminates the quadratic attention stall on long utterances and keeps end-of-speech
/// release latency down to just the final tail segment (~150–250ms).
public final class IncrementalTranscriber: @unchecked Sendable {
    public struct Config: Sendable {
        /// Minimum buffered audio before cutting on a natural silence pause.
        public var minChunkSeconds: Double = 3.5
        /// Maximum chunk length before forcing a split at the quietest recent dip.
        public var maxChunkSeconds: Double = 10.0
        /// Continuous quiet duration required to trigger a natural pause split.
        public var pauseSplitSeconds: Double = 0.28
        /// Overlap carried into the next chunk on a forced (no-pause) split so boundary phones aren't clipped.
        public var forcedOverlapSeconds: Double = 0.30
        /// RMS below this level counts as quiet/silence for pause detection.
        public var silenceRMSThreshold: Float = 0.012
        /// Chunks whose peak 20ms-window RMS stays below this floor are skipped as pure silence.
        public var speechPeakRMSFloor: Float = 0.006
        /// Whether to insert intra-chunk timestamp pauses.
        public var insertPauses: Bool = true

        public init() {}
    }

    private enum BoundaryKind: Sendable {
        case pause
        case forcedOverlap
        case end
    }

    private struct ChunkJob: Sendable {
        let index: Int
        let samples: [Float]
        let sampleRate: Int32
        let boundaryAfter: BoundaryKind
        let hadLeadingOverlap: Bool
    }

    private struct DecodedChunk: Sendable {
        let index: Int
        let result: RecognitionResult
        let boundaryAfter: BoundaryKind
        let hadLeadingOverlap: Bool
    }

    private let recognizer: PhoneRecognizer
    private let config: Config
    private let onProgress: (@Sendable (IncrementalProgress) -> Void)?

    private let stateLock = NSLock()
    private let decodeQueue = DispatchQueue(label: "com.schwa.incremental.decode", qos: .userInitiated)
    private let group = DispatchGroup()

    private var buffer: [Float] = []
    private var sampleRate: Int32 = 16000
    private var totalAudioSeconds: Double = 0
    private var nextChunkIndex: Int = 0
    private var nextChunkHasOverlap: Bool = false
    private var speechSeenInBuffer: Bool = false
    private var consecutiveQuietSamples: Int = 0
    private var cancelled: Bool = false
    private var finished: Bool = false

    private var decodedChunks: [DecodedChunk] = []

    public init(
        recognizer: PhoneRecognizer,
        config: Config = Config(),
        onProgress: (@Sendable (IncrementalProgress) -> Void)? = nil
    ) {
        self.recognizer = recognizer
        self.config = config
        self.onProgress = onProgress
    }

    public func append(samples: [Float], sampleRate: Int32) {
        guard !samples.isEmpty, sampleRate > 0 else { return }

        var jobToDispatch: ChunkJob?

        stateLock.lock()
        guard !cancelled && !finished else {
            stateLock.unlock()
            return
        }

        if buffer.isEmpty {
            self.sampleRate = sampleRate
        }
        let sr = Double(self.sampleRate)
        buffer.append(contentsOf: samples)
        totalAudioSeconds += Double(samples.count) / sr

        // Track speech activity and trailing quiet duration in 20ms steps
        let rms = Self.computeRMS(samples)
        if rms >= config.silenceRMSThreshold {
            speechSeenInBuffer = true
            consecutiveQuietSamples = 0
        } else {
            consecutiveQuietSamples += samples.count
        }

        let bufferedSeconds = Double(buffer.count) / sr
        let quietSeconds = Double(consecutiveQuietSamples) / sr

        // Case 1: User paused naturally after at least minChunkSeconds of speech
        if speechSeenInBuffer
            && bufferedSeconds >= config.minChunkSeconds
            && quietSeconds >= config.pauseSplitSeconds
        {
            // Keep ~60ms of trailing silence so the acoustic model sees clean release
            let keepTail = min(consecutiveQuietSamples / 2, Int(0.06 * sr))
            let cutPoint = max(1, buffer.count - keepTail)
            let chunkSamples = Array(buffer[0..<cutPoint])
            buffer.removeFirst(cutPoint)

            let job = ChunkJob(
                index: nextChunkIndex,
                samples: chunkSamples,
                sampleRate: self.sampleRate,
                boundaryAfter: .pause,
                hadLeadingOverlap: nextChunkHasOverlap
            )
            nextChunkIndex += 1
            nextChunkHasOverlap = false
            speechSeenInBuffer = false
            consecutiveQuietSamples = buffer.count
            jobToDispatch = job
        }
        // Case 2: Continuous speech hit maxChunkSeconds — split at the quietest recent dip with overlap
        else if bufferedSeconds >= config.maxChunkSeconds {
            let searchWindowSamples = min(buffer.count, Int(2.0 * sr))
            let cutPoint = Self.findQuietestCutPoint(
                in: buffer,
                searchStart: buffer.count - searchWindowSamples,
                windowSamples: max(1, Int(0.04 * sr))
            )
            let overlapSamples = min(cutPoint, Int(config.forcedOverlapSeconds * sr))
            let chunkSamples = Array(buffer[0..<cutPoint])
            let keepFrom = max(0, cutPoint - overlapSamples)
            buffer.removeFirst(keepFrom)

            let job = ChunkJob(
                index: nextChunkIndex,
                samples: chunkSamples,
                sampleRate: self.sampleRate,
                boundaryAfter: .forcedOverlap,
                hadLeadingOverlap: nextChunkHasOverlap
            )
            nextChunkIndex += 1
            nextChunkHasOverlap = true
            speechSeenInBuffer = true
            consecutiveQuietSamples = 0
            jobToDispatch = job
        }
        stateLock.unlock()

        if let job = jobToDispatch {
            enqueueDecode(job)
        }
    }

    public func cancel() {
        stateLock.lock()
        cancelled = true
        buffer.removeAll(keepingCapacity: false)
        stateLock.unlock()
    }

    public func finish() async -> RecognitionResult {
        let releaseStart = CFAbsoluteTimeGetCurrent()

        let prep: (alreadyFinished: Bool, tailJob: ChunkJob?, totalAudio: Double) = stateLock.withLock {
            guard !finished else {
                return (true, nil, 0)
            }
            finished = true
            var job: ChunkJob?
            if !cancelled && !buffer.isEmpty {
                let remaining = buffer
                buffer.removeAll(keepingCapacity: false)
                let sr = self.sampleRate
                // Only decode tail if it's at least 120ms and has speech above noise floor
                if Double(remaining.count) / Double(sr) >= 0.12 {
                    job = ChunkJob(
                        index: nextChunkIndex,
                        samples: remaining,
                        sampleRate: sr,
                        boundaryAfter: .end,
                        hadLeadingOverlap: nextChunkHasOverlap
                    )
                    nextChunkIndex += 1
                }
            }
            return (false, job, totalAudioSeconds)
        }

        if prep.alreadyFinished {
            return RecognitionResult(ipa: "", rawText: "", tokens: [], audioDurationSeconds: 0, inferenceDurationSeconds: 0)
        }

        if let tailJob = prep.tailJob {
            enqueueDecode(tailJob)
        }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            group.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
                continuation.resume()
            }
        }

        let tailWaitElapsed = CFAbsoluteTimeGetCurrent() - releaseStart

        let finalState: (isCancelled: Bool, chunks: [DecodedChunk]) = stateLock.withLock {
            (cancelled, decodedChunks.sorted { $0.index < $1.index })
        }

        if finalState.isCancelled {
            return RecognitionResult(ipa: "", rawText: "", tokens: [], audioDurationSeconds: 0, inferenceDurationSeconds: 0)
        }

        let stitched = Self.stitch(finalState.chunks)
        return RecognitionResult(
            ipa: stitched.ipa,
            rawText: stitched.rawText,
            tokens: stitched.tokens,
            audioDurationSeconds: prep.totalAudio,
            inferenceDurationSeconds: tailWaitElapsed
        )
    }

    private func enqueueDecode(_ job: ChunkJob) {
        group.enter()
        decodeQueue.async { [weak self] in
            guard let self else { return }
            defer { self.group.leave() }

            self.stateLock.lock()
            let isCancelled = self.cancelled
            self.stateLock.unlock()
            if isCancelled { return }

            // Skip chunks that contain only ambient room noise (prevents whole-chunk waveform norm hallucination)
            let peakRMS = Self.peakWindowRMS(job.samples, sampleRate: job.sampleRate)
            if peakRMS < self.config.speechPeakRMSFloor {
                return
            }

            let trimmed = Self.trimOuterSilence(
                job.samples,
                sampleRate: job.sampleRate,
                threshold: self.config.speechPeakRMSFloor * 0.85,
                padSeconds: 0.08
            )
            guard Double(trimmed.count) / Double(job.sampleRate) >= 0.10 else { return }

            let result = self.recognizer.transcribe(
                samples: trimmed,
                sampleRate: job.sampleRate,
                insertPauses: self.config.insertPauses
            )

            let decoded = DecodedChunk(
                index: job.index,
                result: result,
                boundaryAfter: job.boundaryAfter,
                hadLeadingOverlap: job.hadLeadingOverlap
            )

            var progressSnapshot: IncrementalProgress?
            self.stateLock.lock()
            if !self.cancelled {
                self.decodedChunks.append(decoded)
                let ordered = self.decodedChunks.sorted { $0.index < $1.index }
                let preview = Self.stitch(ordered).ipa
                progressSnapshot = IncrementalProgress(
                    completedChunks: ordered.count,
                    previewIPA: preview
                )
            }
            self.stateLock.unlock()

            if let progressSnapshot {
                self.onProgress?(progressSnapshot)
            }
        }
    }

    /// Stitches decoded chunks in order, inserting ` | ` at natural pauses and deduplicating
    /// overlapping boundary phones on forced splits.
    private static func stitch(_ chunks: [DecodedChunk]) -> (ipa: String, rawText: String, tokens: [PhoneToken]) {
        var combinedIPA = ""
        var combinedRaw = ""
        var combinedTokens: [PhoneToken] = []
        var prevBoundary: BoundaryKind = .end
        var timeOffset: Double = 0

        for chunk in chunks {
            let chunkTokens = chunk.result.tokens
            guard !chunkTokens.isEmpty else {
                timeOffset += chunk.result.audioDurationSeconds
                continue
            }

            if combinedTokens.isEmpty {
                combinedIPA = chunk.result.ipa
                combinedRaw = chunk.result.rawText
                combinedTokens = chunkTokens.map { PhoneToken(symbol: $0.symbol, timestamp: $0.timestamp + timeOffset) }
            } else if prevBoundary == .forcedOverlap && chunk.hadLeadingOverlap {
                // Deduplicate overlapping phones between the end of the previous chunk and start of this one.
                let dropCount = findOverlapLength(
                    previous: combinedTokens.map(\.symbol),
                    next: chunkTokens.map(\.symbol),
                    maxOverlap: 8
                )
                let keptTokens = Array(chunkTokens.dropFirst(dropCount))
                if !keptTokens.isEmpty {
                    let tailFormatted = PhoneRecognizer.formatWithPauses(keptTokens)
                    combinedIPA.append(tailFormatted)
                    combinedRaw.append(keptTokens.map(\.symbol).joined())
                    combinedTokens.append(
                        contentsOf: keptTokens.map { PhoneToken(symbol: $0.symbol, timestamp: $0.timestamp + timeOffset) }
                    )
                }
            } else {
                // Natural silence pause between chunks
                combinedIPA.append(" | ")
                combinedIPA.append(chunk.result.ipa)
                combinedRaw.append(chunk.result.rawText)
                combinedTokens.append(
                    contentsOf: chunkTokens.map { PhoneToken(symbol: $0.symbol, timestamp: $0.timestamp + timeOffset) }
                )
            }

            prevBoundary = chunk.boundaryAfter
            timeOffset += chunk.result.audioDurationSeconds
        }

        return (combinedIPA, combinedRaw, combinedTokens)
    }

    /// Finds the longest suffix of `previous` that matches a prefix of `next` (up to `maxOverlap` phones).
    /// Also allows 1-phone mismatch tolerance at the very edge when overlap >= 3.
    private static func findOverlapLength(previous: [String], next: [String], maxOverlap: Int) -> Int {
        let limit = min(maxOverlap, min(previous.count, next.count))
        guard limit > 0 else { return 0 }

        // Exact suffix/prefix match first (longest wins)
        for len in stride(from: limit, through: 1, by: -1) {
            let prevSlice = previous[(previous.count - len)..<previous.count]
            let nextSlice = next[0..<len]
            if prevSlice.elementsEqual(nextSlice) {
                return len
            }
        }

        // Fallback: allow a 1-phone edge shift (skip 1 trailing phone from prev or 1 leading phone from next)
        if previous.count >= 3 && next.count >= 3 {
            for len in stride(from: min(limit - 1, 5), through: 2, by: -1) {
                let prevSlice = previous[(previous.count - len - 1)..<(previous.count - 1)]
                let nextSlice = next[0..<len]
                if prevSlice.elementsEqual(nextSlice) {
                    return len
                }
            }
        }

        return 0
    }

    private static func computeRMS(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sumSq: Float = 0
        for s in samples {
            sumSq += s * s
        }
        return sqrtf(sumSq / Float(samples.count))
    }

    private static func peakWindowRMS(_ samples: [Float], sampleRate: Int32) -> Float {
        let win = max(1, Int(Double(sampleRate) * 0.02))
        var peak: Float = 0
        var i = 0
        while i < samples.count {
            let end = min(samples.count, i + win)
            var sumSq: Float = 0
            for j in i..<end {
                let v = samples[j]
                sumSq += v * v
            }
            let r = sqrtf(sumSq / Float(end - i))
            if r > peak { peak = r }
            i = end
        }
        return peak
    }

    private static func trimOuterSilence(
        _ samples: [Float],
        sampleRate: Int32,
        threshold: Float,
        padSeconds: Double
    ) -> [Float] {
        let win = max(1, Int(Double(sampleRate) * 0.02))
        let pad = Int(Double(sampleRate) * padSeconds)

        var firstSpeech = -1
        var lastSpeech = -1

        var i = 0
        while i < samples.count {
            let end = min(samples.count, i + win)
            var sumSq: Float = 0
            for j in i..<end {
                let v = samples[j]
                sumSq += v * v
            }
            let r = sqrtf(sumSq / Float(end - i))
            if r >= threshold {
                if firstSpeech < 0 { firstSpeech = i }
                lastSpeech = end
            }
            i = end
        }

        guard firstSpeech >= 0, lastSpeech > firstSpeech else { return [] }
        let start = max(0, firstSpeech - pad)
        let end = min(samples.count, lastSpeech + pad)
        return Array(samples[start..<end])
    }

    private static func findQuietestCutPoint(
        in samples: [Float],
        searchStart: Int,
        windowSamples: Int
    ) -> Int {
        let start = max(0, searchStart)
        let end = samples.count
        guard end - start > windowSamples else { return end }

        var bestIndex = end - windowSamples / 2
        var bestEnergy: Float = .greatestFiniteMagnitude
        let step = max(1, windowSamples / 2)

        var i = start
        while i + windowSamples <= end {
            var sumSq: Float = 0
            for j in i..<(i + windowSamples) {
                let v = samples[j]
                sumSq += v * v
            }
            if sumSq < bestEnergy {
                bestEnergy = sumSq
                bestIndex = i + windowSamples / 2
            }
            i += step
        }
        return bestIndex
    }
}
