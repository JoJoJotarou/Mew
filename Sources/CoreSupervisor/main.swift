import Darwin

// core-supervisor <executable> <argument>...
//
// Runs one child and ties it to the process that started this one: when that parent exits
// (even by SIGKILL) or this process gets SIGTERM or SIGINT, the child gets SIGTERM, and
// SIGKILL if it still runs 1.5 s later. This process ignores TERM and INT itself until the
// child is gone, then exits with the child's status (128 + signal for a signalled child).
// It ignores SIGPIPE too: its stderr is the app's log pipe, which loses its reader when the
// app dies, and a message written then must not kill it before it kills the child.
// A parent already gone before the watch is set up means nobody owns the child, so it
// exits at once without starting it. Messages go to stderr, which the app logs.

let usage: Int32 = 64
let failure: Int32 = 1
let killDelay = 1.5

func say(_ message: String) {
    fputs("core-supervisor: \(message)\n", stderr)
}

func monotonicSeconds() -> Double {
    Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000
}

func event(_ ident: Int32, filter: Int32, flags: Int32, fflags: UInt32 = 0) -> kevent {
    kevent(
        ident: UInt(ident), filter: Int16(filter), flags: UInt16(flags), fflags: fflags, data: 0, udata: nil)
}

/// Watches the parent and the stop signals; nil when the parent is already gone.
func watch(parent: pid_t) -> Int32? {
    guard parent > 1 else {
        say("the process that started this one is gone; not starting the child")
        return nil
    }
    let queue = kqueue()
    guard queue >= 0 else {
        say("kqueue failed: errno \(errno)")
        return nil
    }
    guard fcntl(queue, F_SETFD, FD_CLOEXEC) == 0 else {
        say("cannot mark kqueue close-on-exec: errno \(errno)")
        close(queue)
        return nil
    }
    let changes = [
        event(parent, filter: EVFILT_PROC, flags: EV_ADD | EV_ONESHOT, fflags: UInt32(NOTE_EXIT)),
        event(SIGTERM, filter: EVFILT_SIGNAL, flags: EV_ADD),
        event(SIGINT, filter: EVFILT_SIGNAL, flags: EV_ADD),
    ]
    guard kevent(queue, changes, Int32(changes.count), nil, 0, nil) == 0 else {
        // ESRCH: the parent exited before the watch was set.
        say("cannot watch parent \(parent): errno \(errno)")
        close(queue)
        return nil
    }
    return queue
}

/// Starts the child with TERM, INT and PIPE back at their defaults, which an ignored signal
/// would otherwise stay across exec.
func spawn(_ arguments: ArraySlice<String>) -> pid_t? {
    var attributes: posix_spawnattr_t?
    guard posix_spawnattr_init(&attributes) == 0 else { return nil }
    defer { posix_spawnattr_destroy(&attributes) }
    var defaults = sigset_t()
    sigemptyset(&defaults)
    sigaddset(&defaults, SIGTERM)
    sigaddset(&defaults, SIGINT)
    sigaddset(&defaults, SIGPIPE)
    guard posix_spawnattr_setsigdefault(&attributes, &defaults) == 0,
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGDEF)) == 0
    else { return nil }

    var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) }
    argv.append(nil)
    defer {
        for argument in argv { free(argument) }
    }
    var child: pid_t = 0
    let result = posix_spawn(&child, argv[0], nil, &attributes, argv, environ)
    guard result == 0 else {
        say("cannot start \(arguments.first ?? ""): \(String(cString: strerror(result)))")
        return nil
    }
    return child
}

func run(_ arguments: [String]) -> Int32 {
    guard arguments.count >= 2 else {
        say("usage: core-supervisor <executable> [argument ...]")
        return usage
    }
    var ignore = sigaction()
    ignore.__sigaction_u.__sa_handler = SIG_IGN
    guard sigaction(SIGTERM, &ignore, nil) == 0, sigaction(SIGINT, &ignore, nil) == 0,
        sigaction(SIGPIPE, &ignore, nil) == 0
    else {
        say("cannot ignore TERM, INT and PIPE: errno \(errno)")
        return failure
    }
    guard let queue = watch(parent: getppid()) else { return failure }
    defer { close(queue) }
    guard let child = spawn(arguments.dropFirst()) else { return failure }

    var deadline: Double?
    var killed = false
    var status: Int32 = 0
    while true {
        let reaped = waitpid(child, &status, WNOHANG)
        if reaped == child { break }
        if reaped < 0 && errno != EINTR {
            say("cannot wait for \(child): errno \(errno)")
            return failure
        }
        var received = kevent()
        var timeout = timespec(tv_sec: 0, tv_nsec: 100_000_000)
        let count = kevent(queue, nil, 0, &received, 1, &timeout)
        if deadline == nil, count > 0 || (count < 0 && errno != EINTR) {
            deadline = monotonicSeconds() + killDelay
            if kill(child, SIGTERM) != 0 && errno != ESRCH { say("SIGTERM to \(child) failed: errno \(errno)") }
        }
        if let deadline, !killed, monotonicSeconds() >= deadline {
            killed = true
            say("\(child) still runs \(killDelay) s after SIGTERM; sending SIGKILL")
            if kill(child, SIGKILL) != 0 && errno != ESRCH { say("SIGKILL to \(child) failed: errno \(errno)") }
        }
    }
    let signalled = status & 0x7f
    return signalled == 0 ? (status >> 8) & 0xff : 128 + signalled
}

exit(run(CommandLine.arguments))
