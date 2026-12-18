import Darwin

@main
enum InkfallWatchdog {
    static func main() {
        let args = CommandLine.arguments
        guard args.count == 3, let tap = pid_t(args[1]), tap == getppid(),
            let target = pid_t(args[2])
        else { exit(2) }
        let watch = StallWatch(tap: tap, target: target)
        guard fcntl(STDIN_FILENO, F_SETFL, O_NONBLOCK) == 0 else { exit(2) }
        var buffer = [UInt8](repeating: 0, count: 256)
        exit(
            watch.run(
                tripSignal: SIGUSR1,
                progress: {
                    read(STDIN_FILENO, &buffer, buffer.count) > 0
                }
            ) {
                let sent = write(STDOUT_FILENO, "R", 1)
                close(STDOUT_FILENO)
                return sent == 1
            })
    }
}
