import Foundation

/// Manages the connection to one host: connect → open `hc connect` → subscribe to events → measure the round trip;
/// after a drop (the liveness check gives up or the other side closes) it reconnects with backoff. The UI's host lamp follows its `State`.
/// All callbacks run on the queue given at init (the app passes the main queue, rule 6).
public final class HostLink: @unchecked Sendable {
    public enum State: Equatable, Sendable {
        case idle
        case connecting(attempt: Int)
        case online
        /// Disconnected; retries in `retryIn` seconds
        case offline(reason: String, retryIn: Double)
        /// Won't fix itself: wrong fingerprint, sign-in rejected
        case failed(reason: String)
    }

    public struct Hooks {
        public var onState: (State) -> Void = { _ in }
        /// Connected (also after a reconnect): a new client and a new snapshot. Events after the snapshot are guaranteed to arrive after this
        public var onConnected: (HCClient, HCSnapshot) -> Void = { _, _ in }
        public var onEvent: (HCEvent) -> Void = { _ in }
        /// Round trip (milliseconds), measured once on connect and then every 30 seconds
        public var onLatency: (Double) -> Void = { _ in }
        /// Connection log (for test programs and debugging)
        public var onLog: (String) -> Void = { _ in }
        /// Why connecting failed or the connection dropped (raw error; the UI tells name not found / refused / no response / fingerprint changed… apart, step 5)
        public var onError: (Error) -> Void = { _ in }
        public init() {}
    }

    public var backoff: [Double] = [1, 2, 4, 8, 16, 30]
    public var latencyInterval: Double = 30

    private let queue: DispatchQueue
    private let makeTransport: () throws -> HostTransport
    private let hooks: Hooks
    private let lock = NSLock()
    private var running = false
    private var task: Task<Void, Never>?
    private var wake: CheckedContinuation<Void, Never>?
    private var transport: HostTransport?
    private var _client: HCClient?
    private var lost: LostSignal?

    public init(queue: DispatchQueue, makeTransport: @escaping () throws -> HostTransport, hooks: Hooks) {
        self.queue = queue
        self.makeTransport = makeTransport
        self.hooks = hooks
    }

    /// The connected client (nil while disconnected)
    public var client: HCClient? { lock.withLock { _client } }

    public func start() {
        let go: Bool = lock.withLock {
            if running { return false }
            running = true
            return true
        }
        guard go else { return }
        task = Task.detached { [weak self] in await self?.loop() }
    }

    public func stop() {
        let (t, tr, c, l) = lock.withLock { () -> (Task<Void, Never>?, HostTransport?, HCClient?, LostSignal?) in
            running = false
            let r = (task, transport, _client, lost)
            task = nil
            transport = nil
            _client = nil
            return r
        }
        l?.fire(L("stopped"))
        tr?.close()
        c?.close()
        t?.cancel()
        wakeUp()
        emit(.idle)
    }

    /// "Retry Now": skips the backoff wait; if it had stopped on an error that won't fix itself (fingerprint, credentials), starts over
    public func retryNow() {
        if !isRunning {
            start()
            return
        }
        wakeUp()
    }

    /// For tests: act as if the connection dropped (same path as when the liveness check gives up)
    public func simulateLoss(_ reason: String) {
        lock.withLock { lost }?.fire(reason)
    }

    private func wakeUp() {
        let w: CheckedContinuation<Void, Never>? = lock.withLock {
            let w = wake
            wake = nil
            return w
        }
        w?.resume()
    }

    private var isRunning: Bool { lock.withLock { running } }

    private func emit(_ s: State) {
        queue.async { self.hooks.onState(s) }
    }

    private func log(_ s: String) {
        queue.async { self.hooks.onLog(s) }
    }

    private func loop() async {
        var failures = 0
        var attempt = 0
        while isRunning {
            attempt += 1
            emit(.connecting(attempt: attempt))
            let reason: String
            do {
                reason = try await session()
                failures = 0
                attempt = 0
                let r = reason
                queue.async { self.hooks.onError(LinkLost(reason: r)) }
            } catch let e as TransportError where !e.isRetryable {
                log("不再重试：\(e)")
                queue.async { self.hooks.onError(e) }
                emit(.failed(reason: e.description))
                lock.withLock { running = false }
                return
            } catch {
                reason = "\(error)"
                failures += 1
                queue.async { self.hooks.onError(error) }
            }
            guard isRunning else { return }
            let delay = backoff[min(max(failures - 1, 0), backoff.count - 1)]
            log("断开（\(reason)），\(delay) 秒后重连")
            emit(.offline(reason: reason, retryIn: delay))
            await sleep(seconds: delay)
        }
    }

