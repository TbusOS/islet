import Foundation
import IsletKit

/// Step 3: what has to survive relaunching the app (DESIGN.md §19). Stored in UserDefaults under `islet.store` (one piece of JSON).
/// The release build always saves; dev builds only with `--dev-save-layout` (another bundle ID, so their own settings, never Islet.app's).
/// By session address: drafts, sent prompts (for ↑), stash tray, known sessions (name, folder, conversation ID, command: for Resume if the host lost it)
struct SessionStore: Codable, Equatable {
    var drafts: [String: String] = [:]
    var history: [String: [String]] = [:]
    var tray: [String: [TrayItem]] = [:]
    var known: [String: KnownSession] = [:]
    /// Last choices for a new session (model, effort, permission mode, worktree)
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

    /// The address changed (matched by name after a relaunch, or Resume got a new terminal): drafts, history and stash move along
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
    /// Empty string = Claude Code's own default
    var model = ""
    var effort = ""
    var permission = ""
    var worktree = false
}

/// One item in the stash tray (UI-PLAN-v5 E item 4). islet stashes for you only in these cases
struct TrayItem: Codable, Equatable, Identifiable {
    enum Reason: String, Codable {
        /// It's waiting for your approval or answer
        case approval
        /// Not connected to the host
        case offline
        /// The new session isn't ready yet (the first message goes out at its first idle)
        case notReady
        /// There's half a message in the terminal's input box ("Stash It" was chosen in the draft prompt)
        case terminalDraft
        /// Step 4: attachments were still uploading when Return was pressed; sent automatically when they finish (DESIGN.md §20)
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
    /// The session's status_ms when it was stashed: sending after a reconnect checks that the state hasn't changed
    var statusMs: UInt64?
    /// Deadline for sending automatically (2 minutes after a disconnect, 90 seconds for a new session); after that, only by hand
    var autoUntil: Date?
    /// Step 4: attachments sent with this message. Only host paths are saved (known once uploaded), not local temp files or image data.
    /// Optional: trays saved by step 3 don't have this field and still load
    var files: [TrayFile]?

    var fileList: [TrayFile] { files ?? [] }
    /// Every attachment has a host path (also true with no attachments)
    var filesReady: Bool { fileList.allSatisfy { $0.remotePath != nil } }

    var firstLine: String {
        let l = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? text
        return l
    }
}

/// One attachment of a stashed message. `id` matches the upload task (AppModel.uploads); `remotePath` exists once it's uploaded
struct TrayFile: Codable, Equatable, Identifiable {
    var id: UUID
    var name: String
    var isImage: Bool
    var remotePath: String?
    /// Why it failed: upload error, too big, or not finished before a relaunch
    var problem: String?
}
