import AppKit
import CryptoKit
import IsletKit
import Quartz
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Step 4: moving files and clipboard contents between the two Macs (DESIGN.md §14 and §20)
//
// This Mac → host: ⌘V, drops, + menu (files, screenshot) → attachment → terminal.put in chunks, next to that session's terminal → host path goes into the message.
// Host → this Mac: ⌘-click a path in the terminal or type one in ⌘K → read in chunks via machine.exec → preview (Quick Look), save here, drag to Finder.
// Clipboard: ⌘C in the terminal and OSC 52 go to this Mac's clipboard; two explicit shortcuts push to and pull from the host; auto sync is off by default.

/// For the terminal view and the composer to find the model (they are AppKit views and can't get SwiftUI's ObservedObject)
enum Step4Bridge {
    static weak var model: AppModel?
}

/// This Mac's clipboard. `--dev-pasteboard NAME`: tests use a separate named pasteboard (`NSPasteboard(name:)`) and leave the system clipboard alone
enum LocalClip {
    static let testName = DevArgs.value("--dev-pasteboard")

    static var board: NSPasteboard {
        if let n = testName { return NSPasteboard(name: NSPasteboard.Name("local.islet.test." + n)) }
        return .general
    }

    static var label: String { testName.map { "测试剪贴板 local.islet.test.\($0)" } ?? "系统剪贴板" }  // l10n-ignore: log only
    static func types() -> [String] { (board.types ?? []).map(\.rawValue) }

    @discardableResult
    static func setText(_ s: String) -> Int {
        let b = board
        b.clearContents()
        b.setString(s, forType: .string)
        return b.changeCount
    }

    @discardableResult
    static func setImage(png: Data) -> Int {
        let b = board
        b.clearContents()
        b.setData(png, forType: .png)
        return b.changeCount
    }

    @discardableResult
    static func setFiles(_ urls: [URL]) -> Int {
        let b = board
        b.clearContents()
        b.writeObjects(urls as [NSURL])
        return b.changeCount
    }

    /// Logs the start of the content only in development (test pasteboard); otherwise just the character count, so the user's clipboard never gets logged
    static func preview(_ s: String) -> String {
        guard testName != nil else { return "" }
        let one = s.replacingOccurrences(of: "\n", with: "⏎")
        return "，开头：" + String(one.prefix(40))  // l10n-ignore: log only
    }
}

/// What is on the clipboard or in a drag. Order: files → image only (or the text is just a URL) → text → image.
/// Sources with both text and an image, such as Excel or web pages, count as text
enum PasteContent {
    case files([URL])
    case image(Data, ext: String)
    case text(String)

    static func read(_ pb: NSPasteboard) -> PasteContent? {
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            return .files(urls)
        }
        let s = pb.string(forType: .string) ?? ""
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        let urlOnly = !t.isEmpty && !t.contains(where: \.isWhitespace) && (URL(string: t)?.scheme.map { !$0.isEmpty } ?? false)
        if t.isEmpty || urlOnly, let img = image(pb) { return .image(img.0, ext: img.1) }
        if !s.isEmpty { return .text(s) }
        return nil
    }

    static func image(_ pb: NSPasteboard) -> (Data, String)? {
        if let d = pb.data(forType: .png) { return (d, "png") }
        if let d = pb.data(forType: NSPasteboard.PasteboardType(UTType.jpeg.identifier)) { return (d, "jpg") }
        if let d = pb.data(forType: .tiff), let rep = NSBitmapImageRep(data: d), let png = rep.representation(using: .png, properties: [:]) {
            return (png, "png")
        }
        return nil
    }

    var summary: String {
        switch self {
        case .files(let u): return "\(u.count) 个文件"  // l10n-ignore: log only
        case .image(let d, let e): return "图片 \(e) \(TransferLimits.size(d.count))"  // l10n-ignore: log only
        case .text(let s): return "文字 \(s.count) 字"  // l10n-ignore: log only
        }
    }
}

enum Step4Drop {
    static let types: [NSPasteboard.PasteboardType] = [.fileURL, .png, .tiff, NSPasteboard.PasteboardType(UTType.jpeg.identifier), .string]

    static func accepts(_ pb: NSPasteboard) -> Bool { PasteContent.read(pb) != nil }

    /// Files and images only (text dragged into the composer is handled by the text view itself)
    static func hasFileOrImage(_ pb: NSPasteboard) -> Bool {
        switch PasteContent.read(pb) {
        case .files?, .image?: return true
        default: return false
        }
    }
}

/// One attachment (this Mac → host). Its data is only in memory (dropped once uploaded); only the host path is saved (TrayFile)
struct Attachment: Identifiable, Equatable {
    enum State: Equatable {
        /// In the New Session pane: uploads once the session is open
        case waiting
        case queued
        case uploading(Int)
        case done(String)
        case failed(String)
        /// Over the limit: stopped before uploading
        case tooBig
    }

    let id: UUID
    var address: String
    var name: String
    var size: Int
    var isImage: Bool
    var state: State
    var thumb: NSImage?
    /// Pasted or dropped during passthrough: when uploaded, the path is pasted into the terminal instead of staying in the composer
    var intoTerminal = false
    var added = Date()

    static func == (a: Attachment, b: Attachment) -> Bool {
        a.id == b.id && a.address == b.address && a.name == b.name && a.state == b.state && a.intoTerminal == b.intoTerminal
    }

    var remotePath: String? {
        if case .done(let p) = state { return p }
        return nil
    }

    var pending: Bool {
        switch state {
        case .waiting, .queued, .uploading: return true
        default: return false
        }
    }

    var progress: Double {
        switch state {
        case .uploading(let n): return size > 0 ? min(1, Double(n) / Double(size)) : 0
        case .done: return 1
        default: return 0
        }
    }

    var problem: String? {
        switch state {
        case .failed(let m): return m
        case .tooBig: return L("Over %@; not uploaded", TransferLimits.size(TransferLimits.maxBytes))
        default: return nil
        }
    }
}

/// One file fetched from the host (host → this Mac), kept in this Mac's temporary directory (tmp in the container when sandboxed)
struct FetchedFile: Identifiable, Equatable {
    enum State: Equatable {
        case checking
        case loading(Int)
        case done(URL)
        case failed(String)
    }

