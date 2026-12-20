import AppKit
import CryptoKit
import IsletKit
import Quartz
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 第 4 步「两台电脑之间传文件、复制粘贴」（DESIGN.md 第 14、20 节）
//
// 本机 → 主机：⌘V、拖进来、+ 菜单（选文件、截图）→ 附件 → terminal.put 分块传到那个会话的终端旁边 → 主机上的路径写进要发的话。
// 主机 → 本机：⌘ 点终端里的路径、⌘K 输入路径 → machine.exec 分块读回 → 预览（Quick Look）、存到本机、拖到访达。
// 剪贴板：终端里 ⌘C、OSC 52 进本机剪贴板；「推到主机」「从主机拉回」两个显式快捷键；自动同步默认关。

/// 终端视图、输入框找模型用（它们是 AppKit 视图，拿不到 SwiftUI 的 ObservedObject）
enum Step4Bridge {
    static weak var model: AppModel?
}

/// 本机剪贴板。`--dev-pasteboard 名字`：自动测试改用一个单独命名的剪贴板（`NSPasteboard(name:)`），不冲掉正在用的系统剪贴板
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

    /// 日志里只在开发时（测试剪贴板）写内容的开头，平时只写字数，不把用户剪贴板里的东西记进日志
    static func preview(_ s: String) -> String {
        guard testName != nil else { return "" }
        let one = s.replacingOccurrences(of: "\n", with: "⏎")
        return "，开头：" + String(one.prefix(40))  // l10n-ignore: log only
    }
}

/// 剪贴板或拖进来的东西是什么。顺序：文件 → 只有图片（或字只是一个网址）→ 字 → 图片。
/// Excel、网页这类同时带字和图的，按字处理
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

    /// 只认文件和图片（输入框里拖进来的字交给文本框自己处理）
    static func hasFileOrImage(_ pb: NSPasteboard) -> Bool {
        switch PasteContent.read(pb) {
        case .files?, .image?: return true
        default: return false
        }
    }
}

/// 一个附件（本机 → 主机）。数据只在内存里（传完就丢），存盘只存主机上的路径（TrayFile）
struct Attachment: Identifiable, Equatable {
    enum State: Equatable {
        /// 新建界面那一格：会话开好了再传
        case waiting
        case queued
        case uploading(Int)
        case done(String)
        case failed(String)
        /// 超过上限：传之前就拦下
        case tooBig
    }

    let id: UUID
    var address: String
    var name: String
    var size: Int
    var isImage: Bool
    var state: State
    var thumb: NSImage?
    /// 直通时粘贴、拖进来的：传完把路径粘进终端，不留在输入框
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

/// 从主机取回的一个文件（主机 → 本机），放在本机的临时目录（开沙盒时是容器里的 tmp）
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
    /// ⌘ 点路径取的：取完在前台时自动预览
    var preview = false
}

/// 第 4 步不发布给界面的状态（上传队列、定时器、剪贴板计数）
final class Step4Center {
    /// 附件的数据（传完就删）
    var payload: [UUID: Data] = [:]
    /// 上传顺序（先加的先传）
    var order: [UUID] = []
    var uploading: UUID?
    var task: Task<Void, Never>?
    var autoTimer: Timer?
    var autoTick = 0
    /// 本机剪贴板上次看到的计数、islet 自己从 mini 拉回时写出的计数（自动同步时不推回去）
    var lastLocalCC = -1
    var ownLocalCC = -1
    /// mini 剪贴板上次看到的计数、islet 自己推过去后的计数（自动同步时不拉回来）
    var lastMiniCC = -1
    var ownMiniCC = -1
    var clipBusy = false
    var dragging: String?
    let quickLook = QuickLookSource()
}

