import Foundation

/// herdr-core 帧格式（`crates/herdr-core/src/wire.rs:1`）：`[channel u32 LE][kind u8][len u32 LE][payload]`。
/// 通道 0 走 JSON-RPC；attach 和事件各占一个通道。
public enum HCFrame {
    public static let data: UInt8 = 0
    /// u32 LE：接收方已消化这么多字节，发送方可以再发（attach 和事件通道都有流控）
    public static let credit: UInt8 = 1
    public static let close: UInt8 = 2
    /// u16 LE 列、u16 LE 行
    public static let resize: UInt8 = 3
    public static let focus: UInt8 = 4
    public static let facts: UInt8 = 5
    /// 终端自动产生的回复（不是人敲的键，不算草稿、不算「刚有人按键」）
    public static let automaticInput: UInt8 = 6
    public static let sizeControl: UInt8 = 7

    static let headerSize = 9

    public static func encode(channel: UInt32, kind: UInt8, payload: Data = Data()) -> Data {
        var out = Data(capacity: headerSize + payload.count)
        withUnsafeBytes(of: channel.littleEndian) { out.append(contentsOf: $0) }
        out.append(kind)
        withUnsafeBytes(of: UInt32(payload.count).littleEndian) { out.append(contentsOf: $0) }
        out.append(payload)
        return out
    }

    /// 流式拆帧
    struct Parser {
        private var buf = Data()

        mutating func push(_ d: Data) throws -> [(channel: UInt32, kind: UInt8, payload: Data)] {
            buf.append(d)
            var out: [(UInt32, UInt8, Data)] = []
            var start = buf.startIndex
            while buf.endIndex - start >= HCFrame.headerSize {
                let ch = UInt32(buf[start]) | UInt32(buf[start + 1]) << 8 | UInt32(buf[start + 2]) << 16 | UInt32(buf[start + 3]) << 24
                let kind = buf[start + 4]
                let len = Int(UInt32(buf[start + 5]) | UInt32(buf[start + 6]) << 8 | UInt32(buf[start + 7]) << 16 | UInt32(buf[start + 8]) << 24)
                guard len <= 16 << 20 else { throw HCClient.ClientError.badReply(L("Frame length %@ exceeds 16 MiB", len)) }
                guard buf.endIndex - start >= HCFrame.headerSize + len else { break }
                let p0 = start + HCFrame.headerSize
                out.append((ch, kind, Data(buf[p0 ..< p0 + len])))
                start = p0 + len
            }
            if start > buf.startIndex { buf = Data(buf[start...]) }
            return out
        }
    }
}

/// `hc connect` 的 JSON-RPC 客户端（分帧模式）。字节流来自任意 `ByteStream`（第 1 步是 SSH exec 通道）。
/// 回调都在传输层线程上调用，并且按收到的顺序；界面要自己切回主线程（规则 6）。
public final class HCClient: @unchecked Sendable {
    public struct RPCError: Error, CustomStringConvertible, Equatable, Sendable {
        public let code: Int
        public let message: String
        /// herdr 的错误种类：blocked、not_found、status_mismatch、finished……
        public let kind: String
        public let hint: String?

        public var description: String {
            L("%@: %@", kind, message) + (hint.map { L(" (%@)", $0) } ?? "")
        }
    }

    public enum ClientError: Error, CustomStringConvertible, Equatable {
        case disconnected(String)
        case timeout(String)
        case badReply(String)

        public var description: String {
            switch self {
            case .disconnected(let s): return L("Lost the connection to the host service: %@", s)
            case .timeout(let s): return L("Timed out waiting for a reply: %@", s)
            case .badReply(let s): return L("The host service sent something unreadable: %@", s)
            }
        }
    }

    private struct Pending {
        let method: String
        let cont: CheckedContinuation<(JSONValue, AnyObject?), Error>
        /// 收到回复时在读线程上同步执行（在处理下一帧之前），用来登记 attach / 事件通道，免得第一帧先到被丢掉
        let install: ((JSONValue) -> AnyObject?)?
    }

