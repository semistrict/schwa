import Foundation

public struct DownloadProgress: Sendable, Equatable {
    public let fraction: Double
    public let downloadedBytes: Int64
    public let totalBytes: Int64

    public var downloadedMB: Double { Double(downloadedBytes) / 1_000_000.0 }
    public var totalMB: Double { Double(totalBytes) / 1_000_000.0 }
}

public enum ModelDownloaderError: Error, LocalizedError {
    case httpError(Int)
    case emptyDownload

    public var errorDescription: String? {
        switch self {
        case .httpError(let code):
            return "Model download failed (HTTP \(code))."
        case .emptyDownload:
            return "Model download returned an empty file."
        }
    }
}

public final class ModelDownloader: NSObject, @unchecked Sendable {
    public static let modelURL = URL(
        string: "https://huggingface.co/allan-valin/phoneticxeus-onnx/resolve/main/model.int8.onnx"
    )!
    public static let vocabURL = URL(
        string: "https://huggingface.co/allan-valin/phoneticxeus-onnx/resolve/main/ipa_vocab.json"
    )!

    public static func downloadDefaultModel(
        onProgress: @escaping @Sendable (DownloadProgress) -> Void
    ) async throws -> ModelPaths {
        let destDir = ModelLocator.appSupportModelsDirectory
        let fm = FileManager.default
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)

        let vocabDest = destDir.appendingPathComponent("ipa_vocab.json")
        if !fm.fileExists(atPath: vocabDest.path) {
            try await downloadFile(from: vocabURL, to: vocabDest, onProgress: nil)
        }

        let modelDest = destDir.appendingPathComponent("model.int8.onnx")
        if !fm.fileExists(atPath: modelDest.path) {
            try await downloadFile(from: modelURL, to: modelDest, onProgress: onProgress)
        }

        return ModelPaths(modelURL: modelDest, vocabURL: vocabDest, name: ModelLocator.defaultModelDirName)
    }

    private static func downloadFile(
        from remoteURL: URL,
        to destinationURL: URL,
        onProgress: (@Sendable (DownloadProgress) -> Void)?
    ) async throws {
        let delegate = DownloadDelegate(destinationURL: destinationURL, onProgress: onProgress)
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            delegate.continuation = continuation
            let task = session.downloadTask(with: remoteURL)
            task.resume()
        }
    }
}

private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let destinationURL: URL
    let onProgress: (@Sendable (DownloadProgress) -> Void)?
    var continuation: CheckedContinuation<Void, Error>?
    private let lock = NSLock()

    init(destinationURL: URL, onProgress: (@Sendable (DownloadProgress) -> Void)?) {
        self.destinationURL = destinationURL
        self.onProgress = onProgress
    }

    private func resumeOnce(with result: Result<Void, Error>) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        guard let cont else { return }
        switch result {
        case .success: cont.resume()
        case .failure(let error): cont.resume(throwing: error)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard let onProgress else { return }
        let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : 582_000_000
        let fraction = min(1.0, max(0.0, Double(totalBytesWritten) / Double(expected)))
        onProgress(
            DownloadProgress(
                fraction: fraction,
                downloadedBytes: totalBytesWritten,
                totalBytes: expected
            )
        )
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            resumeOnce(with: .failure(ModelDownloaderError.httpError(http.statusCode)))
            return
        }

        let fm = FileManager.default
        do {
            let attrs = try fm.attributesOfItem(atPath: location.path)
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            guard size > 0 else {
                resumeOnce(with: .failure(ModelDownloaderError.emptyDownload))
                return
            }

            let tempDest = destinationURL.appendingPathExtension("part")
            try? fm.removeItem(at: tempDest)
            try fm.moveItem(at: location, to: tempDest)
            if fm.fileExists(atPath: destinationURL.path) {
                try fm.removeItem(at: destinationURL)
            }
            try fm.moveItem(at: tempDest, to: destinationURL)
            resumeOnce(with: .success(()))
        } catch {
            resumeOnce(with: .failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            resumeOnce(with: .failure(error))
        }
    }
}