    let id = UUID()
    var remote: String
    var name: String
    var size = 0
    var state: State = .checking
    var md5: String?
    /// Fetched by ⌘-clicking a path: opens the preview when done, if the app is in front
    var preview = false
}

/// Step 4 state that isn't published to the UI (upload queue, timers, clipboard change counts)
final class Step4Center {
    /// Attachment data (deleted once uploaded)
    var payload: [UUID: Data] = [:]
    /// Upload order (first added, first uploaded)
    var order: [UUID] = []
    var uploading: UUID?
    var task: Task<Void, Never>?
    var autoTimer: Timer?
    var autoTick = 0
    /// Last change count seen on this Mac's clipboard, and the count after islet wrote what it pulled from the host (auto sync doesn't push that back)
    var lastLocalCC = -1
    var ownLocalCC = -1
    /// Last change count seen on the host's clipboard, and the count after islet itself pushed to it (auto sync doesn't pull that back)
    var lastMiniCC = -1
    var ownMiniCC = -1
    var clipBusy = false
    var dragging: String?
    let quickLook = QuickLookSource()
}

/// Data source for Quick Look (one file at a time)
final class QuickLookSource: NSObject, QLPreviewPanelDataSource {
    var url: URL?

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { url == nil ? 0 : 1 }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        AppLog.write("预览：Quick Look 取了第 \(index) 项 \(url?.lastPathComponent ?? "无")")
        return url as NSURL?
    }
}

extension AppModel {
    static let clipAutoKey = "islet.clipAutoSync"
    /// The screenshot permission note was seen and “take it, let the system ask” was chosen: don't show the note first again
    static let screenGuideKey = "islet.screenGuideSeen"
    /// The host's name (for menus and hints; “Host” when not connected)
    var hostLabel: String { mode == .real ? (host?.name ?? L("Host")) : L("Host") }

    func setupStep4() {
        Step4Bridge.model = self
        if LocalClip.testName != nil { AppLog.write("开发：本机剪贴板改用\(LocalClip.label)（不碰系统剪贴板）") }
        if let v = DevArgs.value("--dev-clip-auto") {
            AppLog.write("开发：剪贴板自动同步按参数设成 \(v)（不存进设置）")
            DispatchQueue.main.async { self.setClipAutoSync(v == "on", persist: false) }
        } else {
            AppLog.write("剪贴板自动同步：\(clipAutoSync ? "开" : "关")（设置里的值，默认关）")
            if clipAutoSync { DispatchQueue.main.async { self.setClipAutoSync(true, persist: false) } }
        }
    }

    /// Feedback spot in the title strip: flashes in the pane that shows this session
    func flashAddr(_ addr: String, _ text: String) {
        flash(layout.pane(showing: addr) ?? layout.focus, text)
    }

    // MARK: Attachments: adding