    let stream: ByteStream
    private let lock = NSLock()
    private var framed = false
    private var lineBuf = Data()
    private var parser = HCFrame.Parser()
    private var nextID = 1
    private var pending: [Int: Pending] = [:]
    private var helloCont: CheckedContinuation<JSONValue, Error>?
    private var sinks: [UInt32: ChannelSink] = [:]
    private var stash: [UInt32: [(UInt8, Data)]] = [:]
    private var closedReason: String?
    private var onClose: (@Sendable (Error?) -> Void)?

    public private(set) var hello: JSONValue = .null

    public init(stream: ByteStream) {
        self.stream = stream
    }

    /// 连接断开时回调一次（主动 close() 也会回调）
    public func setOnClose(_ h: @escaping @Sendable (Error?) -> Void) {
        lock.withLock { onClose = h }
    }

    public var isClosed: Bool { lock.withLock { closedReason != nil } }

    /// 握手：明文发 hello（framed: true），收到一行回复后切到分帧模式
    @discardableResult
    public func start(timeout: Double = 20) async throws -> JSONValue {
        stream.setHandlers(
            onData: { [weak self] d in self?.received(d) },
            onClose: { [weak self] e in self?.streamClosed(e) })
        let line = JSONValue.object(["jsonrpc": "2.0", "id": 0, "method": "hello", "params": ["framed": true]])
        let h: JSONValue = try await withCheckedThrowingContinuation { cont in
            let early: String? = lock.withLock {
                if let r = closedReason { return r }
                helloCont = cont
                return nil
            }
            if let r = early { cont.resume(throwing: ClientError.disconnected(r)); return }
            var d = line.data()
            d.append(0x0A)
            stream.write(d)
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self else { return }
                let c: CheckedContinuation<JSONValue, Error>? = self.lock.withLock {
                    let c = self.helloCont
                    self.helloCont = nil
                    return c
                }
                c?.resume(throwing: ClientError.timeout("hello"))
            }
        }
        if let err = h["error"].object {
            throw RPCError(code: err["code"]?.int ?? 0, message: err["message"]?.string ?? "",
                           kind: err["data"]?["kind"].string ?? err["message"]?.string ?? "", hint: nil)
        }
        hello = h["result"]
        return hello
    }

    // MARK: 调用

    public func call(_ method: String, _ params: JSONValue = .object([:]), timeout: Double = 15) async throws -> JSONValue {
        try await callWithInstall(method, params, timeout: timeout, install: nil).0
    }

    func callWithInstall(_ method: String, _ params: JSONValue, timeout: Double,
                         install: ((JSONValue) -> AnyObject?)?) async throws -> (JSONValue, AnyObject?)
    {
        try await withCheckedThrowingContinuation { cont in
            let id: Int? = lock.withLock {
                if closedReason != nil { return nil }
                let id = nextID
                nextID += 1
                pending[id] = Pending(method: method, cont: cont, install: install)
                return id
            }
            guard let id else {
                cont.resume(throwing: ClientError.disconnected(lock.withLock { closedReason } ?? L("closed")))
                return
            }
            let msg = JSONValue.object(["jsonrpc": "2.0", "id": .number(Double(id)), "method": .string(method), "params": params])
            stream.write(HCFrame.encode(channel: 0, kind: HCFrame.data, payload: msg.data()))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self, let p = self.lock.withLock({ self.pending.removeValue(forKey: id) }) else { return }
                p.cont.resume(throwing: ClientError.timeout(method))
            }
        }
    }

    func sendFrame(channel: UInt32, kind: UInt8, payload: Data = Data()) {
        stream.write(HCFrame.encode(channel: channel, kind: kind, payload: payload))
    }

    public func close() {
        stream.close()
        streamClosed(ClientError.disconnected(L("closed by islet")))
    }

    // MARK: 收

    private func received(_ d: Data) {
        var frames: [(channel: UInt32, kind: UInt8, payload: Data)] = []
        var helloLine: Data?
        do {
            try lock.withLock {
                if framed {
                    frames = try parser.push(d)
                    return
                }
                lineBuf.append(d)
                guard let nl = lineBuf.firstIndex(of: 0x0A) else { return }
                helloLine = Data(lineBuf[lineBuf.startIndex ..< nl])
                let rest = Data(lineBuf[(nl + 1)...])
                lineBuf = Data()
                framed = true
                frames = try parser.push(rest)
            }
        } catch {
            streamClosed(error)
            stream.close()
            return
        }
        if let line = helloLine {
            let c: CheckedContinuation<JSONValue, Error>? = lock.withLock {
                let c = helloCont
                helloCont = nil
                return c
            }
            if let v = try? JSONValue.parse(line) { c?.resume(returning: v) } else {
                c?.resume(throwing: ClientError.badReply(String(decoding: line.prefix(200), as: UTF8.self)))
            }
        }
        for f in frames { handle(f.channel, f.kind, f.payload) }
    }

    private func handle(_ ch: UInt32, _ kind: UInt8, _ payload: Data) {
        if ch == 0 {
            guard kind == HCFrame.data, let msg = try? JSONValue.parse(payload) else { return }
            guard let id = msg["id"].int, msg["method"].isNull else { return }
            guard let p = lock.withLock({ pending.removeValue(forKey: id) }) else { return }
            if let err = msg["error"].object {
                let data = err["data"] ?? .null
                p.cont.resume(throwing: RPCError(
                    code: err["code"]?.int ?? 0,
                    message: data["message"].string ?? err["message"]?.string ?? "",
                    kind: data["kind"].string ?? err["message"]?.string ?? "error",
                    hint: data["hint"].string))
                return
            }
            let result = msg["result"]
            // 登记通道要在处理下一帧之前做完（attach 的第一帧紧跟在回复后面）
            let installed = p.install?(result)
            p.cont.resume(returning: (result, installed))
            return
        }
        let sink: ChannelSink? = lock.withLock {
            if let s = sinks[ch] { return s }
            // 还没登记的通道先存着（最多 256 帧），登记时补发
            if stash[ch, default: []].count < 256 { stash[ch, default: []].append((kind, payload)) }
            return nil
        }
        sink?.frame(kind: kind, payload: payload)
        if kind == HCFrame.close {
            lock.withLock { _ = sinks.removeValue(forKey: ch) }
        }
    }

    func register(_ sink: ChannelSink, channel: UInt32) {
        let early: [(UInt8, Data)] = lock.withLock {
            sinks[channel] = sink
            return stash.removeValue(forKey: channel) ?? []
        }
        for (k, p) in early { sink.frame(kind: k, payload: p) }
    }

    func unregister(channel: UInt32) {
        lock.withLock { _ = sinks.removeValue(forKey: channel) }
    }

    private func streamClosed(_ e: Error?) {
        let (ps, hc, ss, handler): ([Pending], CheckedContinuation<JSONValue, Error>?, [ChannelSink], (@Sendable (Error?) -> Void)?) = lock.withLock {
            if closedReason != nil { return ([], nil, [], nil) }
            closedReason = e.map { "\($0)" } ?? L("stream ended")
            let r = (Array(pending.values), helloCont, Array(sinks.values), onClose)
            pending = [:]
            helloCont = nil
            sinks = [:]
            stash = [:]
            return r
        }
        let reason = lock.withLock { closedReason } ?? ""
        for p in ps { p.cont.resume(throwing: ClientError.disconnected(reason)) }
        hc?.resume(throwing: ClientError.disconnected(reason))
        for s in ss { s.connectionLost() }
        handler?(e)
    }
}

