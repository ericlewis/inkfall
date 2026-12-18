import Foundation
import InkfallCore
import Testing

struct VoiceTests {
    @Test func parseMultilingualVoiceNames() {
        let fixture = """
              Majed     ar_001    # مرحبا
            Bad News   en_US     # Hello! # More
            Eddy (English (UK)) en_GB  # Hello
            Eddy (English (US)) en_US  # Hello
            Eddy (English (UK)) en_GB  # Hello
            Léa-Marie (Premium)\tfr-CA\t# Bonjour
            小美 zh_Hant_TW # 你好
            missing locale # Hello
            en_US # missing name

            """
        check(
            LocalVoice.parse(fixture),
            against: [
                "Majed": "ar_001", "Bad News": "en_US", "Eddy (English (UK))": "en_GB",
                "Eddy (English (US))": "en_US", "Léa-Marie (Premium)": "fr-CA", "小美": "zh_Hant_TW",
            ])
    }

    @Test func installedVoicesMatchSystemListing() throws {
        // Compare the menu's choices to the system's silent voice listing.
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        process.arguments = ["-v", "?"]
        process.environment = [:]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        try process.run()
        let listing = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
        var expected: [String: String] = [:]
        for line in listing.split(whereSeparator: \.isNewline) {
            let fields = line.prefix { $0 != "#" }.trimmingCharacters(in: .whitespaces)
            guard let separator = fields.lastIndex(where: \.isWhitespace) else {
                Issue.record("Missing locale in voice listing")
                continue
            }
            let name = fields[..<separator].trimmingCharacters(in: .whitespaces)
            if expected[name] == nil { expected[name] = String(fields[fields.index(after: separator)...]) }
        }
        try #require(!expected.isEmpty)
        check(LocalVoice.installed(), against: expected)
    }

    private func check(_ voices: [LocalVoice], against expected: [String: String]) {
        #expect(Set(voices.map(\.id)) == Set(expected.keys) && voices.count == expected.count)
        for voice in voices {
            #expect(voice.name == voice.id && expected[voice.name] == voice.locale)
        }
    }
}
