import InkfallCore
import Testing

struct SelectionTests {
    @Test func defaultVoiceNeedsNoArguments() {
        #expect(SpeechEngine.say.select() == .systemVoice)
        #expect(SpeechSelection.systemVoice.arguments.isEmpty)
    }

    @Test func elevenLabsRequiresAnIDExceptInDryRun() {
        #expect(SpeechEngine.elevenLabs.select() == nil)
        #expect(SpeechEngine.elevenLabs.select(dryRun: true)?.arguments == [])
        #expect(SpeechEngine.elevenLabs.select(voice: "voice_1")?.arguments == ["--voice", "voice_1"])
    }

    @Test(arguments: ["-flag", "two words", "bad\nid", String(repeating: "x", count: 129)])
    func rejectInvalidVoiceIDs(_ id: String) {
        #expect(SpeechEngine.elevenLabs.select(voice: id, dryRun: true) == nil)
    }

    @Test func vocaPassesOnlySupportedOptions() {
        let engine = SpeechEngine.voca
        #expect(engine.select()?.arguments == ["--model", "tiny", "--voice", "a000"])
        #expect(
            engine.select(model: "micro", voice: "sm3", speed: 1.1)?.arguments == [
                "--model", "micro", "--voice", "sm3", "--speed", "1.1",
            ])
        #expect(engine.select(voice: "unknown") == nil)
        #expect(engine.select(speed: 1.6) == nil)
    }
}