protocol ChannelSink: AnyObject {
    func frame(kind: UInt8, payload: Data)
    func connectionLost()
}

// MARK: - 类型化的方法

extension HCClient {
    /// 活着的终端
    public func list(all: Bool = false) async throws -> [HCTerminal] {
        let r = try await call("terminal.list", ["all": .bool(all)])
        return (r["terminals"].array ?? []).map(HCTerminal.init(json:))
    }

    public func get(_ terminal: String) async throws -> HCTerminal {
        HCTerminal(json: try await call("terminal.get", ["terminal": .string(terminal)]))
    }

    /// 屏幕文字（加上 lines 行历史）
    public func read(_ terminal: String, lines: Int = 0) async throws -> String {
        try await call("terminal.read", ["terminal": .string(terminal), "lines": .number(Double(lines))])["text"].string ?? ""
    }

    /// 粘贴文字再回车（DESIGN.md 13.2 规则 1）。`ifStatus` 只能是 idle / working：状态正好是它才打字。
    /// 有草稿时 hc 最多等 60 秒，所以超时给 90 秒。
    public func send(_ terminal: String, text: String, ifStatus: String? = nil, timeout: Double = 90) async throws -> HCSendResult {
        var p: [String: JSONValue] = ["terminal": .string(terminal), "text": .string(text)]
        if let s = ifStatus { p["if"] = .string(s) }
        return HCSendResult(json: try await call("terminal.send", .object(p), timeout: timeout))
    }

