import Foundation
@testable import InkfallMenuKit
import Testing

// No real API requests or audio output. A suspended download and saved
// completions exercise out-of-order results from the previous preview.
private actor Samples {
    var waiting: CheckedContinuation<Data, Never>?
    var fetched = [String]()

    func fetch(_ url: URL) async throws -> Data {
        let id = url.lastPathComponent
        fetched.append(id)
        if id == "pending" { return await withCheckedContinuation { waiting = $0 } }
        if id == "missing" { throw URLError(.resourceUnavailable) }
        return Data(id.utf8)
    }

    func release() {
        waiting?.resume(returning: Data("pending".utf8))
        waiting = nil
    }
}

@Suite("ElevenLabs Preview")
struct ElevenLabsPreviewTests {
    private func voice(_ id: String) -> ElevenLabsVoice {
        let url = URL(string: "https://storage.googleapis.com/eleven-public-prod/test/" + id)
        return ElevenLabsVoice(id: id, name: id, category: nil, labels: [:],
                               previewURL: id == "silent" ? nil : url)
    }

    @MainActor
    private func waitFor(_ condition: () async -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
        for _ in 0..<200 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("Timed out waiting for condition", sourceLocation: sourceLocation)
    }

    @Test @MainActor func playback() async {
        let samples = Samples()
        var played = [String]()
        var stopped = [String]()
        var finishes: [(Bool) -> Void] = []
        let preview = ElevenLabsPreview(fetch: { try await samples.fetch($0) }) { data, finish in
            let id = String(decoding: data, as: UTF8.self)
            if id == "corrupt" { throw CocoaError(.fileReadCorruptFile) }
            played.append(id)
            finishes.append(finish)
            return { stopped.append(id) }
        }
        preview.toggle(voice("silent"))
        #expect(preview.state == .idle)
        preview.toggle(voice("pending"))
        #expect(preview.state == .loading("pending"))
        await waitFor { await samples.waiting != nil }
        preview.toggle(voice("first"))
        await waitFor { preview.state == .playing("first") }
        await samples.release()
        preview.toggle(voice("second"))
        await waitFor { preview.state == .playing("second") }
        #expect(played == ["first", "second"] && stopped == ["first"])
        finishes[0](true)
        #expect(preview.activeID == "second")
        preview.toggle(voice("second"))
        #expect(stopped == ["first", "second"] && preview.state == .idle)

        preview.toggle(voice("missing"))
        await waitFor { preview.state == .failed("missing") }
        preview.toggle(voice("corrupt"))
        await waitFor { preview.state == .failed("corrupt") }
        preview.toggle(voice("third"))
        await waitFor { preview.state == .playing("third") }
        finishes[2](false)
        #expect(preview.state == .failed("third"))
        preview.toggle(voice("third"))
        await waitFor { preview.state == .playing("third") }
        finishes[3](true)
        #expect(preview.state == .idle)

        preview.toggle(voice("pending"))
        await waitFor { await samples.waiting != nil }
        preview.toggle(voice("pending"))
        await samples.release()
        preview.toggle(voice("last"))
        await waitFor { preview.state == .playing("last") }
        preview.stop()
        finishes[4](false)
        let fetched = await samples.fetched
        #expect(!fetched.contains("silent"))
        #expect(played == ["first", "second", "third", "third", "last"])
        #expect(stopped == ["first", "second", "last"] && preview.state == .idle)

        // The reply service takes priority, even if a completed download
        // arrives after speech has already ended.
        preview.toggle(voice("pending"))
        await waitFor { await samples.waiting != nil }
        preview.setReplyPlaying(true)
        #expect(preview.state == .idle)
        preview.toggle(voice("blocked"))
        #expect(preview.state == .idle)
        preview.setReplyPlaying(false)
        await samples.release()
        preview.toggle(voice("next"))
        await waitFor { preview.state == .playing("next") }
        preview.setReplyPlaying(true)
        finishes.last?(true)
        let allRequests = await samples.fetched
        #expect(!allRequests.contains("blocked") && !played.contains("pending"))
        #expect(stopped.last == "next" && preview.state == .idle)
    }
}
