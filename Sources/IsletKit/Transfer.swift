import Foundation

// MARK: - 第 4 步：两台电脑之间传文件、读写 mini 的剪贴板（DESIGN.md 第 20 节）
//
// 全走 hc 的同一条连接（`hc connect`），不另开通道：
//   本机 → 主机：`terminal.put_begin / put_chunk / put_finish`（文件落在那个终端自己的文件夹，随终端一起删）
//   主机 → 本机：`machine.exec` 跑 `tail -c +N | head -c M`，一块一块读
//   主机的剪贴板：`machine.exec` 跑 pbcopy / pbpaste / osascript（E20：SSH 会话和 hc 核心进程都读写得到图形界面那边的剪贴板）
// 每一块只占线路约 0.35 秒（照 herdr-core `put.rs` 的 next_piece），传文件时打字、终端出字最多多等这么久。

/// 一个文件最大多少：herdr-core 的 terminal.put 上限 8 MB（`put.rs` MAX_BYTES，put_begin 超过就报 invalid_params）。
/// 取回也用同一个上限：开发时经 Tailscale 上的 SSH 实测约 13 KB/s（DESIGN.md 20.3），8 MB 要十分钟，再大不如让 Claude 按路径在主机上读
public enum TransferLimits {
    public static let maxBytes = 8 << 20

    /// 「12.3 MB」「840 KB」「37 B」
    public static func size(_ n: Int) -> String {
        if n >= 1 << 20 { return String(format: "%.1f MB", Double(n) / Double(1 << 20)) }
        if n >= 1 << 10 { return String(format: "%.0f KB", Double(n) / Double(1 << 10)) }
        return "\(n) B"
    }
}

/// 下一块多大：照搬 herdr-core `put.rs` 的 `next_piece`。上一块用了多久减去最快的一次往返 = 真正在传的时间，
/// 按它算出约 0.35 秒能传多少；最多是上一块的两倍、不超过 1 MB，最少 4 KB
public enum PieceSizer {
    public static let first = 4 << 10
    public static let maxPiece = 1 << 20
    public static let pieceTime = 0.35

    public static func next(size: Int, took: Double, base: Double) -> Int {
        let sending = max(took - base, 0.001)
        let fits = Double(size) * pieceTime / sending
        let upper = min(size * 2, maxPiece)
        guard fits.isFinite else { return upper }
        return min(max(Int(fits), first), upper)
    }
}

public struct ExecResult: Sendable {
    public var code: Int?
    public var stdout: Data
    public var stderr: Data
    public var truncated: Bool
    public var timedOut: Bool
    public var ms: Int

    public init(json: JSONValue) {
        code = json["code"].int
        stdout = json["stdout"].string.flatMap { Data(base64Encoded: $0) } ?? Data()
        stderr = json["stderr"].string.flatMap { Data(base64Encoded: $0) } ?? Data()
        truncated = json["truncated"].bool ?? false
        timedOut = json["timed_out"].bool ?? false
        ms = json["ms"].int ?? 0
    }

