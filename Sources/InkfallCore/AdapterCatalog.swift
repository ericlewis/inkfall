import CryptoKit
import Darwin
import Foundation

// Data only. A manifest cannot specify executable paths, environment variables,
// credentials or command lines. A drop-in has one conventional entry point.
package struct AdapterManifest: Codable, Equatable {
    package struct Option: Codable, Equatable, Identifiable {
        package let id: String
        package let name: String
        package let choices: [SpeechEngine.Choice]
    }
    struct Rate: Codable, Equatable {
        let min: Double
        let max: Double
    }

    let version: Int
    let id: String
    let name: String
    let models: [SpeechEngine.Choice]?
    package var voices: [SpeechEngine.Choice]?
    let speed: Rate?
    let features: [String]?
    let options: [Option]?

    static func validID(_ value: String) -> Bool {
        value.range(of: #"^[a-z][a-z0-9-]{0,47}\z"#, options: .regularExpression) != nil
    }

    private func validLabel(_ label: String) -> Bool {
        !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && label.count <= 64
            && label.rangeOfCharacter(from: .controlCharacters) == nil
    }

    private func validChoices(_ choices: [SpeechEngine.Choice]) -> Bool {
        choices.count <= 512 && Set(choices.map(\.id)).count == choices.count
            && choices.allSatisfy {
                $0.id.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,95}\z"#, options: .regularExpression) != nil
                    && validLabel($0.name)
            }
    }

    func engine(at directory: URL, revision: String) -> SpeechEngine? {
        let settings = options ?? []
        let flags = features ?? []
        guard version == 1, id == directory.lastPathComponent, Self.validID(id), validLabel(name),
            validChoices(models ?? []), validChoices(voices ?? []),
            flags.allSatisfy({ ["stream", "barge-in", "dry-run"].contains($0) }),
            settings.count <= 8, Set(settings.map(\.id)).count == settings.count,
            settings.allSatisfy({
                Self.validID($0.id) && validLabel($0.name) && !$0.choices.isEmpty && validChoices($0.choices)
            })
        else { return nil }
        if let speed {
            guard speed.min >= 0.1, speed.min <= 1, speed.max >= 1, speed.max <= 5,
                speed.min < speed.max, (speed.min * 10).rounded() == speed.min * 10,
                (speed.max * 10).rounded() == speed.max * 10
            else { return nil }
        }
        return SpeechEngine(
            id: id, name: name, helper: "speak", models: models ?? [], voices: voices ?? [],
            speedRange: speed.map { $0.min...$0.max }, supportsChunks: flags.contains("stream"),
            supportsBargeIn: flags.contains("barge-in"), supportsDryRun: flags.contains("dry-run"),
            options: settings, directory: directory, revision: revision)
    }
}

package enum AdapterCatalog {
    package static var root: URL {
        if let path = ProcessInfo.processInfo.environment["INKFALL_ADAPTER_DIR"], path.hasPrefix("/") {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Inkfall/Adapters", isDirectory: true)
    }

    private static func isKind(_ path: URL, _ kind: FileAttributeType) -> Bool {
        // attributesOfItem uses lstat. Don't follow a symlink to another program.
        let attributes = try? FileManager.default.attributesOfItem(atPath: path.path)
        return attributes?[.type] as? FileAttributeType == kind
    }

    // Identify the selected installation without reading or executing the player.
    // This detects replacement and in-place edits. It is not a code signature.
    private static func revision(directory: URL, manifest: Data, executable: stat) -> String {
        let path = directory.resolvingSymlinksInPath().path
        let changed = executable.st_ctimespec
        let identity =
            "\(executable.st_dev):\(executable.st_ino):\(executable.st_size):\(changed.tv_sec):\(changed.tv_nsec)"
        var digest = SHA256()
        digest.update(data: Data("\(path)\0\(identity)\0".utf8))
        digest.update(data: manifest)
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    package static func installed(_ id: String, in root: URL = root) -> SpeechEngine? {
        guard AdapterManifest.validID(id), id != "none",
            !SpeechEngine.builtIns.contains(where: { $0.id == id }),
            isKind(root, .typeDirectory)
        else { return nil }
        let directory = root.appendingPathComponent(id, isDirectory: true)
        let manifest = directory.appendingPathComponent("adapter.json")
        let helper = directory.appendingPathComponent("speak")
        var executable = stat()
        guard isKind(directory, .typeDirectory), isKind(manifest, .typeRegular),
            lstat(helper.path, &executable) == 0, executable.st_mode & S_IFMT == S_IFREG,
            FileManager.default.isExecutableFile(atPath: helper.path),
            let bytes = (try? manifest.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
            bytes <= 128 * 1024, let data = try? Data(contentsOf: manifest), data.count <= 128 * 1024,
            let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            Set(fields.keys).isSubset(of: ["version", "id", "name", "models", "voices", "options", "speed", "features"]
            ),
            let record = try? JSONDecoder().decode(AdapterManifest.self, from: data),
            record.id == id
        else { return nil }
        return record.engine(
            at: directory, revision: revision(directory: directory, manifest: data, executable: executable))
    }

    package static func discover(in root: URL = root, report: (String) -> Void = { _ in }) -> [SpeechEngine] {
        guard isKind(root, .typeDirectory),
            let names = try? FileManager.default.contentsOfDirectory(atPath: root.path)
        else { return [] }
        return names.sorted().compactMap { name in
            guard !name.hasPrefix(".") else { return nil }
            let engine = installed(name, in: root)
            if engine == nil { report(AdapterManifest.validID(name) ? name : "(invalid folder name)") }
            return engine
        }
    }
}
