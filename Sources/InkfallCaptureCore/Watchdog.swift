import Foundation

package struct CaptureError: LocalizedError {
    package let message: String
    package init(_ message: String) { self.message = message }
    package var errorDescription: String? { message }
}

package final class Watchdog {
    private let process = Process()
    private let progress = Pipe()
    private var nextPulse = DispatchTime(uptimeNanoseconds: 0)
    private let exited = DispatchSemaphore(value: 0)
    package var running: Bool { process.isRunning }

    package init(target: pid_t) throws {
        let pipe = Pipe()
        let directory = Bundle.main.executableURL!.deletingLastPathComponent()
        process.executableURL = directory.appendingPathComponent("InkfallWatchdog")
        process.arguments = [String(getpid()), String(target)]
        process.standardInput = progress
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.environment = [:]
        process.terminationHandler = { [exited] _ in exited.signal() }
        let writer = progress.fileHandleForWriting.fileDescriptor
        guard fcntl(writer, F_SETNOSIGPIPE, 1) == 0, fcntl(writer, F_SETFL, O_NONBLOCK) == 0 else {
            throw CaptureError("watchdog progress pipe unavailable")
        }
        try process.run()
        let fd = pipe.fileHandleForReading.fileDescriptor
        defer { try? pipe.fileHandleForReading.close() }
        var event = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        var byte: UInt8 = 0
        guard poll(&event, 1, 2000) == 1, read(fd, &byte, 1) == 1, byte == 82,
            process.isRunning
        else {
            stop()
            throw CaptureError("independent stall watchdog did not arm")
        }
    }

    // Called by the debugger thread alone, outside the stopped interval.
    package func pulse() throws {
        let now = DispatchTime.now()
        if now < nextPulse { return }
        guard write(progress.fileHandleForWriting.fileDescriptor, ".", 1) == 1 else {
            throw CaptureError("lost watchdog progress pipe")
        }
        nextPulse = now + .milliseconds(200)
    }

    package func stop() {
        guard running else { return }
        process.terminate()
        if exited.wait(timeout: .now() + 1) == .timedOut, running {
            kill(process.processIdentifier, SIGKILL)
            _ = exited.wait(timeout: .now() + 1)
        }
    }
}