/// Quick Look 的数据源（一次看一个文件）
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
    /// 截图权限说明看过、选了「先截，让系统问我」：之后不再先弹说明
    static let screenGuideKey = "islet.screenGuideSeen"
    /// 主机的名字（菜单、提示里用；没连时叫「主机」）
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

    /// 标题条反馈位：这个会话显示在哪一格就闪在哪一格
    func flashAddr(_ addr: String, _ text: String) {
        flash(layout.pane(showing: addr) ?? layout.focus, text)
    }

    // MARK: 附件：加进来

    /// 文件（拖进来、粘贴、选文件、截图）。文件夹不传；超过上限的传之前就拦下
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

    /// 剪贴板或拖进来的图片数据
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

    /// × ：删掉一个附件（在传就停下，主机上的半截文件由 put_abort 删）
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

    /// ↻：失败的重传（数据还在内存里才行）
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

    // MARK: 附件：上传（一次传一个，先加的先传）

    func pumpUploads() {
        guard mode == .real, step4.uploading == nil, let b = backend, b.isOnline, let c = b.client else { return }
        step4.order.removeAll { uploads[$0]?.pending != true }
        // 主机的 herdr-core 不支持分块上传：排着的都标失败，写清原因（第 5 步的能力检测）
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
        // 暂存托盘里等着它的那句：填上主机上的路径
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
            // 直通时粘贴进来的：路径粘进终端（标成人敲的），不留在输入框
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

    // MARK: 附件：发出去

    /// 输入框回车，这一格有附件：都传好了就把路径接在正文后面发；没传完就连同附件放进暂存托盘，传完自动发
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
            // 整句先放进草稿再走原来的发送路径：断线、等批准时照样进暂存，草稿提示行里「取消」也还得回来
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

    /// 托盘里带附件的那句：附件都传好了就自动发（「附件没传完」随时发；新会话的第一句要等它开好在等输入）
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

    /// 托盘里一句话连同附件拼成要发的整句。附件没全传好时为 nil
    func trayComposed(_ it: TrayItem) -> String? {
        guard it.filesReady else { return nil }
        return AttachmentText.compose(text: it.text, files: it.fileList.map { ($0.isImage, $0.remotePath!) })
    }

    /// 托盘里一条带附件的放回输入框：字放回草稿，附件放回附件条（传好的按主机路径，在传的接着传）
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

    /// 托盘里删掉一条：它还在传的附件（不在任何输入框里的）一起停掉
    func dropTrayFiles(_ files: [TrayFile]) {
        let inComposer = Set(attachments.values.flatMap { $0 })
        for f in files where uploads[f.id] != nil && !inComposer.contains(f.id) {
            removeAttachment(f.id)
        }
    }

    /// 读回存盘后：托盘里没有主机路径、也没有在传的附件，标成「程序重启前没传完」
    func markLostTrayFiles() {
        for (addr, items) in tray {
            for (i, it) in items.enumerated() {
                for (k, f) in it.fileList.enumerated() where f.remotePath == nil && uploads[f.id] == nil && f.problem == nil {
                    tray[addr]?[i].files?[k].problem = L("Unfinished when the app restarted")
                }
            }
        }
    }

    /// 新建会话开好了：新建界面那一格的附件改成这个会话的，开始传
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

    // MARK: 粘贴、拖放

    /// 输入框里 ⌘V：字照常进输入框（标成粘贴的，单个 `/` 不进直通）；图片、文件变成附件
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

    /// 终端拿着焦点时 ⌘V：直通时字粘进终端，图片、文件传完把路径粘进终端；不在直通时交给这一格的输入框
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

    /// 拖进某一格：标题条写松手后去哪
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

    /// 松手：文件、图片附到这一格（直通时传完粘进终端）；字进输入框（直通时进终端）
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

    // MARK: + 菜单：选文件、截图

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

    /// 系统截图（`screencapture -i`，框选一块，Esc 取消）。截好的图变成附件
    func screenshot(for addr: String, region: String? = nil, skipGuide: Bool = false) {
        // 第一次框选截图、还没有录屏权限：先说明（DESIGN.md 21 节）。预检不弹系统框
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

    // MARK: 复制：终端选区、OSC 52、最后一条回复

    func terminalCopied(_ addr: String, _ text: String) {
        LocalClip.setText(text)
        AppLog.write("终端复制：\(addr) 选中的 \(text.count) 字 → \(LocalClip.label)\(LocalClip.preview(text))")
        flashAddr(addr, "COPIED \(text.count) CHARS")
    }

    /// 远端程序发的 OSC 52（Claude 的 /copy 等），herdr-core 原样转来，libghostty 问 islet（clipboard-write = ask）
    func osc52Write(_ addr: String, _ text: String) {
        // 只认格子里正显示着的会话：藏在后台的会话（盒子还 attach 着）也能发 OSC 52，
        // 不拦的话它随时会冲掉你刚复制的东西（logs/step4/D-app.log：切走以后 islet5-osc 每 4 秒还在写）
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

    // MARK: 取回（主机 → 本机）

    /// islet 自己认 ⌘ 点到的字（x、y 是终端视图里的点，y 从上往下）。是路径就取回、是网址就交给系统打开；认不出回 false
    func cmdClickTerminal(_ addr: String, x: CGFloat, yFromTop: CGFloat) -> Bool {
        guard mode == .real, let b = backend?.boxes[addr], cellSize.width > 0, cellSize.height > 0 else { return false }
        // 终端四周留白 16×12 点（GhosttyLook.controller 的 window-padding）
        let col = Int(((x - 16) / cellSize.width).rounded(.down))
        let row = Int(((yFromTop - 12) / cellSize.height).rounded(.down))
        guard let t = b.token(row: row, col: col) else { return false }
        switch TerminalLink.classify(t) {
        case .path(let p):
            // 只认像路径的：带 / 或者以 ~ 开头（单个词不当路径）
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

    /// ⌘ 点终端里的路径
    func openTerminalPath(_ addr: String, _ path: String) {
        AppLog.write("⌘ 点了路径：\(addr) \(path)")
        fetch(path, from: addr, preview: true)
    }

    /// 按路径取回一个文件（相对路径按这个会话的目录算）。文件夹和超过上限的不取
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

    /// 存到本机：开沙盒时只能存到用户在存储面板里选的位置（entitlements 要 files.user-selected.read-write）。
    /// 开发：`--dev-save-to 目录` 不弹面板，直接存进那个目录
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

    // MARK: 两台电脑的系统剪贴板（DESIGN.md 14.2）

    /// 推到 mini：文字用 pbcopy，图片先传成 mini 上的临时 PNG 再放进剪贴板，文件传到 mini 的 /tmp 下再放进剪贴板。
    /// 带机密、临时标记的不推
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

    /// 从 mini 拉回：文字直接进本机剪贴板，图片、文件取回后放进本机剪贴板。带机密、临时标记的不拉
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

    /// 自动同步（设置里的开关，默认关）：本机剪贴板每秒看一次计数，mini 的每 3 秒看一次（osascript 只读计数和类型）。
    /// 刚打开时只记下两边现在的计数，不把已有的内容推拉一遍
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
