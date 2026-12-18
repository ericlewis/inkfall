// All processes observed or signaled here are children of this test executable.
// Keep them unreaped until the watch and all scheduled signals are finished.
// This prevents macOS from recycling a fixture PID while it's still in use.
import Foundation

private struct TestFailure: Error {
    let line: UInt
}

private func check(_ condition: Bool, line: UInt = #line) throws {
    if !condition { throw TestFailure(line: line) }
}

private enum ChildMode: String {
    case idle, ignore, recover

    func run() -> Never {
        alarm(8)
        var mask: sigset_t = 0
        if self == .ignore { signal(SIGTERM, SIG_IGN) }
        if self == .recover {
            sigaddset(&mask, SIGTERM)
            sigprocmask(SIG_BLOCK, &mask, nil)
        }
        guard write(STDOUT_FILENO, "R", 1) == 1 else { exit(2) }
        if self == .recover {
            var received: Int32 = 0
            guard sigwait(&mask, &received) == 0, received == SIGTERM,
                  write(STDOUT_FILENO, "T", 1) == 1 else { exit(2) }
            // Keep draining for longer than the one-second escalation grace.
            sleep(1)
            usleep(500_000)
            exit(0)
        }
        while true { pause() }
    }
}

private final class Child {
    let pid: pid_t
    private let pipe = Pipe()

    init(_ mode: ChildMode = .idle) throws {
        let path = Bundle.main.executableURL!.path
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
            try check(receive(82)) // R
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
        send(SIGKILL) // Also clean up a stopped target on test failure.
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

private enum Scenario: CaseIterable {
    case running, brief, stalled, escalation, recovery

    func test() throws {
        let target = try Child()
        defer { target.cleanup() }
        let tap = try Child(self == .escalation ? .ignore : self == .recovery ? .recover : .idle)
        let watch = StallWatch(tap: tap.pid, target: target.pid)
        let actions = DispatchGroup()
        var ready = false
        let start = DispatchTime.now()
        let result = watch.run(threshold: 0.4) {
            ready = true
            if self != .running && !target.send(SIGSTOP) { return false }
            switch self {
            case .running, .brief:
                actions.enter()
                DispatchQueue.global().async {
                    defer { actions.leave() }
                    if self == .brief {
                        usleep(200_000)
                        target.send(SIGCONT)
                    }
                    usleep(700_000)
                    tap.send(SIGUSR1) // distinguish normal test shutdown from watchdog SIGTERM
                }
            case .recovery:
                actions.enter()
                DispatchQueue.global().async {
                    defer { actions.leave() }
                    if tap.receive(84) { target.send(SIGCONT) } // T, sent only after SIGTERM
                }
            case .stalled, .escalation: break
            }
            return true
        }
        actions.wait()
        let status = tap.reap()
        try check(ready && target.alive)
        switch self {
        case .running, .brief:
            try check(result == 0 && status == SIGUSR1 && target.state != SSTOP)
        case .stalled:
            try check(result == 1 && status == SIGTERM && target.state == SSTOP)
            try check(DispatchTime.now() >= start + 0.4)
        case .escalation:
            try check(result == 1 && status == SIGKILL && target.state == SSTOP)
            try check(DispatchTime.now() >= start + 1.4)
        case .recovery:
            try check(result == 1 && status == 0 && target.state != SSTOP)
            try check(DispatchTime.now() >= start + 1.9)
        }
    }
}

private func checkReadiness() throws {
    let target = try Child()
    defer { target.cleanup() }
    let tap = try Child()
    defer { tap.cleanup() }
    let watch = StallWatch(tap: tap.pid, target: target.pid)
    var attempts = 0
    let refused = watch.run { attempts += 1; return false }
    try check(refused == 2 && attempts == 1)
    try check(target.send(SIGTERM))
    for _ in 0..<100 where target.alive { usleep(10_000) }
    try check(!target.alive)
    let unavailable = watch.run { attempts += 1; return false }
    try check(unavailable == 2 && attempts == 1 && tap.alive)
}

@main
struct WatchdogTests {
    static func main() throws {
        if let arg = CommandLine.arguments.dropFirst().first {
            guard let mode = ChildMode(rawValue: arg) else { exit(2) }
            mode.run()
        }
        signal(SIGCHLD, SIG_DFL)
        try checkReadiness()
        for scenario in Scenario.allCases { try scenario.test() }
        print("Watchdog tests passed")
    }
}
