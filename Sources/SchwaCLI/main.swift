import Foundation
import SchwaCore

func printUsage() {
    fputs("""
    Usage: schwa-cli [--no-pauses] [--incremental] <file1.wav> [file2.wav ...]

    Transcribes speech directly into universal /ipa/ using PhoneticXEUS.
    """, stderr)
}

var insertPauses = true
var forceIncremental = false
var files: [String] = []

for arg in CommandLine.arguments.dropFirst() {
    switch arg {
    case "--no-pauses":
        insertPauses = false
    case "--incremental":
        forceIncremental = true
    case "-h", "--help":
        printUsage()
        exit(0)
    default:
        files.append(arg)
    }
}

guard !files.isEmpty else {
    printUsage()
    exit(1)
}

guard let paths = ModelLocator.locate() else {
    fputs("Error: PhoneticXEUS model not found. Run scripts/setup.sh first.\n", stderr)
    exit(1)
}

let semaphore = DispatchSemaphore(value: 0)
Task {
    defer { semaphore.signal() }
    do {
        let loadStart = CFAbsoluteTimeGetCurrent()
        let recognizer = try PhoneRecognizer(modelPaths: paths)
        let loadMs = (CFAbsoluteTimeGetCurrent() - loadStart) * 1000.0
        fputs(String(format: "Loaded %@ in %.0f ms\n", paths.name, loadMs), stderr)

        for file in files {
            let url = URL(fileURLWithPath: (file as NSString).expandingTildeInPath)
            let samples = try AudioResampler.loadMono16kHz(url: url)
            let duration = Double(samples.count) / 16000.0

            let result: RecognitionResult
            if forceIncremental || duration > 12.0 {
                var cfg = IncrementalTranscriber.Config()
                cfg.insertPauses = insertPauses
                let inc = IncrementalTranscriber(recognizer: recognizer, config: cfg)
                let hop = 1600 // 100ms hops simulating live mic stream
                var i = 0
                while i < samples.count {
                    let end = min(samples.count, i + hop)
                    inc.append(samples: Array(samples[i..<end]), sampleRate: 16000)
                    i = end
                }
                result = await inc.finish()
            } else {
                result = recognizer.transcribe(samples: samples, sampleRate: 16000, insertPauses: insertPauses)
            }

            let formatted = IPAFormatting.wrap(result.ipa)
            print("\(url.lastPathComponent): \(formatted)")
            fputs(
                String(
                    format: "  audio=%.2fs  decode=%.1fms  RTF=%.4f  phones=%d\n",
                    result.audioDurationSeconds,
                    result.inferenceMilliseconds,
                    result.realTimeFactor,
                    result.tokens.count
                ),
                stderr
            )
        }
    } catch {
        fputs("Error: \(error.localizedDescription)\n", stderr)
        exit(1)
    }
}
semaphore.wait()
