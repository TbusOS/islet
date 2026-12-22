import Foundation

/// herdr-core frame format (`crates/herdr-core/src/wire.rs:1`): `[channel u32 LE][kind u8][len u32 LE][payload]`.
/// Channel 0 is JSON-RPC; each attach and the events have a channel of their own.
public enum HCFrame {
    public static let data: UInt8 = 0
    /// u32 LE: the receiver has consumed this many bytes, so the sender may send more (attach and event channels both have flow control)
    public static let credit: UInt8 = 1
    public static let close: UInt8 = 2
    /// u16 LE columns, u16 LE rows
    public static let resize: UInt8 = 3
    public static let focus: UInt8 = 4
    public static let facts: UInt8 = 5
    /// Replies the terminal generates by itself (not keys a person typed: not a draft, not "someone just pressed a key")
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

    /// Splits a stream into frames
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

/// JSON-RPC client for `hc connect` (framed mode). The bytes come from any `ByteStream` (an SSH exec channel in step 1).
/// Callbacks run on the transport's thread, in the order received; the UI has to switch to the main thread itself (rule 6).
public final class HCClient: @unchecked Sendable {
    public struct RPCError: Error, CustomStringConvertible, Equatable, Sendable {
        public let code: Int
        public let message: String
        /// herdr's error kinds: blocked, not_found, status_mismatch, finished…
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
        /// Runs on the reading thread when the reply arrives (before the next frame), to register attach / event channels so the first frame isn't lost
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

    /// Called once when the connection closes (also after close())
    public func setOnClose(_ h: @escaping @Sendable (Error?) -> Void) {
        lock.withLock { onClose = h }
    }

    public var isClosed: Bool { lock.withLock { closedReason != nil } }

    /// Handshake: send hello in plain text (framed: true), then switch to framed mode after the one-line reply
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

    // MARK: Calls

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