    /// 按键名：enter、esc、tab、up、ctrl+c……（hc 按程序当前的键盘模式编码）
    @discardableResult
    public func keys(_ terminal: String, _ keys: [String], timeout: Double = 30) async throws -> JSONValue {
        try await call("terminal.keys", ["terminal": .string(terminal), "keys": .array(keys.map { .string($0) })], timeout: timeout)
    }

    /// 起一个终端（`terminal.run`，等于 `hc run --bg --no-parent --no-notify`）。
    /// `cols`/`rows` 是程序启动前的尺寸：新建会话时给它那一格的行列数，attach 时就不用再改（DESIGN.md 第 19 节）
    public func run(name: String?, cwd: String?, argv: [String], cols: Int? = nil, rows: Int? = nil,
                    labels: [String: String] = [:]) async throws -> HCTerminal {
        var p: [String: JSONValue] = ["argv": .array(argv.map { .string($0) }), "no_parent": true, "no_notify": true]
        if let name { p["name"] = .string(name) }
        if let cwd { p["cwd"] = .string(cwd) }
        if let cols, let rows { p["size"] = ["cols": .number(Double(cols)), "rows": .number(Double(rows))] }
        if !labels.isEmpty { p["labels"] = .object(labels.mapValues { .string($0) }) }
        return HCTerminal(json: try await call("terminal.run", .object(p), timeout: 30))
    }

    /// 设标签（`terminal.label`）；值为空串是删掉这一个
    public func label(_ terminal: String, _ labels: [String: String]) async throws {
        _ = try await call("terminal.label", ["terminal": .string(terminal), "labels": .object(labels.mapValues { .string($0) })])
    }

    public func kill(_ terminal: String) async throws {
        _ = try await call("terminal.kill", ["terminal": .string(terminal)], timeout: 30)
    }

    public func rm(_ terminal: String) async throws {
        _ = try await call("terminal.rm", ["terminal": .string(terminal)])
    }

    /// 服务器状态（也用来量往返时间）
    public func serverStatus() async throws -> JSONValue {
        try await call("server.status")
    }

    /// 订阅事件：先回一份快照，之后每个变化一条（`events.subscribe`）。
    /// `onEvent` 在传输层线程上按顺序调用。
    public func subscribe(terminal: String? = nil, onEvent: @escaping @Sendable (HCEvent) -> Void) async throws -> HCSnapshot {
        var p: [String: JSONValue] = [:]
        if let terminal { p["terminal"] = .string(terminal) }
        let (r, _) = try await callWithInstall("events.subscribe", .object(p), timeout: 20) { [weak self] result in
            guard let self, let ch = result["channel"].int else { return nil }
            let s = EventChannel(client: self, channel: UInt32(ch), onEvent: onEvent)
            self.register(s, channel: UInt32(ch))
            return s
        }
        return HCSnapshot(json: r)
    }

