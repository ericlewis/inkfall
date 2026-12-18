import Foundation

struct CaptureOptions {
    var diagnose = false
    var schema = false
    var trace = false
    var study = false
    var early = false
    var marker: String?
    var voiceControl: Int32?
}

// Three independent queues keep JSON work and both pipes off LLDB's thread.
// Admission never waits for the consumer. A failed stream is terminal.
private final class Lane {
    let queue: DispatchQueue
    let slots: DispatchSemaphore
    let work = DispatchGroup()

    init(_ name: String, limit: Int) {
        queue = DispatchQueue(label: "inkfall." + name)
        slots = DispatchSemaphore(value: limit)
    }

    func submit(_ body: @escaping () -> Void) -> Bool {
        guard slots.wait(timeout: .now()) == .success else { return false }
        queue.async(group: work) {
            defer { self.slots.signal() }
            body()
        }
        return true
    }

    func drain(seconds: Int) -> Bool {
        work.wait(timeout: .now() + .seconds(seconds)) == .success
    }
}

final class Pipeline {
    private let lock = NSLock()
    private var failure: CaptureError?
    private var stopping = false
    private let decode: Lane
    private let output = Lane("responses", limit: 64)
    private let diagnostics = Lane("diagnostics", limit: EventProcessor.traceLimit + 1)
    private let stdout: (Data) throws -> Void
    private let stderr: (Data) throws -> Void
    private var dropped = 0
    private var processor: EventProcessor!
    let voiceControl: Int32?
    #if CAPTURE_TESTS
    var beforeDecode: (() -> Void)?
    #endif

    init(options: CaptureOptions, limit: Int = 64,
         stdout: @escaping (Data) throws -> Void = { try FileHandle.standardOutput.write(contentsOf: $0) },
         stderr: @escaping (Data) throws -> Void = { try FileHandle.standardError.write(contentsOf: $0) }) {
        self.stdout = stdout
        self.stderr = stderr
        voiceControl = options.voiceControl
        decode = Lane("decode", limit: limit)
        processor = EventProcessor(diagnose: options.diagnose, schema: options.schema,
                                   marker: options.marker, trace: options.trace, study: options.study, early: options.early,
                                   emit: { [weak self] in self?.emit($0, delta: $1) },
                                   log: { [weak self] in self?.log($0) })
    }

    var shouldStop: Bool { lock.withLock { stopping || failure != nil } }
    func cancel() { lock.withLock { stopping = true } }
    func checkDeadline() throws { try processor.checkDeadline() }

    func fail(_ message: String) {
        lock.withLock {
            if failure == nil { failure = CaptureError(message) }
        }
    }

    // nil represents a failed register or memory read, ordered with any
    // other packets captured during the same stop.
    func submit(_ bytes: Data?, at nanos: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        let accepted = decode.submit {
            #if CAPTURE_TESTS
            self.beforeDecode?()
            #endif
            guard self.lock.withLock({ self.failure == nil }) else { return }
            guard let bytes else { return self.fail("runtime event validation failed: unreadable event") }
            do {
                try autoreleasepool { try self.processor.process(bytes, at: nanos) }
            } catch let error as EventFailure {
                self.fail("runtime event validation failed: \(error.localizedDescription)")
            } catch {
                self.fail("invalid event")
            }
        }
        if !accepted { fail("capture queue overflowed") }
    }

    // Use the same FIFO as replies so a new request invalidates an older
    // playback before a late stop can reach it. Optional hints can be lost
    // under backpressure without making request-based interruption fail.
    func submitVoiceStop(_ token: UInt64, at nanos: UInt64) {
        guard voiceControl != nil else { return }
        _ = decode.submit {
            guard !self.shouldStop, self.processor.verified else { return }
            let line = #"{"type":"voice_stop","playback":\#(token),"time":\#(nanos)}"# + "\n"
            _ = self.output.submit { try? self.stdout(Data(line.utf8)) }
        }
    }

    private func emit(_ data: Data, delta: Bool) {
        let accepted = output.submit {
            do { try self.stdout(data + [10]) }
            catch { self.fail("output pipe closed") }
        }
        if !accepted {
            if delta { dropped += 1 }
            else { fail("lost a finalized response or request event") }
        }
    }

    func log(_ line: String) {
        let accepted = diagnostics.submit {
            do { try self.stderr(Data((line + "\n").utf8)) }
            catch { self.fail("diagnostic pipe closed") }
        }
        if !accepted { fail("diagnostic queue overflowed") }
    }

    func finish() throws {
        if !decode.drain(seconds: 2) { fail("capture worker failed to drain") }
        else {
            if lock.withLock({ failure == nil }) { processor.finish() }
            if dropped > 0 { log("inkfall: dropped \(dropped) output events") }
            if processor.traceTruncated { fail("trace reached its \(EventProcessor.traceLimit)-entry limit") }
        }
        if !output.drain(seconds: 1) { fail("output stalled") }
        if !diagnostics.drain(seconds: 1) { fail("diagnostics stalled") }
        if let error = lock.withLock({ failure }) { throw error }
    }
}

struct PauseMetrics {
    private(set) var count = 0
    private var longest: UInt64 = 0
    private var histogram = [Int](repeating: 0, count: 2002)

    mutating func record(_ nanos: UInt64) {
        count += 1
        longest = max(longest, nanos)
        histogram[min(Int((nanos + 999_999) / 1_000_000), 2001)] += 1
    }

    var report: String {
        var remaining = (count * 95 + 99) / 100
        let bucket = histogram.firstIndex { remaining -= $0; return remaining <= 0 } ?? 2001
        let maxMS = Double(longest) / 1e6
        let bound = bucket > 2000 ? maxMS : Double(bucket)
        return String(format: "inkfall: breakpoint handling to resume count=%d max_ms=%.3f p95_upper_ms=%.3f",
                      count, maxMS, bound)
    }
}