    /// Files (dropped, pasted, chosen, screenshots). Folders aren't uploaded; files over the limit are stopped before uploading
    func attach(urls: [URL], to addr: String, intoTerminal: Bool = false, via: String) {
        for u in urls {
            let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentTypeKey])
            let name = u.lastPathComponent
            if v?.isDirectory == true {
                notes[addr] = L("Folders aren't uploaded (%@): put it on that Mac and tell Claude the path", name)
                AppLog.write("附件：\(addr) \(via) 的 \(name) 是文件夹，不传")
                continue
            }
            let size = v?.fileSize ?? 0
            let isImage = v?.contentType?.conforms(to: .image) ?? false
            var a = Attachment(id: UUID(), address: addr, name: name, size: size, isImage: isImage, state: .queued, intoTerminal: intoTerminal)
            if size > TransferLimits.maxBytes {
                a.state = .tooBig
                AppLog.write("附件：\(addr) \(via) 的 \(name) 有 \(TransferLimits.size(size))，超过上限 \(TransferLimits.size(TransferLimits.maxBytes))，传之前就拦下，不读不传")
            } else if let d = try? Data(contentsOf: u) {
                a.size = d.count
                step4.payload[a.id] = d
                if isImage { a.thumb = NSImage(data: d) }
            } else {
                a.state = .failed(L("Can't read this file"))
                AppLog.write("附件：\(addr) \(via) 的 \(name) 读不了")
            }
            add(a, via: via)
        }
        pumpUploads()
    }

    /// Image data from the clipboard or a drag
    func attach(image data: Data, ext: String, to addr: String, intoTerminal: Bool = false, via: String) {
        let f = DateFormatter()
        f.dateFormat = "HHmmss"
        let n = (attachments[addr] ?? []).count + 1
        var a = Attachment(id: UUID(), address: addr, name: "pasted-\(f.string(from: Date()))-\(n).\(ext)", size: data.count,
                           isImage: true, state: .queued, intoTerminal: intoTerminal)
        if data.count > TransferLimits.maxBytes {
            a.state = .tooBig
            AppLog.write("附件：\(addr) \(via) 的图片有 \(TransferLimits.size(data.count))，超过上限，不传")
        } else {
            step4.payload[a.id] = data
            a.thumb = NSImage(data: data)
        }
        add(a, via: via)
        pumpUploads()
    }

    private func add(_ a: Attachment, via: String) {
        var a = a
        if a.address == Self.newSessionField, a.state == .queued { a.state = .waiting }
        uploads[a.id] = a
        attachments[a.address, default: []].append(a.id)
        if a.pending { step4.order.append(a.id) }
        notes[a.address] = nil
        AppLog.write("附件：\(a.address) 经\(via)加了 \(a.name)（\(TransferLimits.size(a.size))\(a.isImage ? "，图片" : "")\(a.intoTerminal ? "，传完粘进终端" : "")）状态 \(Self.describe(a.state))")
    }

    static func describe(_ s: Attachment.State) -> String {
        switch s {
        case .waiting: return "等会话开好"  // l10n-ignore: log only
        case .queued: return "排队"  // l10n-ignore: log only
        case .uploading(let n): return "在传 \(n) 字节"  // l10n-ignore: log only
        case .done(let p): return "传好 \(p)"  // l10n-ignore: log only
        case .failed(let m): return "失败：\(m)"  // l10n-ignore: log only
        case .tooBig: return "太大"  // l10n-ignore: log only
        }
    }

    /// ×: removes an attachment (stops it if it is uploading; put_abort deletes the partial file on the host)
    func removeAttachment(_ id: UUID) {
        guard let a = uploads[id] else { return }
        if step4.uploading == id {
            step4.task?.cancel()
            AppLog.write("附件：\(a.name) 在传，停下")
        }
        uploads[id] = nil
        step4.payload[id] = nil
        step4.order.removeAll { $0 == id }
        for k in attachments.keys { attachments[k]?.removeAll { $0 == id } }
        attachments = attachments.filter { !$0.value.isEmpty }
        AppLog.write("附件：\(a.address) 删掉 \(a.name)")
    }

    /// ↻: uploads a failed one again (only if its data is still in memory)
    func retryAttachment(_ id: UUID) {
        guard var a = uploads[id], case .failed = a.state else { return }
        guard step4.payload[id] != nil else {
            notes[a.address] = L("The data for %@ is gone; remove it and add it again", a.name)
            return
        }
        a.state = a.address == Self.newSessionField ? .waiting : .queued
        uploads[id] = a
        if !step4.order.contains(id) { step4.order.append(id) }
        AppLog.write("附件：\(a.name) 重传")
        pumpUploads()
    }

    // MARK: Attachments: uploading (one at a time, first added goes first)

    func pumpUploads() {
        guard mode == .real, step4.uploading == nil, let b = backend, b.isOnline, let c = b.client else { return }
        step4.order.removeAll { uploads[$0]?.pending != true }
        // herdr-core on the host doesn't support chunked upload: mark everything in the queue as failed and say why (host capability check from step 5)
        if let why = hostCaps.uploadBlock {
            for id in step4.order where uploads[id]?.state == .queued {
                uploads[id]?.state = .failed(why)
                AppLog.write("附件：\(uploads[id]?.name ?? "?") 传不了：\(why)")
            }
            step4.order.removeAll { uploads[$0]?.pending != true }
            return
        }
        guard let id = step4.order.first(where: { uploads[$0]?.state == .queued && b.isLive(uploads[$0]!.address) }),
              let a = uploads[id], let data = step4.payload[id] else { return }
        step4.uploading = id
        uploads[id]?.state = .uploading(0)
        let t0 = Date()
        AppLog.write("上传开始：\(a.name)（\(TransferLimits.size(data.count))）→ \(a.address)")
        step4.task = Task { [weak self] in
            do {
                let path = try await c.putFile(terminal: a.address, name: a.name, data: data) { n in
                    DispatchQueue.main.async {
                        guard let self, case .uploading = self.uploads[id]?.state else { return }
                        self.uploads[id]?.state = .uploading(n)
                    }
                }
                let ms = Date().timeIntervalSince(t0) * 1000
                await MainActor.run { self?.uploadDone(id, path: path, ms: ms) }
            } catch {
                await MainActor.run { self?.uploadFailed(id, error) }
            }
        }
    }

    private func uploadDone(_ id: UUID, path: String, ms: Double) {
        step4.uploading = nil
        step4.task = nil
        step4.order.removeAll { $0 == id }
        let data = step4.payload.removeValue(forKey: id)
        guard var a = uploads[id] else {
            AppLog.write("上传完了，但附件已经删掉：\(path)")
            pumpUploads()
            return
        }
        a.state = .done(path)
        uploads[id] = a
        let n = data?.count ?? a.size
        AppLog.write(String(format: "上传完：%@ → %@，%@，%.0f ms，%.0f KB/s", a.name, path, TransferLimits.size(n), ms,
                            ms > 0 ? Double(n) / 1024 / (ms / 1000) : 0))
        // The stashed message waiting for it: fill in the host path
        var touched = Set<String>()
        for (addr, items) in tray {
            for (i, it) in items.enumerated() {
                guard let k = it.files?.firstIndex(where: { $0.id == id }) else { continue }
                tray[addr]?[i].files?[k].remotePath = path
                touched.insert(addr)
            }
        }
        if !touched.isEmpty { scheduleStoreSave() }
        if a.intoTerminal {
            // Pasted during passthrough: paste the path into the terminal (marked as typed by a person), don't keep it in the composer
            if let b = backend?.boxes[a.address], let v = b.termView {
                b.markKey()
                MainActor.assumeIsolated { _ = v.paste(text: path + " ") }
                AppLog.write("附件：直通里粘贴的 \(a.name) 传好了，路径粘进终端 \(a.address)")
            }
            for k in attachments.keys { attachments[k]?.removeAll { $0 == id } }
            attachments = attachments.filter { !$0.value.isEmpty }
            uploads[id] = nil
        }
        for addr in touched { trayFilesUpdated(addr) }
        pumpUploads()
    }

    private func uploadFailed(_ id: UUID, _ error: Error) {
        step4.uploading = nil
        step4.task = nil
        let cancelled = (error as? TransferError) == .cancelled || error is CancellationError
        if var a = uploads[id] {
            if cancelled {
                a.state = .queued
            } else {
                a.state = .failed("\(error)")
                for (addr, items) in tray {
                    for (i, it) in items.enumerated() {
                        guard let k = it.files?.firstIndex(where: { $0.id == id }) else { continue }
                        tray[addr]?[i].files?[k].problem = L("Upload failed: %@", error)
                    }
                }
            }
            uploads[id] = a
            AppLog.write("上传\(cancelled ? "停了" : "失败")：\(a.name) → \(a.address)：\(error)")
        } else {
            AppLog.write("上传停了（附件已删）：\(error)")
        }
        pumpUploads()
    }

    // MARK: Attachments: sending

    /// Return in the composer with attachments: all uploaded → append their paths to the text and send; if not → stash both, send when uploaded
    func sendWithAttachments(_ id: String) {
        let atts = (attachments[id] ?? []).compactMap { uploads[$0] }
        let bad = atts.filter { $0.problem != nil }
        if !bad.isEmpty {
            notes[id] = L("Attachments not uploaded: %@. Click ↻ to retry failed ones, × to remove ones that are too big", bad.count)
            AppLog.write("发送带附件：\(id) 有 \(bad.count) 个附件有问题（\(bad.map { "\($0.name)：\($0.problem ?? "")" })），不发")
            return
        }
        let text = drafts[id] ?? ""
        if atts.allSatisfy({ $0.remotePath != nil }) {
            let composed = AttachmentText.compose(text: text, files: atts.map { ($0.isImage, $0.remotePath!) })
            for a in atts { uploads[a.id] = nil }
            attachments[id] = nil
            AppLog.write("发送带附件：\(id) 正文 \(text.count) 字、附件 \(atts.count) 个（\(atts.map { $0.remotePath! })）")
            // The whole message goes through the draft and the usual send path: it still gets stashed offline or during an approval, and “Cancel” can bring it back
            drafts[id] = composed
            backend?.send(id, composed)
            return
        }
        var item = TrayItem(text: text, reason: .attachments, statusMs: backend?.statusMs(id), autoUntil: Date().addingTimeInterval(600))
        item.files = atts.map { TrayFile(id: $0.id, name: $0.name, isImage: $0.isImage, remotePath: $0.remotePath) }
        tray[id, default: []].append(item)
        drafts[id] = ""
        attachments[id] = nil
        notes[id] = L("Attachments still uploading: this message goes to the stash and sends when they finish")
        AppLog.write("暂存：\(id) 原因 附件没传完，\(text.count) 字、附件 \(atts.count) 个（传好 \(atts.filter { $0.remotePath != nil }.count) 个），10 分钟内传完自动发")
        scheduleStoreSave()
    }

    /// Sends a stashed message once its attachments are uploaded (reason “Attachments uploading”: at any time; a new session's first message: once it is idle)
    func trayFilesUpdated(_ addr: String) {
        for it in tray[addr] ?? [] where !it.fileList.isEmpty && it.filesReady {
            guard let until = it.autoUntil else { continue }
            if Date() > until {
                if let i = tray[addr]?.firstIndex(where: { $0.id == it.id }) { tray[addr]?[i].autoUntil = nil }
                notes[addr] = L("Attachments uploaded; this message is still in the stash. Click “Send”")
                continue
            }
            switch it.reason {
            case .attachments:
                traySend(addr, it.id, auto: true)
            case .notReady:
                if backend?.isIdle(addr) == true { traySend(addr, it.id, auto: true) }
            default:
                break
            }
        }
    }

    /// Builds the full message to send from a stashed text and its attachments. nil while some attachments aren't uploaded
    func trayComposed(_ it: TrayItem) -> String? {
        guard it.filesReady else { return nil }
        return AttachmentText.compose(text: it.text, files: it.fileList.map { ($0.isImage, $0.remotePath!) })
    }

    /// Moves a stashed message back to the composer: text to the draft, attachments to the attachment bar (uploaded ones by host path, the rest keep uploading)
    func restoreTrayFiles(_ addr: String, _ files: [TrayFile]) {
        var lost = 0
        for f in files {
            if uploads[f.id] != nil {
                attachments[addr, default: []].append(f.id)
            } else if let p = f.remotePath {
                let a = Attachment(id: f.id, address: addr, name: f.name, size: 0, isImage: f.isImage, state: .done(p))
                uploads[f.id] = a
                attachments[addr, default: []].append(f.id)
            } else {
                lost += 1
            }
        }
        if lost > 0 { notes[addr] = L("Attachments not uploaded: %@ (unfinished when the app restarted). Add them again", lost) }
    }

    /// A stashed message is deleted: stop its attachments that are still uploading too (those not in any composer)
    func dropTrayFiles(_ files: [TrayFile]) {
        let inComposer = Set(attachments.values.flatMap { $0 })
        for f in files where uploads[f.id] != nil && !inComposer.contains(f.id) {
            removeAttachment(f.id)
        }
    }

    /// After loading saved data: stashed attachments with no host path that aren't uploading are marked “Unfinished when the app restarted”
    func markLostTrayFiles() {
        for (addr, items) in tray {
            for (i, it) in items.enumerated() {
                for (k, f) in it.fileList.enumerated() where f.remotePath == nil && uploads[f.id] == nil && f.problem == nil {
                    tray[addr]?[i].files?[k].problem = L("Unfinished when the app restarted")
                }
            }
        }
    }

    /// The new session is open: the attachments in the New Session pane now belong to it and start uploading
    func moveNewSessionAttachments(to addr: String) -> [TrayFile] {
        let ids = attachments.removeValue(forKey: Self.newSessionField) ?? []
        var files: [TrayFile] = []
        for id in ids {
            guard var a = uploads[id] else { continue }
            a.address = addr
            if a.state == .waiting { a.state = .queued }
            uploads[id] = a
            files.append(TrayFile(id: a.id, name: a.name, isImage: a.isImage, remotePath: a.remotePath, problem: a.problem))
        }
        if !ids.isEmpty { AppLog.write("新建会话：\(ids.count) 个附件改成 \(addr) 的，开好就传，传完跟第一句一起发") }
        DispatchQueue.main.async { self.pumpUploads() }
        return files
    }

    // MARK: Paste, drag and drop

    /// ⌘V in the composer: text goes in as usual (marked as pasted, so a single `/` doesn't start passthrough); images and files become attachments
    func pasteInComposer(_ addr: String, _ tv: ComposerTextView) {
        guard let c = PasteContent.read(LocalClip.board) else {
            AppLog.write("粘贴：\(addr) \(LocalClip.label)是空的（类型 \(LocalClip.types())）")
            return
        }
        AppLog.write("粘贴：\(addr) 输入框，\(LocalClip.label)里是\(c.summary)")
        switch c {
        case .text(let s): tv.insertPasted(s)
        case .image(let d, let e): attach(image: d, ext: e, to: addr, via: "粘贴")
        case .files(let u): attach(urls: u, to: addr, via: "粘贴")
        }
    }

    /// ⌘V with focus in the terminal: in passthrough text is pasted there, images and files as paths once uploaded; otherwise it goes to this pane's composer
    func pasteInTerminal(_ addr: String, passthrough: Bool) {
        guard let c = PasteContent.read(LocalClip.board) else {
            AppLog.write("粘贴：\(addr) \(LocalClip.label)是空的")
            return
        }
        AppLog.write("粘贴：\(addr) 终端\(passthrough ? "（直通）" : "（不在直通，交给输入框）")，\(LocalClip.label)里是\(c.summary)")
        switch c {
        case .text(let s):
            if passthrough, let b = backend?.boxes[addr], let v = b.termView {
                b.markKey()
                MainActor.assumeIsolated { _ = v.paste(text: s) }
            } else {
                MainActor.assumeIsolated {
                    if let tv = ComposerField.field(for: addr) as? ComposerTextView, let w = tv.window {
                        w.makeFirstResponder(tv)
                        tv.insertPasted(s)
                    } else {
                        drafts[addr] = (drafts[addr] ?? "") + s
                    }
                }
            }
        case .image(let d, let e): attach(image: d, ext: e, to: addr, intoTerminal: passthrough, via: "粘贴")
        case .files(let u): attach(urls: u, to: addr, intoTerminal: passthrough, via: "粘贴")
        }
    }

    /// Dragging over a pane: the title strip says where it goes when released
    func dragEntered(_ pb: NSPasteboard, on addr: String) -> NSDragOperation {
        guard let c = PasteContent.read(pb) else { return [] }
        if step4.dragging != addr {
            step4.dragging = addr
            let name = sessions.first { $0.id == addr }?.name ?? addr
            if let p = layout.pane(showing: addr) { paneFeedback[p] = L("Release to attach to the message for %@", name) }
            AppLog.write("拖进 \(addr)：\(c.summary)")
        }
        return .copy
    }

    func dragExited(_ addr: String) {
        guard step4.dragging == addr else { return }
        step4.dragging = nil
        let name = sessions.first { $0.id == addr }?.name ?? addr
        if let p = layout.pane(showing: addr), paneFeedback[p] == L("Release to attach to the message for %@", name) { paneFeedback[p] = nil }
    }

    /// Drop: files and images attach to this pane (in passthrough: into the terminal once uploaded); text goes into the composer (in passthrough: the terminal)
    @discardableResult
    func dropped(_ pb: NSPasteboard, on addr: String, passthrough: Bool) -> Bool {
        dragExited(addr)
        guard let c = PasteContent.read(pb) else { return false }
        AppLog.write("拖放：\(addr)\(passthrough ? "（直通）" : "")，\(c.summary)")
        switch c {
        case .files(let u): attach(urls: u, to: addr, intoTerminal: passthrough, via: "拖放")
        case .image(let d, let e): attach(image: d, ext: e, to: addr, intoTerminal: passthrough, via: "拖放")
        case .text(let s):
            if passthrough, let b = backend?.boxes[addr], let v = b.termView {
                b.markKey()
                MainActor.assumeIsolated { _ = v.paste(text: s) }
            } else {
                drafts[addr] = (drafts[addr] ?? "") + s
            }
        }
        return true
    }

    // MARK: + menu: choose files, screenshot

    func chooseFiles(for addr: String) {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = false
        p.canChooseFiles = true
        p.message = L("Choose files to send to Claude (up to %@ each)", TransferLimits.size(TransferLimits.maxBytes))
        p.begin { [weak self] r in
            guard r == .OK else { return }
            self?.attach(urls: p.urls, to: addr, via: "选文件")
        }
    }

    /// System screenshot (`screencapture -i`, drag a region, Esc cancels). The picture becomes an attachment
    func screenshot(for addr: String, region: String? = nil, skipGuide: Bool = false) {
        // First region screenshot without screen recording permission: explain first (DESIGN.md §21). The preflight doesn't show the system prompt
        if region == nil, !skipGuide, !CGPreflightScreenCaptureAccess(), !UserDefaults.standard.bool(forKey: Self.screenGuideKey) {
            screenCaptureGuide = ScreenCaptureGuide(target: addr, region: nil)
            AppLog.write("截图：录屏权限预检 false，先显示权限说明")
            return
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("islet-shot", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.dateFormat = "HHmmss"
        let url = dir.appendingPathComponent("screenshot-\(f.string(from: Date())).png")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = (region.map { ["-x", "-R" + $0] } ?? ["-i", "-x"]) + [url.path]
        p.terminationHandler = { proc in
            DispatchQueue.main.async { [weak self] in
                let ok = FileManager.default.fileExists(atPath: url.path)
                AppLog.write("截图：screencapture 退出码 \(proc.terminationStatus)，\(ok ? "截到了 \(url.lastPathComponent)" : "没有图（取消了或没有录屏权限）")")
                if ok { self?.attach(urls: [url], to: addr, via: "截图") }
            }
        }
        do {
            try p.run()
            AppLog.write("截图：起了 screencapture \(p.arguments?.joined(separator: " ") ?? "")，录屏权限预检 \(CGPreflightScreenCaptureAccess())")
        } catch {
            notes[addr] = L("Couldn't start screenshot: %@", error)
            AppLog.write("截图：起不来 \(error)")
        }
    }

    // MARK: Copying: terminal selection, OSC 52, last reply

    func terminalCopied(_ addr: String, _ text: String) {
        LocalClip.setText(text)
        AppLog.write("终端复制：\(addr) 选中的 \(text.count) 字 → \(LocalClip.label)\(LocalClip.preview(text))")
        flashAddr(addr, "COPIED \(text.count) CHARS")
    }

    /// OSC 52 from a remote program (Claude's /copy and others); herdr-core passes it on as is, and libghostty asks islet (clipboard-write = ask)
    func osc52Write(_ addr: String, _ text: String) {
        // Only accept it from sessions shown in a pane: a session in the background (its box is still attached) can send OSC 52 too,
        // and could overwrite what you just copied at any time (logs/step4/D-app.log: after switching away, islet5-osc kept writing every 4 seconds)
        guard layout.pane(showing: addr) != nil else {
            AppLog.write("OSC 52：\(addr) 没在格子里显示，不写本机剪贴板（\(text.count) 字）")
            return
        }
        LocalClip.setText(text)
        AppLog.write("OSC 52：\(addr) 写本机剪贴板 \(text.count) 字（\(text.utf8.count) 字节）→ \(LocalClip.label)\(LocalClip.preview(text))")
        flashAddr(addr, "COPIED \(text.count) CHARS")
    }

    func copyLastReply(_ addr: String? = nil) {
        let a = addr ?? selection
        guard mode == .real, !a.isEmpty, let src = backend?.lastReplySource(a) else {
            if !(addr ?? selection).isEmpty { notes[a] = L("Can't read the conversation right now (not connected, or the stats helper isn't running)") }
            return
        }
        let t0 = Date()
        Task { [weak self] in
            do {
                let r = try await src.0.lastReply(pid: src.1)
                await MainActor.run {
                    LocalClip.setText(r.text)
                    AppLog.write(String(format: "复制最后一条回复：%@ %d 字（%@）→ %@，%.0f ms%@", a, r.text.count, r.at, LocalClip.label,
                                        Date().timeIntervalSince(t0) * 1000, LocalClip.preview(r.text)))
                    self?.flashAddr(a, "COPIED LAST REPLY · \(r.text.count) CHARS")
                }
            } catch {
                await MainActor.run {
                    self?.notes[a] = L("Couldn't copy the last reply: %@", error)
                    AppLog.write("复制最后一条回复：\(a) 失败 \(error)")
                }
            }
        }
    }

    // MARK: Fetching (host → this Mac)

    /// islet finds the text under a ⌘-click itself (x, y in terminal view points, y from the top). Paths are fetched, URLs opened by the system; false = neither
    func cmdClickTerminal(_ addr: String, x: CGFloat, yFromTop: CGFloat) -> Bool {
        guard mode == .real, let b = backend?.boxes[addr], cellSize.width > 0, cellSize.height > 0 else { return false }
        // The terminal has 16×12 points of padding (window-padding in GhosttyLook.controller)
        let col = Int(((x - 16) / cellSize.width).rounded(.down))
        let row = Int(((yFromTop - 12) / cellSize.height).rounded(.down))
        guard let t = b.token(row: row, col: col) else { return false }
        switch TerminalLink.classify(t) {
        case .path(let p):
            // Only what looks like a path: contains / or starts with ~ (a single word doesn't count)
            guard p.contains("/") || p.hasPrefix("~") else { return false }
            AppLog.write("⌘ 点：\(addr) 第 \(row + 1) 行第 \(col + 1) 格是路径 \(p)（islet 按画面上的字认）")
            openTerminalPath(addr, p)
            return true
        case .url(let u):
            guard let url = URL(string: u), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return false }
            AppLog.write("⌘ 点：\(addr) 第 \(row + 1) 行第 \(col + 1) 格是网址，交给系统打开 \(u.prefix(200))")
            NSWorkspace.shared.open(url)
            return true
        }
    }

    /// ⌘-click on a path in the terminal
    func openTerminalPath(_ addr: String, _ path: String) {
        AppLog.write("⌘ 点了路径：\(addr) \(path)")
        fetch(path, from: addr, preview: true)
    }

    /// Fetches one file by path (relative paths start from this session's directory). Folders and files over the limit aren't fetched
    func fetch(_ raw: String, from addr: String?, preview: Bool = false) {
        let path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return }
        guard mode == .real, let b = backend, b.isOnline, let c = b.client else {
            if let addr { notes[addr] = L("Not connected to the host, so %@ can't be fetched: once connected, type the path in ⌘K again", path) }
            return
        }
        if let why = hostCaps.fetchBlock {
            if let addr { notes[addr] = why }
            AppLog.write("取回：\(path) 不取，主机不支持：\(why)")
            return
        }
        let cwd = addr.flatMap { a in sessions.first { $0.id == a }?.cwd }
        let f = FetchedFile(remote: path, name: (path as NSString).lastPathComponent, preview: preview)
        fetched.insert(f, at: 0)
        if fetched.count > 6 { fetched.removeLast(fetched.count - 6) }
        let id = f.id
        let t0 = Date()
        AppLog.write("取回：\(path)（相对路径按 \(cwd ?? "无") 算）")
        func set(_ change: @escaping (inout FetchedFile) -> Void) {
            DispatchQueue.main.async { [weak self] in
                guard let self, let i = self.fetched.firstIndex(where: { $0.id == id }) else { return }
                change(&self.fetched[i])
            }
        }
        Task { [weak self] in
            do {
                let info = try await RemoteFiles.stat(c, path: path, cwd: cwd)
                switch info.kind {
                case .missing:
                    set { $0.state = .failed(L("No such file on the host")) }
                    AppLog.write("取回：主机上没有 \(info.path)")
                    return
                case .directory:
                    set { $0.state = .failed(L("It's a folder; not fetched")) }
                    AppLog.write("取回：\(info.path) 是文件夹，不取回")
                    return
                case .file:
                    break
                }
                set { $0.remote = info.path; $0.name = info.name; $0.size = info.size }
                guard info.size <= TransferLimits.maxBytes else {
                    set { $0.state = .failed(L("Larger than %@ (%@); not fetched: have Claude work with it by path", TransferLimits.size(TransferLimits.maxBytes), TransferLimits.size(info.size))) }
                    AppLog.write("取回：\(info.path) 有 \(TransferLimits.size(info.size))，超过上限，不取")
                    return
                }
                set { $0.state = .loading(0) }
                let data = try await RemoteFiles.read(c, path: info.path, size: info.size) { n in set { $0.state = .loading(n) } }
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("islet-fetch/\(id.uuidString.prefix(8))", isDirectory: true)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let url = dir.appendingPathComponent(info.name)
                try data.write(to: url)
                let md5 = Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
                let ms = Date().timeIntervalSince(t0) * 1000
                AppLog.write(String(format: "取回完：%@ → %@，%@，md5 %@，%.0f ms，%.1f KB/s", info.path, url.path, TransferLimits.size(data.count), md5, ms,
                                    ms > 0 ? Double(data.count) / 1024 / (ms / 1000) : 0))
                await MainActor.run {
                    guard let self, let i = self.fetched.firstIndex(where: { $0.id == id }) else { return }
                    self.fetched[i].state = .done(url)
                    self.fetched[i].md5 = md5
                    if self.fetched[i].preview {
                        if NSApp.isActive { self.previewFetched(id) } else { AppLog.write("取回：App 不在前台，不自动预览") }
                    }
                    if let addr { self.flashAddr(addr, "↓ \(info.name.uppercased()) SAVED") }
                }
            } catch {
                set { $0.state = .failed("\(error)") }
                AppLog.write("取回失败：\(path)：\(error)")
            }
        }
    }

    func previewFetched(_ id: UUID) {
        guard let f = fetched.first(where: { $0.id == id }), case .done(let url) = f.state else { return }
        step4.quickLook.url = url
        guard let p = QLPreviewPanel.shared() else { return AppLog.write("预览：拿不到 Quick Look 面板") }
        p.dataSource = step4.quickLook
        p.reloadData()
        p.makeKeyAndOrderFront(nil)
        AppLog.write("预览：Quick Look 打开 \(url.lastPathComponent)，面板可见 \(p.isVisible)")
    }

    /// Saves on this Mac: when sandboxed, only where the user chose in the save panel (needs the files.user-selected.read-write entitlement).
    /// Development: `--dev-save-to DIR` skips the panel and saves straight into that directory
    func saveFetched(_ id: UUID) {
        guard let f = fetched.first(where: { $0.id == id }), case .done(let url) = f.state else { return }
        func copy(to dest: URL) {
            do {
                if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
                try FileManager.default.copyItem(at: url, to: dest)
                AppLog.write("存到本机：\(f.name) → \(dest.path)")
                flash(layout.focus, "SAVED \(f.name.uppercased())")
            } catch {
                AppLog.write("存到本机失败：\(dest.path)：\(error)")
                notes[selection] = L("Couldn't save: %@", error)
            }
        }
        if let dir = DevArgs.value("--dev-save-to") {
            copy(to: URL(fileURLWithPath: dir).appendingPathComponent(f.name))
            return
        }
        let p = NSSavePanel()
        p.nameFieldStringValue = f.name
        p.canCreateDirectories = true
        p.message = L("Where to save %@ fetched from the host", f.name)
        p.begin { r in
            guard r == .OK, let dest = p.url else { return AppLog.write("存到本机：取消了") }
            copy(to: dest)
        }
    }

    func dismissFetched(_ id: UUID) {
        fetched.removeAll { $0.id == id }
    }

    // MARK: System clipboards of the two Macs (DESIGN.md 14.2)

    /// Push to the host: text via pbcopy; an image as a temporary PNG, files into /tmp on the host, both uploaded first and then put on the clipboard.
    /// Content marked concealed or transient isn't pushed
    func pushClipboard(auto: Bool = false) {
        guard mode == .real, let b = backend, b.isOnline, let c = b.client else {
            if !auto { flash(layout.focus, L("NOT CONNECTED")) }
            return
        }
        if let why = hostCaps.clipboardBlock {
            if !auto { notes[selection] = why }
            AppLog.write("剪贴板：不推\(auto ? "（自动同步）" : "")，主机不支持：\(why)")
            return
        }
        guard !step4.clipBusy else { return AppLog.write("剪贴板：上一次推拉还没完，这次不做") }
        let types = LocalClip.types()
        if let why = PasteboardPolicy.skipReason(types: types) {
            AppLog.write("剪贴板：\(auto ? "自动同步" : "推到 mini")跳过，本机剪贴板带标记 \(why)（密码管理器标为机密或临时的内容不同步）")
            if !auto { flash(layout.focus, L("SKIPPED · CONCEALED, NOT PUSHED")) }
            return
        }
        guard let content = PasteContent.read(LocalClip.board) else {
            if !auto { flash(layout.focus, L("CLIPBOARD EMPTY")) }
            return
        }
        step4.clipBusy = true
        let t0 = Date()
        AppLog.write("剪贴板：\(auto ? "自动同步" : "推到 mini")开始，\(LocalClip.label)里是\(content.summary)")
        Task { [weak self] in
            var line = ""
            do {
                let cc: Int
                switch content {
                case .text(let s):
                    guard s.utf8.count <= TransferLimits.maxBytes else { throw TransferError.tooBig(s.utf8.count) }
                    cc = try await MiniClipboard.pushText(c, s)
                    line = "文字 \(s.count) 字"  // l10n-ignore: log only
                case .image(var d, let ext):
                    if ext != "png", let rep = NSBitmapImageRep(data: d), let png = rep.representation(using: .png, properties: [:]) { d = png }
                    let tmp = "/tmp/islet-clip-\(UUID().uuidString.prefix(8)).png"
                    try await RemoteFiles.write(c, path: tmp, data: d) { _ in }
                    cc = try await MiniClipboard.pushImage(c, path: tmp)
                    await RemoteFiles.remove(c, path: tmp)
                    line = "图片 \(TransferLimits.size(d.count))"  // l10n-ignore: log only
                case .files(let urls):
                    var total = 0
                    var datas: [(String, Data)] = []
                    for u in urls {
                        guard let d = try? Data(contentsOf: u) else { throw TransferError.remote(L("Can't read %@", u.lastPathComponent)) }
                        total += d.count
                        guard total <= TransferLimits.maxBytes else { throw TransferError.tooBig(total) }
                        datas.append((u.lastPathComponent, d))
                    }
                    let dir = "/tmp/islet-clip-\(UUID().uuidString.prefix(8))"
                    let mk = try await c.exec(["/bin/sh", "-c", "umask 077; mkdir -p \"$1\"", "sh", dir], timeout: 15)
                    guard mk.ok else { throw TransferError.remote(L("Couldn't create folder: %@", mk.stderrLine)) }
                    var paths: [String] = []
                    for (name, d) in datas {
                        let p = dir + "/" + name
                        try await RemoteFiles.write(c, path: p, data: d) { _ in }
                        paths.append(p)
                    }
                    cc = try await MiniClipboard.pushFiles(c, paths: paths)
                    line = "\(paths.count) 个文件（放在 mini 的 \(dir)）"  // l10n-ignore: log only
                }
                let ms = Date().timeIntervalSince(t0) * 1000
                await MainActor.run {
                    guard let self else { return }
                    self.step4.clipBusy = false
                    self.step4.ownMiniCC = cc
                    self.step4.lastMiniCC = cc
                    AppLog.write(String(format: "剪贴板：推到 mini 完成，%@，mini 计数 %d，%.0f ms", line, cc, ms))
                    if !auto { self.flash(self.layout.focus, "PUSHED TO HOST") }
                }
            } catch {
                await MainActor.run {
                    self?.step4.clipBusy = false
                    AppLog.write("剪贴板：推到 mini 失败：\(error)")
                    if !auto, let self { self.notes[self.selection] = L("Couldn't push to %@: %@. Press ⌘⇧C again to retry", self.hostLabel, error) }
                }
            }
        }
    }

    /// Pull from the host: text goes straight to this Mac's clipboard, images and files once fetched. Content marked concealed or transient isn't pulled
    func pullClipboard(auto: Bool = false) {
        guard mode == .real, let b = backend, b.isOnline, let c = b.client else {
            if !auto { flash(layout.focus, L("NOT CONNECTED")) }
            return
        }
        if let why = hostCaps.clipboardBlock {
            if !auto { notes[selection] = why }
            AppLog.write("剪贴板：不拉\(auto ? "（自动同步）" : "")，主机不支持：\(why)")
            return
        }
        guard !step4.clipBusy else { return AppLog.write("剪贴板：上一次推拉还没完，这次不做") }
        step4.clipBusy = true
        let t0 = Date()
        AppLog.write("剪贴板：\(auto ? "自动同步" : "从 mini 拉回")开始")
        Task { [weak self] in
            do {
                let m = try await MiniClipboard.pull(c)
                if let why = m.skip {
                    await MainActor.run {
                        self?.step4.clipBusy = false
                        self?.step4.lastMiniCC = m.changeCount
                        AppLog.write("剪贴板：从 mini 拉回跳过，mini 剪贴板带标记 \(why)（机密或临时的内容不同步）")
                        if !auto, let self { self.flash(self.layout.focus, L("SKIPPED · CONCEALED, NOT PULLED")) }
                    }
                    return
                }
                var line = ""
                var write: (() -> Int)?
                if !m.files.isEmpty {
                    var urls: [URL] = []
                    var total = 0
                    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("islet-clip/\(UUID().uuidString.prefix(8))", isDirectory: true)
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    for p in m.files {
                        let info = try await RemoteFiles.stat(c, path: p, cwd: nil)
                        guard info.kind == .file else { continue }
                        total += info.size
                        guard total <= TransferLimits.maxBytes else { throw TransferError.tooBig(total) }
                        let d = try await RemoteFiles.read(c, path: info.path, size: info.size) { _ in }
                        let u = dir.appendingPathComponent(info.name)
                        try d.write(to: u)
                        urls.append(u)
                    }
                    line = "\(urls.count) 个文件"  // l10n-ignore: log only
                    write = { LocalClip.setFiles(urls) }
                } else if let ip = m.imagePath, let n = m.imageBytes {
                    let d = try await RemoteFiles.read(c, path: ip, size: n) { _ in }
                    await RemoteFiles.remove(c, path: ip)
                    line = "图片 \(TransferLimits.size(d.count))"  // l10n-ignore: log only
                    write = { LocalClip.setImage(png: d) }
                } else if let t = m.text {
                    line = "文字 \(t.count) 字\(m.textTruncated.map { "（原有 \($0) 字，只取前 1000000 字）" } ?? "")\(LocalClip.preview(t))"  // l10n-ignore: log only
                    write = { LocalClip.setText(t) }
                } else {
                    line = "空的（类型 \(m.types)）"  // l10n-ignore: log only
                }
                let ms = Date().timeIntervalSince(t0) * 1000
                await MainActor.run {
                    guard let self else { return }
                    self.step4.clipBusy = false
                    self.step4.lastMiniCC = m.changeCount
                    if let write {
                        let cc = write()
                        self.step4.ownLocalCC = cc
                        self.step4.lastLocalCC = cc
                    }
                    AppLog.write(String(format: "剪贴板：从 mini 拉回完成，%@ → %@，mini 计数 %d，%.0f ms", line, LocalClip.label, m.changeCount, ms))
                    if !auto { self.flash(self.layout.focus, write == nil ? L("HOST CLIPBOARD EMPTY") : "PULLED FROM HOST") }
                }
            } catch {
                await MainActor.run {
                    self?.step4.clipBusy = false
                    AppLog.write("剪贴板：从 mini 拉回失败：\(error)")
                    if !auto, let self { self.notes[self.selection] = L("Couldn't pull from %@: %@. Press ⌘⇧V again to retry", self.hostLabel, error) }
                }
            }
        }
    }

    /// Auto sync (off by default, in Settings): checks this Mac's change count every second, the host's every 3 (osascript reads only the count and types).
    /// When turned on, it only records the current counts of both sides and doesn't push or pull what is already there
    func setClipAutoSync(_ on: Bool, persist: Bool = true) {
        if clipAutoSync != on { clipAutoSync = on }
        if persist { UserDefaults.standard.set(on, forKey: Self.clipAutoKey) }
        step4.autoTimer?.invalidate()
        step4.autoTimer = nil
        AppLog.write("剪贴板自动同步：\(on ? "开" : "关")\(persist ? "（存进设置）" : "")")
        guard on else { return }
        step4.lastLocalCC = LocalClip.board.changeCount
        step4.lastMiniCC = -1
        step4.autoTick = 0
        step4.autoTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.step4.autoTick += 1
            self.autoSyncLocal()
            if self.step4.autoTick % 3 == 0 { self.autoSyncMini() }
        }
    }

    private func autoSyncLocal() {
        guard hostCaps.clipboardBlock == nil else { return }
        let cc = LocalClip.board.changeCount
        guard cc != step4.lastLocalCC else { return }
        step4.lastLocalCC = cc
        if cc == step4.ownLocalCC { return }
        AppLog.write("剪贴板自动同步：本机剪贴板变了（计数 \(cc)），推到 mini")
        pushClipboard(auto: true)
    }

    private func autoSyncMini() {
        guard !step4.clipBusy, mode == .real, hostCaps.clipboardBlock == nil, let b = backend, b.isOnline, let c = b.client else { return }
        Task { [weak self] in
            guard let p = try? await MiniClipboard.peek(c) else { return }
            await MainActor.run {
                guard let self else { return }
                if self.step4.lastMiniCC == -1 {
                    self.step4.lastMiniCC = p.changeCount
                    AppLog.write("剪贴板自动同步：mini 剪贴板现在的计数 \(p.changeCount)，记下，之后变了才拉")
                    return
                }
                guard p.changeCount != self.step4.lastMiniCC else { return }
                self.step4.lastMiniCC = p.changeCount
                if p.changeCount == self.step4.ownMiniCC { return }
                if let why = p.skip {
                    AppLog.write("剪贴板自动同步：mini 剪贴板变了，带标记 \(why)，跳过")
                    return
                }
                AppLog.write("剪贴板自动同步：mini 剪贴板变了（计数 \(p.changeCount)），拉回")
                self.pullClipboard(auto: true)
            }
        }
    }
}
