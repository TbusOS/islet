import Foundation

/// 到一台主机的连接管理：建连 → 开 `hc connect` → 订阅事件 → 量往返；
/// 断了（存活检测判死或对端关闭）就按退避重连。界面的「主机灯」看它的 `State`。
/// 所有回调都在构造时给的队列上调用（App 传主队列，规则 6）。
public final class HostLink: @unchecked Sendable {
    public enum State: Equatable, Sendable {
        case idle
        case connecting(attempt: Int)
        case online
        /// 断了，`retryIn` 秒后重试
        case offline(reason: String, retryIn: Double)
        /// 不会自己好：指纹不对、登录被拒
        case failed(reason: String)
    }

    public struct Hooks {
        public var onState: (State) -> Void = { _ in }
        /// 连上（含重连）：新的客户端和一份新快照。快照之后的事件保证在它之后送到
        public var onConnected: (HCClient, HCSnapshot) -> Void = { _, _ in }
        public var onEvent: (HCEvent) -> Void = { _ in }
        /// 往返时间（毫秒），连上时量一次，之后每 30 秒一次
        public var onLatency: (Double) -> Void = { _ in }
        /// 连接层日志（给测试程序和调试看）
        public var onLog: (String) -> Void = { _ in }
        /// 建连失败或连着断了的原因（原样的错误，界面按它分出「名字查不到 / 端口拒绝 / 没有回应 / 指纹变了 …」，第 5 步）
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

    /// 当前连着的客户端（断线时为 nil）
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

    /// 「现在重试」：跳过退避等待；已经因为不会自己好的错停下了（指纹、凭据），就重新开始
    public func retryNow() {
        if !isRunning {
            start()
            return
        }
        wakeUp()
    }

    /// 测试用：当作连接断了（走和存活检测判死一样的路）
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

    /// 一次完整的连接，连上后一直等到断开，返回断开原因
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

/// 只触发一次的「断了」信号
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

/// 快照送到之前到的事件先攒着，快照之后按顺序补发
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

/// 连着的时候断了（存活检测判死、对端关闭、服务的流结束）。原因是传输层给的那句话
public struct LinkLost: Error, CustomStringConvertible, Sendable {
    public let reason: String
    public var description: String { reason }
    public init(reason: String) { self.reason = reason }
}
