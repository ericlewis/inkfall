// All processes observed or signaled here are children of this test executable.
// Keep them unreaped until the watch and all scheduled signals are finished.
// This prevents macOS from recycling a fixture PID while it's still in use.
import Foundation
import TestSupport
import Testing

@testable import InkfallWatchdog

private struct WatchdogTestFailure: Error {
    let line: UInt
}

private func check(_ condition: Bool, line: UInt = #line) throws {
    if !condition { throw WatchdogTestFailure(line: line) }
}

private enum ChildMode: String {
    case idle, ignore, recover
}

private final class Child: @unchecked Sendable {
    let pid: pid_t
    private let pipe = Pipe()

    init(_ mode: ChildMode = .idle) throws {
        let path = TestProducts.executable("TestHelper").path
        var args = [strdup(path), strdup(mode.rawValue), nil]
        defer { for arg in args { free(arg) } }
        var actions: posix_spawn_file_actions_t?
        try check(posix_spawn_file_actions_init(&actions) == 0)
        defer { posix_spawn_file_actions_destroy(&actions) }
        let output = pipe.fileHandleForWriting
        try check(posix_spawn_file_actions_adddup2(&actions, output.fileDescriptor, STDOUT_FILENO) == 0)
        var child: pid_t = 0
        var env: [UnsafeMutablePointer<CChar>?] = [nil]
        try check(posix_spawn(&child, path, &actions, nil, &args, &env) == 0 && child > 1)
        pid = child
        do {
            try output.close()
            try check(receive(82))  // R
        } catch {
            cleanup()
            throw error
        }
    }

    func receive(_ expected: UInt8) -> Bool {
        let fd = pipe.fileHandleForReading.fileDescriptor
        var event = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        var byte: UInt8 = 0
        return poll(&event, 1, 2000) == 1 && read(fd, &byte, 1) == 1 && byte == expected
    }

    var state: UInt32 {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size ? info.pbi_status : 0
    }
    var alive: Bool {
        let value = state
        return value != 0 && value != SZOMB
    }

    @discardableResult
    func send(_ signal: Int32) -> Bool { kill(pid, signal) == 0 }

    func cleanup() {
        send(SIGKILL)  // Also clean up a stopped target on test failure.
        _ = reap()
    }

    func reap() -> Int32 {
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 {
            if errno != EINTR { return -1 }
        }
        return status
    }
}

private enum Scenario: CaseIterable, Sendable {
    case running, brief, stalled, escalation, recovery
}

@Suite("Watchdog", .serialized)
struct WatchdogTests {
    @Test func readiness() throws {
        signal(SIGCHLD, SIG_DFL)
        let target = try Child()
        defer { target.cleanup() }
        let tap = try Child()
        defer { tap.cleanup() }
        let watch = StallWatch(tap: tap.pid, target: target.pid)
        var attempts = 0
        let refused = watch.run {
            attempts += 1
            return false
        }
        #expect(refused == 2 && attempts == 1)
        #expect(target.send(SIGTERM))
        for _ in 0..<100 where target.alive { usleep(10_000) }
        #expect(!target.alive)
        let unavailable = watch.run {
            attempts += 1
            return false
        }
        #expect(unavailable == 2 && attempts == 1 && tap.alive)
    }

    @Test(arguments: Scenario.allCases)
    private func scenario(_ scenario: Scenario) throws {
        signal(SIGCHLD, SIG_DFL)
        let target = try Child()
        defer { target.cleanup() }
        let tap = try Child(scenario == .escalation ? .ignore : scenario == .recovery ? .recover : .idle)
        let watch = StallWatch(tap: tap.pid, target: target.pid)
        let actions = DispatchGroup()
        var ready = false
        let start = DispatchTime.now()
        let result = watch.run(threshold: 0.4) {
            ready = true
            if scenario != .running && !target.send(SIGSTOP) { return false }
            switch scenario {
            case .running, .brief:
                actions.enter()
                DispatchQueue.global().async {
                    defer { actions.leave() }
                    if scenario == .brief {
                        usleep(200_000)
                        target.send(SIGCONT)
                    }
                    usleep(700_000)
                    tap.send(SIGUSR1)  // distinguish normal test shutdown from watchdog SIGTERM
                }
            case .recovery:
                actions.enter()
                DispatchQueue.global().async {
                    defer { actions.leave() }
                    if tap.receive(84) { target.send(SIGCONT) }  // T, sent only after SIGTERM
                }
            case .stalled, .escalation: break
            }
            return true
        }
        actions.wait()
        let status = tap.reap()
        #expect(ready && target.alive)
        switch scenario {
        case .running, .brief:
            #expect(result == 0 && status == SIGUSR1 && target.state != SSTOP)
        case .stalled:
            #expect(result == 1 && status == SIGTERM && target.state == SSTOP)
            #expect(DispatchTime.now() >= start + 0.4)
        case .escalation:
            #expect(result == 1 && status == SIGKILL && target.state == SSTOP)
            #expect(DispatchTime.now() >= start + 1.4)
        case .recovery:
            #expect(result == 1 && status == 0 && target.state != SSTOP)
            #expect(DispatchTime.now() >= start + 1.9)
        }
    }
}