    public var ok: Bool { code == 0 && !timedOut }
    public var stdoutText: String { String(decoding: stdout, as: UTF8.self) }
    public var stderrLine: String {
        String(decoding: stderr.prefix(300), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public enum TransferError: Error, CustomStringConvertible, Equatable {
    case tooBig(Int)
    case notFound(String)
    case isDirectory(String)
    case remote(String)
    case cancelled

    public var description: String {
        switch self {
        case .tooBig(let n): return L("Too large (%@, limit %@)", TransferLimits.size(n), TransferLimits.size(TransferLimits.maxBytes))
        case .notFound(let p): return L("No such file on the host: %@", p)
        case .isDirectory(let p): return L("It's a folder and can't be fetched: %@", p)
        case .remote(let s): return s
        case .cancelled: return L("Cancelled")
        }
    }
}

extension HCClient {
    /// `machine.exec`：在主机上跑一个程序（不开终端），回退出码和输出。`timeout` 秒（hc 默认 60，最多 600）
    public func exec(_ argv: [String], input: Data? = nil, env: [String: String] = [:], timeout: Double = 30) async throws -> ExecResult {
        var p: [String: JSONValue] = ["argv": .array(argv.map { .string($0) }), "timeout": .number(timeout)]
        if let input { p["input"] = .string(input.base64EncodedString()) }
        if !env.isEmpty { p["env"] = .object(env.mapValues { .string($0) }) }
        return ExecResult(json: try await call("machine.exec", .object(p), timeout: timeout + 20))
    }

    /// 本机 → 主机：把一个文件分块放到终端旁边（`terminal.put_begin/_chunk/_finish`），返回它在主机上的绝对路径。
    /// `progress(已传字节)` 每传完一块调一次（传输层线程）。任务取消时发 put_abort，主机上的半截文件会删掉
    public func putFile(terminal: String, name: String, data: Data,
                        progress: @escaping @Sendable (Int) -> Void) async throws -> String {
        guard data.count <= TransferLimits.maxBytes else { throw TransferError.tooBig(data.count) }
        let handle = (0 ..< 16).map { _ in String(format: "%02x", UInt8.random(in: 0 ... 255)) }.joined()
        _ = try await call("terminal.put_begin", ["terminal": .string(terminal), "name": .string(name),
                                                  "bytes": .number(Double(data.count)), "transfer": .string(handle)], timeout: 30)
        var off = 0
        var piece = PieceSizer.first
        var base = Double.infinity
        do {
            while off < data.count {
                if Task.isCancelled { throw TransferError.cancelled }
                let n = min(piece, data.count - off)
                let chunk = data.subdata(in: off ..< off + n)
                let t0 = Date()
                _ = try await call("terminal.put_chunk", ["transfer": .string(handle), "offset": .number(Double(off)),
                                                          "data": .string(chunk.base64EncodedString())], timeout: 60)
                let took = Date().timeIntervalSince(t0)
                off += n
                progress(off)
                base = min(base, took)
                piece = PieceSizer.next(size: n, took: took, base: base)
            }
            let r = try await call("terminal.put_finish", ["transfer": .string(handle)], timeout: 30)
            guard let path = r["path"].string else { throw TransferError.remote(L("put_finish returned no path")) }
            return path
        } catch {
            _ = try? await call("terminal.put_abort", ["transfer": .string(handle)], timeout: 10)
            throw error
        }
    }
}

// MARK: - mini 上的文件：查、读、写（machine.exec）

public struct RemoteFileInfo: Sendable, Equatable {
    public enum Kind: String, Sendable { case file, directory, missing }
    public var kind: Kind
    /// 解析后的绝对路径（`~/`、相对路径、行号后缀都处理过）
    public var path: String
    public var size: Int
    public var name: String { (path as NSString).lastPathComponent }

    public init(kind: Kind, path: String, size: Int) {
        self.kind = kind
        self.path = path
        self.size = size
    }
}

public enum RemoteFiles {
    /// 参数：$1 路径（可以是 ~/…、相对路径、带 :行号[:列号]），$2 相对路径的起点（会话的目录）。
    /// 输出一行：F<TAB>大小<TAB>绝对路径 / D<TAB>0<TAB>路径 / N<TAB>0<TAB>路径
    static let statScript = #"""
    p=$1; d=$2
    case "$p" in "~") p=$HOME ;; "~/"*) p=$HOME/${p#"~/"} ;; /*) ;; *) [ -n "$d" ] && p=$d/$p ;; esac
    one() {
      if [ -f "$1" ]; then printf 'F\t%s\t%s' "$(wc -c <"$1" | tr -d ' ')" "$1"; return 0; fi
      if [ -d "$1" ]; then printf 'D\t0\t%s' "$1"; return 0; fi
      return 1
    }
    one "$p" && exit 0
    q=$(printf '%s' "$p" | sed -E 's/(:[0-9]+){1,2}$//')
    [ "$q" != "$p" ] && one "$q" && exit 0
    printf 'N\t0\t%s' "$p"
    """#

    public static func stat(_ c: HCClient, path: String, cwd: String?) async throws -> RemoteFileInfo {
        let r = try await c.exec(["/bin/sh", "-c", statScript, "sh", path, cwd ?? ""], timeout: 15)
        guard r.ok else { throw TransferError.remote(L("Checking the file failed (exit code %@): %@", r.code.map(String.init) ?? "?", r.stderrLine)) }
        return parseStat(r.stdoutText)
    }

    public static func parseStat(_ s: String) -> RemoteFileInfo {
        let p = s.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard p.count == 3 else { return RemoteFileInfo(kind: .missing, path: s, size: 0) }
        let kind: RemoteFileInfo.Kind = p[0] == "F" ? .file : (p[0] == "D" ? .directory : .missing)
        return RemoteFileInfo(kind: kind, path: p[2], size: Int(p[1]) ?? 0)
    }

    /// 主机 → 本机：分块读，同时最多两块在路上（一块在传、下一块的请求已经发出，往返的空档不浪费）。
    /// `progress(已收字节)` 在任意线程调
    public static func read(_ c: HCClient, path: String, size: Int,
                            progress: @escaping @Sendable (Int) -> Void) async throws -> Data {
        guard size <= TransferLimits.maxBytes else { throw TransferError.tooBig(size) }
        if size == 0 { return Data() }
        var out = Data(count: size)
        var next = 0
        var got = 0
        var piece = PieceSizer.first
        var base = Double.infinity
        try await withThrowingTaskGroup(of: (Int, Data, Double).self) { group in
            func launch() {
                guard next < size else { return }
                let off = next, n = min(piece, size - off)
                next += n
                group.addTask {
                    let t0 = Date()
                    let r = try await c.exec(["/bin/sh", "-c", "tail -c +\"$2\" \"$1\" | head -c \"$3\"", "sh", path, String(off + 1), String(n)],
                                             timeout: 60)
                    guard r.ok, r.stdout.count == n else {
                        throw TransferError.remote(L("Reading %@ bytes from byte %@ failed: got %@ bytes, %@", off, n, r.stdout.count, r.stderrLine))
                    }
                    return (off, r.stdout, Date().timeIntervalSince(t0))
                }
            }
            launch()
            launch()
            while let (off, d, took) = try await group.next() {
                if Task.isCancelled { throw TransferError.cancelled }
                out.replaceSubrange(off ..< off + d.count, with: d)
                got += d.count
                progress(got)
                // 两块同时在路上时，一块的耗时里含着排在另一块后面的时间：按一半算，免得块越算越小
                base = min(base, took)
                piece = PieceSizer.next(size: d.count, took: took / 2 + base / 2, base: base)
                launch()
            }
        }
        return out
    }

    /// 本机 → 主机的一个临时文件（剪贴板图片用）：分块追加，umask 077。先清空再写
    public static func write(_ c: HCClient, path: String, data: Data, progress: @escaping @Sendable (Int) -> Void) async throws {
        guard data.count <= TransferLimits.maxBytes else { throw TransferError.tooBig(data.count) }
        let r0 = try await c.exec(["/bin/sh", "-c", "umask 077; : > \"$1\"", "sh", path], timeout: 15)
        guard r0.ok else { throw TransferError.remote(L("Creating a temporary file failed: %@", r0.stderrLine)) }
        var off = 0
        var piece = PieceSizer.first
        var base = Double.infinity
        while off < data.count {
            if Task.isCancelled { throw TransferError.cancelled }
            let n = min(piece, data.count - off)
            let t0 = Date()
            let r = try await c.exec(["/bin/sh", "-c", "cat >> \"$1\"", "sh", path], input: data.subdata(in: off ..< off + n), timeout: 60)
            guard r.ok else { throw TransferError.remote(L("Writing the temporary file failed: %@", r.stderrLine)) }
            let took = Date().timeIntervalSince(t0)
            off += n
            progress(off)
            base = min(base, took)
            piece = PieceSizer.next(size: n, took: took, base: base)
        }
    }

    public static func remove(_ c: HCClient, path: String) async {
        _ = try? await c.exec(["/bin/rm", "-f", path], timeout: 10)
    }
}

// MARK: - 终端里 ⌘ 点到的字

/// libghostty 认出来的链接（`vendor/ghostty/src/config/url.zig` 的默认正则：网址、绝对路径、./ ../ ~/ 开头的、`a/b.c` 这样的相对路径）。
/// islet 只管路径：网址交还给系统打开
public enum TerminalLink: Equatable, Sendable {
    case url(String)
    case path(String)

    public static func classify(_ raw: String) -> TerminalLink {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = s.lowercased()
        if lower.hasPrefix("file://") { return .path(URL(string: s)?.path ?? String(s.dropFirst(7))) }
        if lower.hasPrefix("file:") { return .path(String(s.dropFirst(5))) }
        // 带 `://` 的协议（http、ssh、git……）和 url.zig 里另外几个不带 `//` 的
        if s.range(of: "^[A-Za-z][A-Za-z0-9+.-]*://", options: .regularExpression) != nil { return .url(s) }
        for p in ["mailto:", "tel:", "magnet:", "news:", "ssh:"] where lower.hasPrefix(p) { return .url(s) }
        return .path(s)
    }
}

// MARK: - 剪贴板（两台电脑之间，DESIGN.md 14.2）

/// 不同步的剪贴板内容：nspasteboard.org 的三个标记（机密、临时、不是用户复制的）和 1Password 自己的标记（http://nspasteboard.org/）
public enum PasteboardPolicy {
    public static let skipTypes = [
        "org.nspasteboard.ConcealedType",
        "org.nspasteboard.TransientType",
        "org.nspasteboard.AutoGeneratedType",
        "com.agilebits.onepassword",
    ]

    /// 返回命中的那个标记（nil = 可以同步）
    public static func skipReason(types: [String]) -> String? {
        skipTypes.first { types.contains($0) }
    }
}

/// mini 剪贴板的读写脚本（osascript 的 JavaScript，主机是 macOS）。E20：SSH 会话里和 hc 核心进程里都能读写图形界面那边的剪贴板
public enum MiniClipboard {
    /// `peek`：只回 changeCount 和标记；`pull <临时文件>`：文字直接回，图片写进临时文件回路径，文件回路径列表
    static let script = #"""
    ObjC.import('AppKit');
    function run(argv) {
      var pb = $.NSPasteboard.generalPasteboard;
      var types = ObjC.deepUnwrap(pb.types) || [];
      var out = {cc: Number(pb.changeCount), types: types};
      var skip = ['org.nspasteboard.ConcealedType', 'org.nspasteboard.TransientType', 'org.nspasteboard.AutoGeneratedType', 'com.agilebits.onepassword'];
      for (var i = 0; i < skip.length; i++) { if (types.indexOf(skip[i]) >= 0) { out.skip = skip[i]; return JSON.stringify(out); } }
      if (argv[0] == 'peek') return JSON.stringify(out);
      var opts = $.NSDictionary.dictionaryWithObjectForKey(true, 'NSPasteboardURLReadingFileURLsOnlyKey');
      var urls = pb.readObjectsForClassesOptions($.NSArray.arrayWithObject($.NSURL), opts);
      if (!urls.isNil() && urls.count > 0) {
        out.files = [];
        for (var j = 0; j < urls.count; j++) out.files.push(urls.objectAtIndex(j).path.js);
      }
      var png = pb.dataForType('public.png');
      if (png.isNil()) {
        var tiff = pb.dataForType('public.tiff');
        if (!tiff.isNil()) { var rep = $.NSBitmapImageRep.imageRepWithData(tiff); if (!rep.isNil()) png = rep.representationUsingTypeProperties($.NSBitmapImageFileTypePNG, $()); }
      }
      if (!png.isNil() && png.length > 0 && !out.files) {
        png.writeToFileAtomically(argv[1], true);
        out.image = argv[1]; out.imageBytes = Number(png.length);
      }
      var s = pb.stringForType('public.utf8-plain-text');
      if (!s.isNil()) { var t = s.js; if (t.length > 1000000) { out.textTruncated = t.length; t = t.substring(0, 1000000); } out.text = t; }
      return JSON.stringify(out);
    }
    """#

    /// `image <文件>`：图片放进剪贴板；`files <路径>...`：文件放进剪贴板（Finder 里能粘贴）。都回新的 changeCount
    static let writeScript = #"""
    ObjC.import('AppKit');
    function run(argv) {
      var pb = $.NSPasteboard.generalPasteboard;
      pb.clearContents;
      if (argv[0] == 'image') {
        var d = $.NSData.dataWithContentsOfFile(argv[1]);
        if (d.isNil()) return JSON.stringify({err: 'read'});
        pb.setDataForType(d, 'public.png');
      } else {
        var arr = $.NSMutableArray.array;
        for (var i = 1; i < argv.length; i++) arr.addObject($.NSURL.fileURLWithPath(argv[i]));
        pb.writeObjects(arr);
      }
      return JSON.stringify({cc: Number(pb.changeCount)});
    }
    """#

    public struct Content: Sendable {
        public var changeCount: Int
        public var types: [String]
        public var skip: String?
        public var text: String?
        public var textTruncated: Int?
        /// 图片在 mini 上的临时文件（读完要删）
        public var imagePath: String?
        public var imageBytes: Int?
        public var files: [String]

        init(json: JSONValue) {
            changeCount = MiniClipboard.number(json["cc"]) ?? -1
            types = (json["types"].array ?? []).compactMap(\.string)
            skip = json["skip"].string
            text = json["text"].string
            textTruncated = MiniClipboard.number(json["textTruncated"])
            imagePath = json["image"].string
            imageBytes = MiniClipboard.number(json["imageBytes"])
            files = (json["files"].array ?? []).compactMap(\.string)
        }
    }

    /// JXA 把 NSInteger 桥成字符串（实测 `{"cc":"1","imageBytes":"78"}`，2026-12-19）：数字、字符串两种都认
    static func number(_ v: JSONValue) -> Int? {
        v.int ?? v.string.flatMap { Int($0) }
    }

    static func runJS(_ c: HCClient, _ js: String, _ args: [String], timeout: Double = 20) async throws -> JSONValue {
        let r = try await c.exec(["/usr/bin/osascript", "-l", "JavaScript", "-e", js] + args, timeout: timeout)
        guard r.ok else { throw TransferError.remote(L("osascript failed (exit code %@): %@", r.code.map(String.init) ?? "?", r.stderrLine)) }
        let line = r.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let v = try? JSONValue.parse(Data(line.utf8)) else { throw TransferError.remote(L("osascript returned something unreadable: %@", line.prefix(200))) }
        return v
    }

    public static func peek(_ c: HCClient) async throws -> Content {
        Content(json: try await runJS(c, script, ["peek"]))
    }

    /// 读 mini 的剪贴板。图片先写进 mini 上的临时文件，调用方再分块取回、删掉
    public static func pull(_ c: HCClient) async throws -> Content {
        let tmp = "/tmp/islet-clip-\(UUID().uuidString.prefix(8)).png"
        return Content(json: try await runJS(c, script, ["pull", tmp]))
    }

    /// 文字写进 mini 的剪贴板（pbcopy，按 UTF-8），回新的 changeCount
    public static func pushText(_ c: HCClient, _ text: String) async throws -> Int {
        let r = try await c.exec(["/bin/sh", "-c", "/usr/bin/pbcopy && /usr/bin/osascript -l JavaScript -e 'ObjC.import(\"AppKit\"); $.NSPasteboard.generalPasteboard.changeCount'"],
                                 input: Data(text.utf8), env: ["LANG": "en_US.UTF-8"], timeout: 20)
        guard r.ok else { throw TransferError.remote(L("pbcopy failed: %@", r.stderrLine)) }
        return Int(r.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
    }

    /// 图片（已经写到 mini 上的 PNG 临时文件）或文件放进 mini 的剪贴板
    public static func pushImage(_ c: HCClient, path: String) async throws -> Int {
        let v = try await runJS(c, writeScript, ["image", path])
        if let e = v["err"].string { throw TransferError.remote(L("Couldn't put the image on the clipboard: %@", e)) }
        return number(v["cc"]) ?? -1
    }

    public static func pushFiles(_ c: HCClient, paths: [String]) async throws -> Int {
        let v = try await runJS(c, writeScript, ["files"] + paths)
        return number(v["cc"]) ?? -1
    }
}

// MARK: - 发给 Claude 的那句话

public enum AttachmentText {
    /// 正文后面每个附件一行 `[图1] /绝对路径`（DESIGN.md 8.3 的格式；E1 实测 Claude 按路径读图）。
    /// 只有附件没有字时，只发这几行
    public static func compose(text: String, files: [(isImage: Bool, path: String)]) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var img = 0, doc = 0
        let lines = files.map { f -> String in
            if f.isImage { img += 1; return L("[Image %@] %@", img, f.path) }
            doc += 1
            return L("[File %@] %@", doc, f.path)
        }
        if lines.isEmpty { return t }
        return t.isEmpty ? lines.joined(separator: "\n") : t + "\n\n" + lines.joined(separator: "\n")
    }
}