    /// 挂到一个终端上拿字节流（`terminal.attach`）。不带 observe 就能打字和改尺寸。
    /// 回复里的通道在处理下一帧之前就登记好，第一帧（当前屏幕 + 状态）不会丢。
    /// - `resumed`：被动加入。没有别人在管尺寸、并且网格和 islet 一样（或从没设过）时才接管尺寸；
    ///   否则不改远端尺寸，等 islet 自己发 RESIZE 或打字时再接管（`viewers.rs` 的 leader 规则）
    /// - `sizeControl`：要 SIZE_CONTROL（kind 7）通知，知道现在谁在管尺寸
    /// - `resizeNotifications`：observe 时远端改尺寸先收到 RESIZE（kind 3）再收重画
    public func attach(_ terminal: String, cols: Int, rows: Int, observe: Bool = false, history: Int = 0,
                       resumed: Bool = false, sizeControl: Bool = false, resizeNotifications: Bool = false) async throws -> HCAttachment {
        var p: [String: JSONValue] = [
            "terminal": .string(terminal), "cols": .number(Double(cols)), "rows": .number(Double(rows)),
            "observe": .bool(observe), "history": .number(Double(history)),
        ]
        if resumed { p["resumed"] = true }
        if sizeControl { p["size_control"] = true }
        if resizeNotifications { p["resize_notifications"] = true }
        let params = JSONValue.object(p)
        let (_, obj) = try await callWithInstall("terminal.attach", params, timeout: 20) { [weak self] result in
            guard let self, let ch = result["channel"].int else { return nil }
            let a = HCAttachment(client: self, channel: UInt32(ch), result: result)
            self.register(a, channel: UInt32(ch))
            return a
        }
        guard let a = obj as? HCAttachment else { throw ClientError.badReply(L("No channel in the attach reply")) }
        return a
    }
}

// MARK: - 事件通道

final class EventChannel: ChannelSink, @unchecked Sendable {
    weak var client: HCClient?
    let channel: UInt32
    let onEvent: @Sendable (HCEvent) -> Void
    private var buf = Data()

    init(client: HCClient, channel: UInt32, onEvent: @escaping @Sendable (HCEvent) -> Void) {
        self.client = client
        self.channel = channel
        self.onEvent = onEvent
    }

    func frame(kind: UInt8, payload: Data) {
        guard kind == HCFrame.data else {
            if kind == HCFrame.close { onEvent(.channelClosed) }
            return
        }
        buf.append(payload)
        var lines: [Data] = []
        while let nl = buf.firstIndex(of: 0x0A) {
            lines.append(Data(buf[buf.startIndex ..< nl]))
            buf = Data(buf[(nl + 1)...])
        }
        client?.sendFrame(channel: channel, kind: HCFrame.credit, payload: le32(payload.count))
        for l in lines where !l.isEmpty {
            if let v = try? JSONValue.parse(l) { onEvent(HCEvent(notification: v)) }
        }
    }

    func connectionLost() {}
}

func le32(_ n: Int) -> Data {
    withUnsafeBytes(of: UInt32(truncatingIfNeeded: n).littleEndian) { Data($0) }
}

// MARK: - attach 字节流

/// 一个终端的原始字节流：第一帧是当前屏幕 + 状态，之后是实时输出。
/// 发键走 DATA（人敲的）或 AUTOMATIC_INPUT（终端自动回复），改尺寸走 RESIZE。
public final class HCAttachment: ChannelSink, @unchecked Sendable {
    public let channel: UInt32
    public let terminal: HCTerminal
    /// 整条路径接受 AUTOMATIC_INPUT（kind 6）
    public let automaticInputSupported: Bool
    public let attachedAt = Date()

    private weak var client: HCClient?
    private let lock = NSLock()
    private var onOutput: (@Sendable (Data, Bool) -> Void)?
    private var onEnd: (@Sendable (String) -> Void)?
    private var onControl: (@Sendable (UInt8, Data) -> Void)?
    private var controlLog: [(UInt8, Data)] = []
    private var buffered: [(Data, Bool)] = []
    private var endReason: String?
    private var paintDone = false
    private var tail = Data()
    private let startedAt = nowMs()
    public private(set) var bytesReceived = 0
    private var closed = false

    init(client: HCClient, channel: UInt32, result: JSONValue) {
        self.client = client
        self.channel = channel
        self.terminal = HCTerminal(json: result["terminal"])
        self.automaticInputSupported = result["automatic_input"].bool ?? false
    }

    /// `onOutput(bytes, isFirstPaint)`：第一帧（当前屏幕）的字节 isFirstPaint 为 true，宿主要用
    /// `receiveReplay` 喂（规则 4），免得里面的查询再触发回复。`onEnd(reason)` 只调一次。
    public func setHandlers(onOutput: @escaping @Sendable (Data, Bool) -> Void, onEnd: @escaping @Sendable (String) -> Void) {
        let (early, ended): ([(Data, Bool)], String?) = lock.withLock {
            self.onOutput = onOutput
            self.onEnd = onEnd
            let e = buffered
            buffered = []
            return (e, endReason)
        }
        for (d, f) in early { onOutput(d, f) }
        if let r = ended { onEnd(r) }
    }

