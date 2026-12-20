import Foundation
import IsletKit

/// 第 3 步：重开 App 还要在的东西（DESIGN.md 第 19 节）。存在 UserDefaults 的 `islet.store`（一段 JSON）。
/// 正式版一直存；开发版加 `--dev-save-layout` 才存（开发版包名不同，存在自己的设置里，碰不到 Islet.app 的）。
/// 按会话地址存：草稿、发过的提示词（↑ 翻）、暂存托盘、认识的会话（名字、目录、对话号、命令，会话在主机上没了时「接着聊」用）
struct SessionStore: Codable, Equatable {
    var drafts: [String: String] = [:]
    var history: [String: [String]] = [:]
    var tray: [String: [TrayItem]] = [:]
    var known: [String: KnownSession] = [:]
    /// 新建会话上次的选择（模型、思考强度、权限模式、worktree）
    var lastOptions = NewSessionOptions()

    static let key = "islet.store"
    static let maxHistory = 50

    static func load() -> SessionStore {
        guard let d = UserDefaults.standard.data(forKey: key),
              let s = try? JSONDecoder().decode(SessionStore.self, from: d) else { return SessionStore() }
        return s
    }

    func save() {
        if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: Self.key) }
    }

    /// 地址变了（重开后按名字对上、接着聊换了新终端）：草稿、历史、托盘跟着搬
    mutating func move(from old: String, to new: String) {
        guard old != new else { return }
        if let d = drafts.removeValue(forKey: old), !d.isEmpty, (drafts[new] ?? "").isEmpty { drafts[new] = d }
        if let h = history.removeValue(forKey: old) { history[new] = h + (history[new] ?? []) }
        if let t = tray.removeValue(forKey: old) { tray[new, default: []].append(contentsOf: t) }
        if let k = known.removeValue(forKey: old) { known[new] = known[new] ?? k }
    }
}

struct KnownSession: Codable, Equatable {
    var name: String
    var cwd: String
    var sessionId: String?
    var argv: [String]
}

struct NewSessionOptions: Codable, Equatable {
    /// 空串 = 用 Claude Code 自己的默认
    var model = ""
    var effort = ""
    var permission = ""
    var worktree = false
}

/// 暂存托盘里的一条（UI-PLAN-v5 E 第 4 条）。islet 只在这几种情况替你暂存
struct TrayItem: Codable, Equatable, Identifiable {
    enum Reason: String, Codable {
        /// 它在等你批准或回答
        case approval
        /// 没连上主机
        case offline
        /// 新会话还没开好（第一句等它第一次空闲时发）
        case notReady
        /// 终端输入框里有半句（草稿提示行选了「先放暂存」）
        case terminalDraft
        /// 第 4 步：按回车时附件还没传完，传完自动发（DESIGN.md 第 20 节）
        case attachments

        var label: String {
            switch self {
            case .approval: return L("Awaiting approval")
            case .offline: return L("Offline")
            case .notReady: return L("Not ready yet")
            case .terminalDraft: return L("Text in terminal")
            case .attachments: return L("Attachments uploading")
            }
        }
    }

    var id = UUID()
    var text: String
    var reason: Reason
    var created = Date()
    /// 放进来时会话的 status_ms：断线补发时核对「状态没变」
    var statusMs: UInt64?
    /// 自动补发的期限（断线 2 分钟、新会话 90 秒）；过了只能手动发
    var autoUntil: Date?
    /// 第 4 步：跟着这句一起发的附件。存盘里只有主机上的路径（传完才有），本机的临时文件和图片数据不进存盘。
    /// 可选：第 3 步存的托盘没有这一项，照样读得回来
    var files: [TrayFile]?

    var fileList: [TrayFile] { files ?? [] }
    /// 附件都有了主机上的路径（没有附件也算）
    var filesReady: Bool { fileList.allSatisfy { $0.remotePath != nil } }

    var firstLine: String {
        let l = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? text
        return l
    }
}

/// 暂存托盘里一条消息带的一个附件。`id` 和上传任务（AppModel.uploads）对得上；`remotePath` 传完才有
struct TrayFile: Codable, Equatable, Identifiable {
    var id: UUID
    var name: String
    var isImage: Bool
    var remotePath: String?
    /// 传失败、太大、重启前没传完的原因
    var problem: String?
}
