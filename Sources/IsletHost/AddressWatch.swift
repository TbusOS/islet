import Foundation
import IsletWire

// MARK: - Background mode: follow this machine's Tailscale address (DESIGN.md §27.2, §27.3)
//
// `serve` without --listen. Never gives up and never falls back to another address: no Tailscale means no listener.
// Failures are logged when they start and when they end, not on every try, so the log stays small.

final class AddressWatch {
    static let interval: TimeInterval = 5
    private let server: Server
    private let store: Store
    private let port: Int
    private let started = Date()
    /// Address table. ISLET_HOSTD_TEST_INTERFACES (tests only) names a file with the addresses to keep, one per line:
    /// it can hide addresses this machine has, never add one
    private let interfaces: () -> [ListenPolicy.Iface]
    private var current: String?
    private var said = ""
    private var timer: DispatchSourceTimer?

    init(server: Server, store: Store, port: Int) {
        self.server = server
        self.store = store
        self.port = port
        if let f = ProcessInfo.processInfo.environment["ISLET_HOSTD_TEST_INTERFACES"], !f.isEmpty {
            interfaces = {
                let t = (try? String(contentsOfFile: f, encoding: .utf8)) ?? ""
                let keep = Set(t.split(separator: "\n").map(String.init))
                return ListenPolicy.localInterfaces().filter { keep.contains($0.address) }
            }
        } else {
            interfaces = ListenPolicy.localInterfaces
        }
    }

    func start() {
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now(), repeating: Self.interval)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    /// Log a state once, until it changes
    private func say(_ s: String) {
        guard s != said else { return }
        said = s
        logLine(s)
    }

    private func record(problem: String? = nil) {
        store.setListening(.init(listen: server.listening, pid: getpid(), started: started, hostd: hostdVersion, problem: problem))
    }

    private func tick() {
        LogFile.rotateIfNeeded()
        switch ListenPlan.next(current: current, interfaces: interfaces()) {
        case .keep:
            break
        case .wait:
            if store.listening()?.problem != nil { record() }
            say("no Tailscale address on this machine yet; checking again every \(Int(Self.interval)) s")
        case .stop:
            say("the Tailscale address \(current ?? "") is gone; stopped listening, waiting for it to come back")
            drop()
        case .listen(let a):
            open(a)
        case .move(let a):
            logLine("the Tailscale address changed from \(current ?? "") to \(a)")
            drop()
            open(a)
        }
    }

    private func drop() {
        server.stopListening()
        current = nil
        record()
    }

    private func open(_ address: String) {
        // Same check as for an address typed on the command line
        guard case let .ok(host, p, _) = ListenPolicy.check(host: address, port: port, interfaces: interfaces()) else { return }
        do {
            try server.listen(host: host, port: p)
            current = address
            said = ""
            record()
        } catch {
            if "\(error)" != store.listening()?.problem { record(problem: "\(error)") }
            say("\(error); trying again every \(Int(Self.interval)) s")
        }
    }
}

// MARK: - The log file of the background service
//
// launchd opens the file and hands it over as stdout and stderr, and never trims it. Past the limit it is renamed to
// .old (one old copy) and a new file takes its place. Only when the plist names the file (ISLET_HOSTD_LOG).

enum LogFile {
    static let limit: off_t = 5 * 1024 * 1024
    static let path = ProcessInfo.processInfo.environment["ISLET_HOSTD_LOG"].flatMap { $0.isEmpty ? nil : $0 }

    static func rotateIfNeeded(limit: off_t = LogFile.limit) {
        guard let path else { return }
        var st = stat()
        guard fstat(2, &st) == 0, st.st_size > limit, rename(path, path + ".old") == 0 else { return }
        let fd = open(path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        guard fd >= 0 else { return }
        dup2(fd, 1)
        dup2(fd, 2)
        close(fd)
    }
}
