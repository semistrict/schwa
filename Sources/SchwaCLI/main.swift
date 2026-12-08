import Foundation
import SchwaCore

func printUsage() {
    fputs("""
    Usage: schwa-cli [--raw | --slashes | --tag] [--no-pauses] <file1.wav> [file2.wav ...]

    Transcribes speech directly into universal IPA using PhoneticXEUS.
    """, stderr)
}

var format: OutputFormat = .slashes
var insertPauses = true
var files: [String] = []

for arg in CommandLine.arguments.dropFirst() {
    switch arg {
    case "--raw":
        format = .raw
    case "--slashes":
        format = .slashes
    case "--tag":
        format = .llmTag
    case "--no-pauses":
        insertPauses = false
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
    fputs("Error: ZIPA model not found. Run scripts/setup.sh first.\n", stderr)
    exit(1)
}

do {
    let loadStart = CFAbsoluteTimeGetCurrent()
    let recognizer = try PhoneRecognizer(modelPaths: paths)
    let loadMs = (CFAbsoluteTimeGetCurrent() - loadStart) * 1000.0
    fputs(String(format: "Loaded %@ in %.0f ms\n", paths.name, loadMs), stderr)

    for file in files {
        let url = URL(fileURLWithPath: (file as NSString).expandingTildeInPath)
        let result = try recognizer.transcribeWav(url: url, insertPauses: insertPauses)
        let formatted = format.apply(to: result.ipa)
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
