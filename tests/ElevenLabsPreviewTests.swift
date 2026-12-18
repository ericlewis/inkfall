import Foundation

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

@main @MainActor
struct ElevenLabsPreviewTests {
    static func voice(_ id: String) -> ElevenLabsVoice {
        let url = URL(string: "https://storage.googleapis.com/eleven-public-prod/test/" + id)
        return ElevenLabsVoice(id: id, name: id, category: nil, labels: [:],
                               previewURL: id == "silent" ? nil : url)
    }

    static func waitFor(_ condition: () async -> Bool, line: Int = #line) async {
        for _ in 0..<200 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        fatalError("Timed out at line \(line)")
    }

    static func main() async {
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
        precondition(preview.state == .idle)
        preview.toggle(voice("pending"))
        precondition(preview.state == .loading("pending"))
        await waitFor { await samples.waiting != nil }
        preview.toggle(voice("first"))
        await waitFor { preview.state == .playing("first") }
        await samples.release()
        preview.toggle(voice("second"))
        await waitFor { preview.state == .playing("second") }
        precondition(played == ["first", "second"] && stopped == ["first"])
        finishes[0](true)
        precondition(preview.activeID == "second")
        preview.toggle(voice("second"))
        precondition(stopped == ["first", "second"] && preview.state == .idle)

        preview.toggle(voice("missing"))
        await waitFor { preview.state == .failed("missing") }
        preview.toggle(voice("corrupt"))
        await waitFor { preview.state == .failed("corrupt") }
        preview.toggle(voice("third"))
        await waitFor { preview.state == .playing("third") }
        finishes[2](false)
        precondition(preview.state == .failed("third"))
        preview.toggle(voice("third"))
        await waitFor { preview.state == .playing("third") }
        finishes[3](true)
        precondition(preview.state == .idle)

        preview.toggle(voice("pending"))
        await waitFor { await samples.waiting != nil }
        preview.toggle(voice("pending"))
        await samples.release()
        preview.toggle(voice("last"))
        await waitFor { preview.state == .playing("last") }
        preview.stop()
        finishes[4](false)
        let fetched = await samples.fetched
        precondition(!fetched.contains("silent"))
        precondition(played == ["first", "second", "third", "third", "last"])
        precondition(stopped == ["first", "second", "last"] && preview.state == .idle)

        // The reply service takes priority, even if a completed download
        // arrives after speech has already ended.
        preview.toggle(voice("pending"))
        await waitFor { await samples.waiting != nil }
        preview.setReplyPlaying(true)
        precondition(preview.state == .idle)
        preview.toggle(voice("blocked"))
        precondition(preview.state == .idle)
        preview.setReplyPlaying(false)
        await samples.release()
        preview.toggle(voice("next"))
        await waitFor { preview.state == .playing("next") }
        preview.setReplyPlaying(true)
        finishes.last?(true)
        let allRequests = await samples.fetched
        precondition(!allRequests.contains("blocked") && !played.contains("pending"))
        precondition(stopped.last == "next" && preview.state == .idle)
        print("ElevenLabs preview playback tests passed")
    }
}