    /// One whole connection: once connected it waits until the drop and returns the reason
    private func session() async throws -> String {
        let t0 = Date()
        let tr = try makeTransport()
        lock.withLock { transport = tr }
        try await tr.connect()
        log(String(format: "%@ 已登录（%.0f ms）", tr.kindTag, Date().timeIntervalSince(t0) * 1000))
        let stream = try await tr.openServiceStream()
        let c = HCClient(stream: stream)
        let signal = LostSignal()
        tr.setOnLost { e in signal.fire(e.description) }
        c.setOnClose { e in signal.fire(e.map { "\($0)" } ?? L("the host service stream ended")) }
        do {
            try await c.start()
            let gate = EventGate()
            let snap = try await c.subscribe { [weak self] ev in
                guard let self else { return }
                gate.push(ev) { ev in self.queue.async { self.hooks.onEvent(ev) } }
            }
            let p0 = Date()
            _ = try await c.serverStatus()
            let rtt = Date().timeIntervalSince(p0) * 1000
            lock.withLock {
                _client = c
                lost = signal
            }
            log(String(format: "已连上：%d 个终端，往返 %.0f ms，总耗时 %.0f ms", snap.terminals.count, rtt, Date().timeIntervalSince(t0) * 1000))
            queue.async {
                self.hooks.onState(.online)
                self.hooks.onConnected(c, snap)
                self.hooks.onLatency(rtt)
                for ev in gate.open() { self.hooks.onEvent(ev) }
            }
            let pinger = Task.detached { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: UInt64((self?.latencyInterval ?? 30) * 1e9))
                    guard !Task.isCancelled, let self else { return }
                    let s = Date()
                    if (try? await c.serverStatus()) != nil {
                        let ms = Date().timeIntervalSince(s) * 1000
                        self.queue.async { self.hooks.onLatency(ms) }
                    }
                }
            }
            let reason = await signal.wait()
            pinger.cancel()
            lock.withLock {
                _client = nil
                lost = nil
                transport = nil
            }
            c.close()
            tr.close()
            return reason
        } catch {
            c.close()
            tr.close()
            lock.withLock { transport = nil }
            throw error
        }
    }

    private var sleepGen = 0

    private func sleep(seconds: Double) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            let gen: Int = lock.withLock {
                sleepGen += 1
                wake = cont
                return sleepGen
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { [weak self] in
                guard let self, self.lock.withLock({ self.sleepGen == gen }) else { return }
                self.wakeUp()
            }
        }
    }
}

/// A "disconnected" signal that fires only once
final class LostSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var reason: String?
    private var cont: CheckedContinuation<String, Never>?

    func fire(_ r: String) {
        let c: CheckedContinuation<String, Never>? = lock.withLock {
            if reason != nil { return nil }
            reason = r
            let c = cont
            cont = nil
            return c
        }
        c?.resume(returning: r)
    }

    func wait() async -> String {
        await withCheckedContinuation { c in
            let r: String? = lock.withLock {
                if let r = reason { return r }
                cont = c
                return nil
            }
            if let r { c.resume(returning: r) }
        }
    }
}

/// Holds events that arrive before the snapshot is delivered, then delivers them in order after it
final class EventGate: @unchecked Sendable {
    private let lock = NSLock()
    private var ready = false
    private var buffer: [HCEvent] = []

    func push(_ ev: HCEvent, deliver: (HCEvent) -> Void) {
        let now: Bool = lock.withLock {
            if !ready { buffer.append(ev) }
            return ready
        }
        if now { deliver(ev) }
    }

    func open() -> [HCEvent] {
        lock.withLock {
            ready = true
            let b = buffer
            buffer = []
            return b
        }
    }
}

/// Dropped while connected (liveness check gave up, the other side closed, or the service stream ended). The reason is the transport's own text
public struct LinkLost: Error, CustomStringConvertible, Sendable {
    public let reason: String
    public var description: String { reason }
    public init(reason: String) { self.reason = reason }
}
