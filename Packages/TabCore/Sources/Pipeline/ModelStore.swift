import Foundation
import Separation

/// Locates the on-disk models. Search order: an explicit directory, `$GUITARTAB_MODELS_DIR`,
/// the app bundle's `Models` resource folder, then
/// `~/Library/Application Support/GuitarTabTranscriber/Models` (where scripts/download_models.sh puts them).
public struct ModelStore: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("GuitarTabTranscriber/Models", isDirectory: true)
    }

    public static func locate(explicit: URL? = nil, bundle: Bundle = .main) -> ModelStore {
        var candidates: [URL] = []
        if let explicit { candidates.append(explicit) }
        if let env = ProcessInfo.processInfo.environment["GUITARTAB_MODELS_DIR"], !env.isEmpty {
            candidates.append(URL(fileURLWithPath: env, isDirectory: true))
        }
        if let resources = bundle.resourceURL { candidates.append(resources.appendingPathComponent("Models", isDirectory: true)) }
        candidates.append(defaultDirectory)
        let found = candidates.first { ModelStore(directory: $0).status.basicPitch }
        return ModelStore(directory: found ?? explicit ?? defaultDirectory)
    }

    public var basicPitchDirectory: URL { directory.appendingPathComponent("basic-pitch", isDirectory: true) }
    public var cacheDirectory: URL {
        directory.deletingLastPathComponent().appendingPathComponent("Cache", isDirectory: true)
    }

    public struct Status: Equatable, Sendable {
        public var basicPitch: Bool
        public var demucs: Bool
    }

    public var status: Status {
        let fm = FileManager.default
        let bp = fm.fileExists(atPath: basicPitchDirectory.appendingPathComponent("nmp.mlmodelc").path)
            || fm.fileExists(atPath: basicPitchDirectory.appendingPathComponent("nmp.mlpackage").path)
        return Status(basicPitch: bp, demucs: DemucsGuitarSeparator.isInstalled(in: directory))
    }
}