    /// 远端发来的控制帧：RESIZE（kind 3，observe 时远端改了尺寸）、SIZE_CONTROL（kind 7）、FACTS（kind 5）
    public func setControlHandler(_ h: @escaping @Sendable (UInt8, Data) -> Void) {
        let early: [(UInt8, Data)] = lock.withLock {
            onControl = h
            defer { controlLog = [] }
            return controlLog
        }
        for (k, d) in early { h(k, d) }
    }

    func frame(kind: UInt8, payload: Data) {
        switch kind {
        case HCFrame.resize, HCFrame.sizeControl, HCFrame.facts:
            let h: (@Sendable (UInt8, Data) -> Void)? = lock.withLock {
                if onControl == nil, controlLog.count < 64 { controlLog.append((kind, payload)) }
                return onControl
            }
            h?(kind, payload)
        case HCFrame.data:
            let first = classify(payload)
            let h: (@Sendable (Data, Bool) -> Void)? = lock.withLock {
                bytesReceived += payload.count
                if onOutput == nil { buffered.append((payload, first)) }
                return onOutput
            }
            h?(payload, first)
            client?.sendFrame(channel: channel, kind: HCFrame.credit, payload: le32(payload.count))
        case HCFrame.close:
            var reason = L("ended")
            if let v = try? JSONValue.parse(payload) {
                reason = v["reason"].string ?? v.compactString
            }
            end(reason)
        default:
            break
        }
    }

    /// 第一帧的结尾一定有 `ESC[?9001h/l`（`viewers.rs` 的 `paint_state` 总会加上），见到它之前都算第一帧。
    /// 兜底：attach 后 2 秒还没见到就当作已经结束。
    private func classify(_ payload: Data) -> Bool {
        lock.withLock {
            if paintDone { return false }
            if nowMs() - startedAt > 2000 {
                paintDone = true
                return false
            }
            let marker = Data("\u{1b}[?9001".utf8)
            let probe = tail + payload
            if probe.range(of: marker) != nil { paintDone = true }
            tail = Data(probe.suffix(marker.count - 1))
            return true
        }
    }

    func connectionLost() { end(L("connection lost")) }

    private func end(_ reason: String) {
        let h: (@Sendable (String) -> Void)? = lock.withLock {
            if endReason != nil { return nil }
            endReason = reason
            closed = true
            return onEnd
        }
        h?(reason)
    }

    public var isEnded: Bool { lock.withLock { endReason != nil } }

    /// 发给终端的字节。`automatic` 为 true 表示终端自己产生的回复（查询应答、焦点报告），不是人敲的键。
    public func send(_ data: Data, automatic: Bool = false) {
        guard !data.isEmpty, !lock.withLock({ closed }) else { return }
        let kind = automatic && automaticInputSupported ? HCFrame.automaticInput : HCFrame.data
        client?.sendFrame(channel: channel, kind: kind, payload: data)
    }

    public func resize(cols: Int, rows: Int) {
        guard cols > 0, rows > 0, !lock.withLock({ closed }) else { return }
        var p = Data()
        withUnsafeBytes(of: UInt16(clamping: cols).littleEndian) { p.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(clamping: rows).littleEndian) { p.append(contentsOf: $0) }
        client?.sendFrame(channel: channel, kind: HCFrame.resize, payload: p)
    }

    public func focus(_ focused: Bool) {
        guard !lock.withLock({ closed }) else { return }
        client?.sendFrame(channel: channel, kind: HCFrame.focus, payload: Data([focused ? 1 : 0]))
    }

    /// 离开这个终端（不影响终端本身）
    public func detach() {
        let was: Bool = lock.withLock {
            let w = closed
            closed = true
            return w
        }
        guard !was else { return }
        client?.sendFrame(channel: channel, kind: HCFrame.close)
        client?.unregister(channel: channel)
        end(L("detached"))
    }
}
