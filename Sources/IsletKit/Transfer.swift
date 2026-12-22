import Foundation

// MARK: - Step 4: transferring files between the two computers, reading and writing the host's clipboard (DESIGN.md §20)
//
// Everything uses the one hc connection (`hc connect`), no extra channels:
//   this Mac → host: `terminal.put_begin / put_chunk / put_finish` (the file goes into that terminal's own folder and is deleted with the terminal)
//   host → this Mac: `machine.exec` runs `tail -c +N | head -c M`, one piece at a time
//   host clipboard: `machine.exec` runs pbcopy / pbpaste / osascript (E20: SSH sessions and the hc core process can both access the GUI's clipboard)
// Each piece holds the line for only about 0.35 s (as next_piece in herdr-core's `put.rs`): the longest typing and output wait during a transfer.

/// Maximum file size: herdr-core's terminal.put stops at 8 MB (`put.rs` MAX_BYTES; above that put_begin returns invalid_params). Fetching has the same
/// limit: in development SSH over Tailscale measured about 13 KB/s (DESIGN.md §20.3), ten minutes for 8 MB; let Claude read larger ones there by path
public enum TransferLimits {
    public static let maxBytes = 8 << 20

    /// 「12.3 MB」「840 KB」「37 B」
    public static func size(_ n: Int) -> String {
        if n >= 1 << 20 { return String(format: "%.1f MB", Double(n) / Double(1 << 20)) }
        if n >= 1 << 10 { return String(format: "%.0f KB", Double(n) / Double(1 << 10)) }
        return "\(n) B"
    }
}

/// Size of the next piece: a copy of `next_piece` in herdr-core's `put.rs`. Time of the last piece minus the fastest round trip = real sending time;
/// from that, how much fits into about 0.35 s. At most twice the last piece and 1 MB, at least 4 KB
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
    /// `machine.exec`: runs a program on the host (no terminal), returns exit code and output. `timeout` in seconds (hc: default 60, maximum 600)
    public func exec(_ argv: [String], input: Data? = nil, env: [String: String] = [:], timeout: Double = 30) async throws -> ExecResult {
        var p: [String: JSONValue] = ["argv": .array(argv.map { .string($0) }), "timeout": .number(timeout)]
        if let input { p["input"] = .string(input.base64EncodedString()) }
        if !env.isEmpty { p["env"] = .object(env.mapValues { .string($0) }) }
        return ExecResult(json: try await call("machine.exec", .object(p), timeout: timeout + 20))
    }

    /// This Mac → host: puts a file next to the terminal in pieces (`terminal.put_begin/_chunk/_finish`), returns its absolute path on the host.
    /// `progress(bytes sent)` is called after each piece (on the transport's thread). Cancelling the task sends put_abort, deleting the partial file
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

// MARK: - Files on the host: stat, read, write (machine.exec)

public struct RemoteFileInfo: Sendable, Equatable {
    public enum Kind: String, Sendable { case file, directory, missing }
    public var kind: Kind
    /// Resolved absolute path (`~/`, relative paths and line number suffixes have been handled)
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
    /// Arguments: $1 path (may be ~/…, relative, or end in :line[:column]), $2 base for relative paths (the session's directory).
    /// Prints one line: F<TAB>size<TAB>absolute path / D<TAB>0<TAB>path / N<TAB>0<TAB>path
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

    /// Host → this Mac: reads in pieces, at most two on the way (one is arriving while the next is already requested, so the round trip isn't wasted).
    /// `progress(bytes received)` is called on any thread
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
                // With two pieces on the way, the time of one includes waiting behind the other: count half of it, or the pieces keep getting smaller
                base = min(base, took)
                piece = PieceSizer.next(size: d.count, took: took / 2 + base / 2, base: base)
                launch()
            }
        }
        return out
    }

    /// This Mac → a temporary file on the host (for clipboard images): appended in pieces, umask 077. The file is emptied first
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

// MARK: - Text ⌘-clicked in the terminal

/// Links libghostty recognises (default regex in `vendor/ghostty/src/config/url.zig`: URLs, absolute paths, ./ ../ ~/, relative paths like `a/b.c`).
/// islet only handles paths; URLs are handed back to the system to open
public enum TerminalLink: Equatable, Sendable {
    case url(String)
    case path(String)

    public static func classify(_ raw: String) -> TerminalLink {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = s.lowercased()
        if lower.hasPrefix("file://") { return .path(URL(string: s)?.path ?? String(s.dropFirst(7))) }
        if lower.hasPrefix("file:") { return .path(String(s.dropFirst(5))) }
        // Schemes with `://` (http, ssh, git…) and the few in url.zig without `//`
        if s.range(of: "^[A-Za-z][A-Za-z0-9+.-]*://", options: .regularExpression) != nil { return .url(s) }
        for p in ["mailto:", "tel:", "magnet:", "news:", "ssh:"] where lower.hasPrefix(p) { return .url(s) }
        return .path(s)
    }
}

// MARK: - Clipboard (between the two computers, DESIGN.md §14.2)

/// Content that isn't synced: three nspasteboard.org markers (concealed, transient, not copied by the user), 1Password's own (http://nspasteboard.org/)
public enum PasteboardPolicy {
    public static let skipTypes = [
        "org.nspasteboard.ConcealedType",
        "org.nspasteboard.TransientType",
        "org.nspasteboard.AutoGeneratedType",
        "com.agilebits.onepassword",
    ]

    /// Returns the marker that matched (nil = may be synced)
    public static func skipReason(types: [String]) -> String? {
        skipTypes.first { types.contains($0) }
    }
}

/// Scripts to read and write the host's clipboard (osascript JavaScript; the host is macOS). E20: works in SSH sessions and in the hc core process
public enum MiniClipboard {
    /// `peek`: only changeCount and markers; `pull <temp file>`: text directly, an image via the temp file (returns its path), files as a path list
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

    /// `image <file>`: puts an image on the clipboard; `files <path>...`: puts files on it (can be pasted in Finder). Both return the new changeCount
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
        /// Temporary file with the image on the host (delete after reading)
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

    /// JXA bridges NSInteger to a string (tested: `{"cc":"1","imageBytes":"78"}`, 2026-12-19): accept both numbers and strings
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

    /// Reads the host's clipboard. An image is first written to a temporary file on the host; the caller then fetches it in pieces and deletes it
    public static func pull(_ c: HCClient) async throws -> Content {
        let tmp = "/tmp/islet-clip-\(UUID().uuidString.prefix(8)).png"
        return Content(json: try await runJS(c, script, ["pull", tmp]))
    }

    /// Writes text to the host's clipboard (pbcopy, as UTF-8), returns the new changeCount
    public static func pushText(_ c: HCClient, _ text: String) async throws -> Int {
        let r = try await c.exec(["/bin/sh", "-c", "/usr/bin/pbcopy && /usr/bin/osascript -l JavaScript -e 'ObjC.import(\"AppKit\"); $.NSPasteboard.generalPasteboard.changeCount'"],
                                 input: Data(text.utf8), env: ["LANG": "en_US.UTF-8"], timeout: 20)
        guard r.ok else { throw TransferError.remote(L("pbcopy failed: %@", r.stderrLine)) }
        return Int(r.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
    }

    /// Puts an image (a temporary PNG already written to the host) or files on the host's clipboard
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

// MARK: - The message sent to Claude

public enum AttachmentText {
    /// After the text, one line per attachment: `[Image 1] /absolute/path` (the format in DESIGN.md §8.3; tested in E1: Claude reads images by path).
    /// With attachments but no text, only these lines are sent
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
