import Darwin
import Dispatch

// A PID plus its microsecond start time prevents
// acting on a process that reused the original PID.
private struct Snapshot {
    let startSeconds: UInt64
    let startMicros: UInt64
    let stopped: Bool

    init?(_ pid: pid_t) {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
            info.pbi_status != SZOMB
        else { return nil }
        startSeconds = info.pbi_start_tvsec
        startMicros = info.pbi_start_tvusec
        stopped = info.pbi_status == SSTOP
    }

    func current(_ pid: pid_t) -> Snapshot? {
        guard let value = Snapshot(pid), value.startSeconds == startSeconds,
            value.startMicros == startMicros
        else { return nil }
        return value
    }
}

struct StallWatch {
    let tap: pid_t
    let target: pid_t

    func run(
        threshold: Double = 5, tripSignal: Int32 = SIGTERM,
        progress: () -> Bool = { false }, ready: () -> Bool
    ) -> Int32 {
        guard tap > 1, target > 1, tap != target, tap != getpid(), target != getpid(),
            let monitor = Snapshot(tap), let app = Snapshot(target), ready()
        else { return 2 }
        var stoppedSince: DispatchTime?
        var lastProgress: DispatchTime?
        var tripped = false
        // Mach exception stops can leave BSD p_stat looking normal. Once
        // armed, require the debugger itself to keep making progress too.
        func stalled(_ state: Snapshot) -> Bool {
            let now = DispatchTime.now()
            if progress() { lastProgress = now }
            if state.stopped { stoppedSince = stoppedSince ?? now } else { stoppedSince = nil }
            if let start = stoppedSince, now >= start + threshold { return true }
            if let pulse = lastProgress, now >= pulse + threshold { return true }
            return false
        }
        while monitor.current(tap) != nil, let current = app.current(target) {
            if stalled(current) {
                guard monitor.current(tap) != nil, let state = app.current(target) else { return 1 }
                guard stalled(state) else { continue }
                guard kill(tap, tripSignal) == 0 else { return 1 }
                tripped = true
                let deadline = DispatchTime.now() + 1
                while DispatchTime.now() < deadline {
                    guard monitor.current(tap) != nil, let state = app.current(target) else { return 1 }
                    if !stalled(state) { break }
                    usleep(100_000)
                }
                if let state = app.current(target), stalled(state), monitor.current(tap) != nil {
                    kill(tap, SIGKILL)
                    return 1
                }
            }
            usleep(100_000)
        }
        return tripped ? 1 : 0
    }
}