    // MARK: Receiving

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
            // Register the channel before handling the next frame (the first attach frame comes right after the reply)
            let installed = p.install?(result)
            p.cont.resume(returning: (result, installed))
            return
        }
        let sink: ChannelSink? = lock.withLock {
            if let s = sinks[ch] { return s }
            // Keep frames for a channel that isn't registered yet (at most 256) and deliver them when it is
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

// MARK: - Typed methods

extension HCClient {
    /// Live terminals
    public func list(all: Bool = false) async throws -> [HCTerminal] {
        let r = try await call("terminal.list", ["all": .bool(all)])
        return (r["terminals"].array ?? []).map(HCTerminal.init(json:))
    }

    public func get(_ terminal: String) async throws -> HCTerminal {
        HCTerminal(json: try await call("terminal.get", ["terminal": .string(terminal)]))
    }

    /// Screen text (plus `lines` rows of history)
    public func read(_ terminal: String, lines: Int = 0) async throws -> String {
        try await call("terminal.read", ["terminal": .string(terminal), "lines": .number(Double(lines))])["text"].string ?? ""
    }

    /// Pastes the text, then Return (DESIGN.md §13.2 rule 1). `ifStatus` can only be idle / working: types only if that's the current status.
    /// With a draft in place hc waits up to 60 seconds, hence the 90-second timeout.
    public func send(_ terminal: String, text: String, ifStatus: String? = nil, timeout: Double = 90) async throws -> HCSendResult {
        var p: [String: JSONValue] = ["terminal": .string(terminal), "text": .string(text)]
        if let s = ifStatus { p["if"] = .string(s) }
        return HCSendResult(json: try await call("terminal.send", .object(p), timeout: timeout))
    }

    /// Key names: enter, esc, tab, up, ctrl+c… (hc encodes them for the program's current keyboard mode)
    @discardableResult
    public func keys(_ terminal: String, _ keys: [String], timeout: Double = 30) async throws -> JSONValue {
        try await call("terminal.keys", ["terminal": .string(terminal), "keys": .array(keys.map { .string($0) })], timeout: timeout)
    }

    /// Starts a terminal (`terminal.run`, same as `hc run --bg --no-parent --no-notify`).
    /// `cols`/`rows` is the size before the program starts: a new session gets its pane's size, so the attach needn't change it (DESIGN.md §19)
    public func run(name: String?, cwd: String?, argv: [String], cols: Int? = nil, rows: Int? = nil,
                    labels: [String: String] = [:]) async throws -> HCTerminal {
        var p: [String: JSONValue] = ["argv": .array(argv.map { .string($0) }), "no_parent": true, "no_notify": true]
        if let name { p["name"] = .string(name) }
        if let cwd { p["cwd"] = .string(cwd) }
        if let cols, let rows { p["size"] = ["cols": .number(Double(cols)), "rows": .number(Double(rows))] }
        if !labels.isEmpty { p["labels"] = .object(labels.mapValues { .string($0) }) }
        return HCTerminal(json: try await call("terminal.run", .object(p), timeout: 30))
    }

    /// Sets labels (`terminal.label`); an empty value removes that label
    public func label(_ terminal: String, _ labels: [String: String]) async throws {
        _ = try await call("terminal.label", ["terminal": .string(terminal), "labels": .object(labels.mapValues { .string($0) })])
    }

    public func kill(_ terminal: String) async throws {
        _ = try await call("terminal.kill", ["terminal": .string(terminal)], timeout: 30)
    }

    public func rm(_ terminal: String) async throws {
        _ = try await call("terminal.rm", ["terminal": .string(terminal)])
    }

    /// Server status (also used to measure the round trip)
    public func serverStatus() async throws -> JSONValue {
        try await call("server.status")
    }

    /// Subscribes to events: first a snapshot, then one event per change (`events.subscribe`).
    /// `onEvent` is called in order on the transport's thread.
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

    /// Attaches to a terminal to get its byte stream (`terminal.attach`). Without observe it can type and resize.
    /// The channel in the reply is registered before the next frame is handled, so the first frame (current screen + state) isn't lost.
    /// - `resumed`: joins passively. Takes over the size only if nobody else controls it and the grid equals islet's (or was never set);
    ///   otherwise the remote size stays until islet sends RESIZE or types (the leader rule in `viewers.rs`)
    /// - `sizeControl`: ask for SIZE_CONTROL (kind 7) notifications, to know who controls the size now
    /// - `resizeNotifications`: with observe, a remote resize sends RESIZE (kind 3) before the repaint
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

// MARK: - Event channel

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

// MARK: - attach byte stream

/// The raw byte stream of one terminal: the first frame is the current screen + state, then live output.
/// Keys go out as DATA (typed by a person) or AUTOMATIC_INPUT (the terminal's automatic replies), size changes as RESIZE.
public final class HCAttachment: ChannelSink, @unchecked Sendable {
    public let channel: UInt32
    public let terminal: HCTerminal
    /// The whole path accepts AUTOMATIC_INPUT (kind 6)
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

    /// `onOutput(bytes, isFirstPaint)`: isFirstPaint is true for the bytes of the first frame (current screen); the host view must feed them
    /// with `receiveReplay` (rule 4) so queries in them don't trigger replies again. `onEnd(reason)` is called only once.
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

    /// Control frames from the remote: RESIZE (kind 3, a remote resize while observing), SIZE_CONTROL (kind 7), FACTS (kind 5)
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

    /// The first frame always ends with `ESC[?9001h/l` (`paint_state` in `viewers.rs` always adds it); everything up to it is the first frame.
    /// Fallback: if it hasn't shown up 2 seconds after the attach, the first frame counts as over.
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

    /// Bytes for the terminal. `automatic` true means a reply the terminal made itself (query answers, focus reports), not keys a person typed.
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

    /// Leaves this terminal (the terminal itself isn't affected)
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
