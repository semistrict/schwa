import Foundation

public struct ModelPaths: Sendable, Equatable {
    public let modelURL: URL
    public let vocabURL: URL
    public let name: String

    public init(modelURL: URL, vocabURL: URL, name: String) {
        self.modelURL = modelURL
        self.vocabURL = vocabURL
        self.name = name
    }
}

public enum ModelLocator {
    public static let defaultModelDirName = "phoneticxeus-onnx"

    public static var appSupportModelsDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("Schwa/Models/\(defaultModelDirName)", isDirectory: true)
    }

    public static func locate(explicitDirectory: URL? = nil) -> ModelPaths? {
        var candidates: [URL] = []

        if let explicitDirectory {
            candidates.append(explicitDirectory)
        }

        if let envDir = ProcessInfo.processInfo.environment["SCHWA_MODEL_DIR"], !envDir.isEmpty {
            candidates.append(URL(fileURLWithPath: (envDir as NSString).expandingTildeInPath, isDirectory: true))
        }

        // 1. Inside .app bundle Resources/Models/<name>
        if let resourceURL = Bundle.main.resourceURL {
            candidates.append(resourceURL.appendingPathComponent("Models/\(defaultModelDirName)", isDirectory: true))
            candidates.append(resourceURL.appendingPathComponent("Model", isDirectory: true))
        }

        // 2. Application Support
        candidates.append(appSupportModelsDirectory)

        // 3. Relative to current working directory
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        candidates.append(cwd.appendingPathComponent("Models/\(defaultModelDirName)", isDirectory: true))

        // 4. Relative to executable (e.g. .build/release/schwa-cli -> repo root)
        let exeDir = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        candidates.append(exeDir.appendingPathComponent("../../Models/\(defaultModelDirName)", isDirectory: true).standardizedFileURL)
        candidates.append(exeDir.appendingPathComponent("../Resources/Models/\(defaultModelDirName)", isDirectory: true).standardizedFileURL)

        // 5. Fallback to ~/src/schwa/Models
        let home = FileManager.default.homeDirectoryForCurrentUser
        candidates.append(home.appendingPathComponent("src/schwa/Models/\(defaultModelDirName)", isDirectory: true))

        let fm = FileManager.default
        for dir in candidates {
            let vocab = dir.appendingPathComponent("ipa_vocab.json")
            guard fm.fileExists(atPath: vocab.path) else { continue }
            for modelName in ["model.int8.onnx", "model.fp16.onnx", "model.onnx"] {
                let model = dir.appendingPathComponent(modelName)
                if fm.fileExists(atPath: model.path) {
                    return ModelPaths(modelURL: model, vocabURL: vocab, name: dir.lastPathComponent)
                }
            }
        }
        return nil
    }
}
