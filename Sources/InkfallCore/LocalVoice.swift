import Foundation

package struct LocalVoice: Identifiable, Hashable, Sendable {
    package let name: String
    package let locale: String
    package var id: String { name }

    package init(name: String, locale: String) {
        self.name = name
        self.locale = locale
    }

    package static func installed() -> [LocalVoice] {
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-v", "?"]
        say.environment = [:]
        say.standardInput = FileHandle.nullDevice
        say.standardError = FileHandle.nullDevice
        let output = Pipe()
        say.standardOutput = output
        let exited = DispatchSemaphore(value: 0)
        say.terminationHandler = { _ in exited.signal() }
        do {
            try say.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            exited.wait()
            guard say.terminationStatus == 0 else { return [] }
            return parse(String(decoding: data, as: UTF8.self))
        } catch {
            return []
        }
    }

    package static func parse(_ listing: String) -> [LocalVoice] {
        // The locale before the sample marks the end of the full name accepted by say -v.
        let row = #/^\s*([^#]*?\S)\s+([a-zA-Z]{2,3}(?:[_-][a-zA-Z0-9]{2,8})+)\s*#/#
        var names = Set<String>()
        var voices = [LocalVoice]()
        for line in listing.split(whereSeparator: \.isNewline) {
            guard let match = line.firstMatch(of: row) else { continue }
            let name = String(match.1)
            guard names.insert(name).inserted else { continue }
            voices.append(LocalVoice(name: name, locale: String(match.2)))
        }
        return voices.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
