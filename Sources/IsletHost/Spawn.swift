import Foundation
import IsletWire
#if canImport(Darwin)
import Darwin
#endif

// MARK: - Starting child processes (hc connect, or a /bin/sh -c command)
//
// posix_spawn instead of Foundation's Process: we need the file descriptors of the three pipes to read and write them with DispatchSource
// (for backpressure), and two settings Process doesn't offer:
//  - POSIX_SPAWN_CLOEXEC_DEFAULT: the child gets only 0, 1 and 2, not the listening socket or other connections (or hc would keep the port in use)
//  - SIGPIPE back to default: the service ignores SIGPIPE, exec passes that on, and a child writing to a broken pipe would then never end
// The child gets its own process group (Ctrl-C stops only the service, not the children that are running), but when it has to end, the signal goes
// to the child alone and not to the group: hc connect may have started herdr-core's core process, and that one must not be ended with it.

struct Child {
    let pid: pid_t
    let stdin: Int32
    let stdout: Int32
    let stderr: Int32
}

enum SpawnError: Error, CustomStringConvertible {
    case failed(String)
    var description: String {
        switch self { case .failed(let s): return s }
    }
}

func setNonBlocking(_ fd: Int32) {
    let fl = fcntl(fd, F_GETFL)
    _ = fcntl(fd, F_SETFL, fl | O_NONBLOCK)
}

func spawnChild(argv: [String], cwd: String, env: [String: String]) throws -> Child {
    var inP: [Int32] = [-1, -1], outP: [Int32] = [-1, -1], errP: [Int32] = [-1, -1]
    guard pipe(&inP) == 0, pipe(&outP) == 0, pipe(&errP) == 0 else {
        for f in inP + outP + errP where f >= 0 { close(f) }
        throw SpawnError.failed(HL("pipe failed: \(String(cString: strerror(errno)))", "pipe 失败：\(String(cString: strerror(errno)))"))
    }
    var fa: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&fa)
    defer { posix_spawn_file_actions_destroy(&fa) }
    posix_spawn_file_actions_adddup2(&fa, inP[0], 0)
    posix_spawn_file_actions_adddup2(&fa, outP[1], 1)
    posix_spawn_file_actions_adddup2(&fa, errP[1], 2)
    posix_spawn_file_actions_addchdir(&fa, cwd)

    var attr: posix_spawnattr_t?
    posix_spawnattr_init(&attr)
    defer { posix_spawnattr_destroy(&attr) }
    let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT
    posix_spawnattr_setflags(&attr, Int16(flags))
    posix_spawnattr_setpgroup(&attr, 0)
    var def = sigset_t()
    sigemptyset(&def)
    for s in [SIGPIPE, SIGINT, SIGTERM, SIGHUP, SIGCHLD] { sigaddset(&def, s) }
    posix_spawnattr_setsigdefault(&attr, &def)
    var mask = sigset_t()
    sigemptyset(&mask)
    posix_spawnattr_setsigmask(&attr, &mask)

    let cargv: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
    let cenv: [UnsafeMutablePointer<CChar>?] = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer {
        for p in cargv { free(p) }
        for p in cenv { free(p) }
    }
    var pid = pid_t()
    let rc = posix_spawn(&pid, argv[0], &fa, &attr, cargv, cenv)
    close(inP[0])
    close(outP[1])
    close(errP[1])
    guard rc == 0 else {
        close(inP[1])
        close(outP[0])
        close(errP[0])
        throw SpawnError.failed(HL("can't start \(argv[0]): \(String(cString: strerror(rc)))", "起不来 \(argv[0])：\(String(cString: strerror(rc)))"))
    }
    for f in [inP[1], outP[0], errP[0]] {
        setNonBlocking(f)
        _ = fcntl(f, F_SETFD, FD_CLOEXEC)
    }
    return Child(pid: pid, stdin: inP[1], stdout: outP[0], stderr: errP[0])
}

/// Cleans up the child after the connection drops: its stdin is already closed, and most programs (hc connect, the stats helper) exit at end of file.
/// Still there after 2 seconds: SIGTERM; 3 seconds later: SIGKILL. Sent to this process only, not to the process group (see the top of the file)
func reapLater(_ pid: pid_t, log: @escaping (String) -> Void) {
    DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
        var st: Int32 = 0
        if waitpid(pid, &st, WNOHANG) != 0 { return }
        kill(pid, SIGTERM)
        log("子进程 \(pid) 2 秒没退，发了 SIGTERM")
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
            if waitpid(pid, &st, WNOHANG) != 0 { return }
            kill(pid, SIGKILL)
            log("子进程 \(pid) 还没退，发了 SIGKILL")
            waitpid(pid, &st, 0)
        }
    }
}
