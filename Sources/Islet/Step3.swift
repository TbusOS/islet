import AppKit
import IsletKit
import SwiftUI

// MARK: - Step 3: no need to start sessions in another terminal. New session, ⌘K, composer (↑ history, saved drafts, stash, / passthrough, Esc),
// rename / end / archive / resume, and restoring after a relaunch (DESIGN.md §19)

/// New Session form: takes the focused pane (the terminal area asks where, the bar at the bottom takes the first message), UI-PLAN-v5 B
struct NewSessionForm: Equatable {
    enum Stage { case dir, message }
    /// Which pane it takes (the focused one on ⌘N, or the one ⌘D just split off)
    var pane: Int
    var dir: String
    /// Something was typed in WHERE: the list switches to path completion on the host
    var edited = false
    var stage: Stage = .dir
    /// Which list row the keyboard is on (-1 = on the text field itself)
    var index = -1
    var resume = false
    var resumeId: String?
    var options: NewSessionOptions
    /// The directory isn't trusted yet: answer “trust” for you when the session starts (checked by default)
    var autoTrust = true
    var creating = false
    var error: String?
    /// When ⌘N was pressed (to measure the time from the key press to the first text in the new session)
    var keyAt = Date()
}

/// Host data for the New Session form (from the stats helper)
struct NewSessionData: Equatable {
    var dirs: [HostDir] = []
    var dirsLoaded = false
    var completion: PathCompletion?
    var completionFor = ""
    var conversations: [HostConversation] = []
    var conversationsFor = ""
    var models: [HostModel] = []
    var note: String?
}

struct DirRow: Identifiable, Equatable {
    let path: String
    let info: HostDir?
    var id: String { path }
}

/// ⌘K: a list that grows upward from the composer (UI-PLAN-v5 C). It has its own query field; the composer's draft stays as it is and Esc brings it back
struct PaletteState: Equatable {
    var query = ""
    var index = 0
}

enum PaletteItem: Identifiable, Equatable {
    case session(Session, number: Int?)
    case action(id: String, icon: String, title: String, key: String?)

    var id: String {
        switch self {
        case .session(let s, _): return "s:" + s.id
        case .action(let id, _, _, _): return "a:" + id
        }
    }
}

/// On the terminal screen: the last row that has text (from 1; if the cursor is right below it, the cursor's row), and the cursor's row
struct ContentExtent: Equatable, CustomStringConvertible {
    var last: Int
    var cursor: Int
    var description: String { "\(last)/\(cursor)" }
}

struct RenameState: Equatable {
    let id: String
    var text: String
}

extension AppModel {
    /// The “address” the New Session composer uses in the ComposerField registry
    static let newSessionField = "__new_session__"

    // MARK: Saving

    func loadStore() {
        storeEnabled = mode == .real && savesLayoutFlag
        guard storeEnabled else { return }
        if CommandLine.arguments.contains("--dev-reset-layout") { UserDefaults.standard.removeObject(forKey: SessionStore.key) }
        store = SessionStore.load()
        drafts = store.drafts
        history = store.history
        tray = store.tray
        // Step 4: mark stashed attachments that weren't uploaded before the relaunch (only a name, no host path)
        markLostTrayFiles()
        AppLog.write("读回存盘：草稿 \(store.drafts.filter { !$0.value.isEmpty }.count) 条、历史 \(store.history.values.map(\.count).reduce(0, +)) 条、暂存 \(store.tray.values.map(\.count).reduce(0, +)) 条、认识的会话 \(store.known.count) 个")
    }

    func scheduleStoreSave() {
        guard storeEnabled else { return }
        storeWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.saveStoreNow() }
        storeWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: w)
    }

    /// Size limit for saved drafts: large pasted text stays out of UserDefaults (DESIGN.md §19.12, item 4). Larger ones are only in memory, gone after a relaunch
    static let maxStoredDraft = 16 * 1024

    func saveStoreNow() {
        guard storeEnabled else { return }
        let big = drafts.filter { $0.value.utf8.count > Self.maxStoredDraft }
        if !big.isEmpty, big.keys.sorted() != storeSkipped {
            AppLog.write("存盘：草稿太长不存（\(big.mapValues { $0.utf8.count })，上限 \(Self.maxStoredDraft) 字节）")
        }
        storeSkipped = big.keys.sorted()
        store.drafts = drafts.filter { !$0.value.isEmpty && $0.value.utf8.count <= Self.maxStoredDraft }
        store.history = history
        store.tray = tray.filter { !$0.value.isEmpty }
        store.save()
    }

    /// The address changed: the draft, history, stash and known session move along
    func migrate(from old: String, to new: String) {
        guard old != new else { return }
        if let d = drafts.removeValue(forKey: old), !d.isEmpty, (drafts[new] ?? "").isEmpty { drafts[new] = d }
        if let h = history.removeValue(forKey: old) { history[new] = h + (history[new] ?? []) }
        if let t = tray.removeValue(forKey: old) { tray[new, default: []].append(contentsOf: t) }
        store.move(from: old, to: new)
        AppLog.write("会话地址 \(old) → \(new)：草稿、历史、暂存跟着搬")
        scheduleStoreSave()
    }

    /// Archived: clears this session's draft, stash, history and known record
    func archived(_ addr: String) {
        for id in attachments[addr] ?? [] { removeAttachment(id) }
        drafts[addr] = nil
        tray[addr] = nil
        history[addr] = nil
        historyIndex[addr] = nil
        store.known[addr] = nil
        notes[addr] = nil
        scheduleStoreSave()
    }

    /// After a relaunch restored the layout: clears the draft, stash, history and record of sessions gone from the host with no “Resume” left in a pane (or they pile up)
    func pruneStore(keep: Set<String>) {
        let all = Set(drafts.keys).union(tray.keys).union(history.keys).union(store.known.keys)
        let drop = all.subtracting(keep)
        guard !drop.isEmpty else { return }
        for a in drop {
            drafts[a] = nil; tray[a] = nil; history[a] = nil; historyIndex[a] = nil; store.known[a] = nil
        }
        AppLog.write("重开：主机上已经没有的 \(drop.sorted()) 的草稿、暂存、历史、记录清掉")
        scheduleStoreSave()
    }

    func remember(_ addr: String, _ k: KnownSession) {
        store.known[addr] = k
        scheduleStoreSave()
    }

    // MARK: New session

    /// ⌘N, + in the sidebar and “New Session” in the session picker all come here. Takes the focused pane (or the one ⌘D just split off)
    func beginNewSession(in pane: Int? = nil, resume: Bool = false, keyAt: Date = Date()) {
        guard mode == .real else {
            // The demo has no host to start one on: say so, a button that does nothing looks broken
            if mode == .demo { flash(pane ?? layout.focus, L("DEMO · ADD A HOST TO START SESSIONS"), seconds: 4) }
            return
        }
        if newSession != nil, pane == nil, !resume { return }
        palette = nil
        let target = pane ?? pendingPane ?? layout.focus
        // Defaults to the current session's directory; without one, the most recently used
        let cur = selected?.cwd ?? ""
        let dir = !cur.isEmpty ? cur : (newSessionData.dirs.first?.path ?? "")
        newSession = NewSessionForm(pane: target, dir: dir, resume: resume, options: store.lastOptions, keyAt: keyAt)
        newSessionData.note = nil
        AppLog.write(String(format: "新建会话：打开（格 %d，默认目录 %@%@），⌘N 到这里 %.0f ms", target, dir, resume ? "，接着以前的" : "",
                            Date().timeIntervalSince(keyAt) * 1000))
        backend?.loadNewSessionData()
        if !dir.isEmpty { newSessionDirChanged(dir, typed: false) }
        if resume, !dir.isEmpty { backend?.loadConversations(dir) }
    }

    func closeNewSession(_ why: String = "Esc") {
        guard newSession != nil else { return }
        newSession = nil
        AppLog.write("新建会话：关掉（\(why)）")
        DispatchQueue.main.async {
            if let tv = ComposerField.focusedField(), let w = tv.window { w.makeFirstResponder(tv) }
        }
    }

    /// The text in WHERE changed: ask the host for completions (after 150 ms without typing)
    func newSessionDirChanged(_ text: String, typed: Bool) {
        guard var f = newSession else { return }
        // SwiftUI's text field writes the same text back once when it gets focus: that isn't typing
        if typed, f.dir == text { return }
        if f.dir != text || typed {
            f.dir = text
            if typed { f.edited = true; f.index = -1; f.error = nil }
            newSession = f
        }
        completeWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.backend?.complete(text) }
        completeWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + (typed ? 0.15 : 0), execute: w)
    }

    /// The list: recently used directories until something is typed, then path completion on the host
    var newSessionRows: [DirRow] {
        guard let f = newSession, !f.resume else { return [] }
        let d = newSessionData
        if f.edited, let c = d.completion, d.completionFor == f.dir {
            return c.items.map { p in DirRow(path: p, info: d.dirs.first { $0.path == p }) }
        }
        return d.dirs.map { DirRow(path: $0.path, info: $0) }
    }

    /// What the host says about the typed directory (whether it is a directory, its branch, whether it is trusted)
    var newSessionDirInfo: HostDir? {
        guard let f = newSession else { return nil }
        let d = newSessionData
        let want = Self.trimSlash(f.dir)
        if let c = d.completion, Self.trimSlash(d.completionFor) == want, let info = c.dir { return info }
        return d.dirs.first { $0.path == want }
    }

    static func trimSlash(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespaces)
        while t.count > 1, t.hasSuffix("/") { t.removeLast() }
        return t
    }

    /// How many sessions are open in this directory
    func openCount(_ path: String) -> Int { sessions.filter { $0.cwd == path && !$0.ended }.count }

    func newSessionMove(_ step: Int) {
        guard var f = newSession else { return }
        let n = f.resume ? newSessionData.conversations.count : newSessionRows.count
        guard n > 0 else { return }
        f.index = max(-1, min(n - 1, f.index + step))
        if f.resume, f.index >= 0 { f.resumeId = newSessionData.conversations[f.index].sessionId }
        newSession = f
    }

    /// Tab: puts the row the keyboard is on (or the first one) into WHERE and completes the next level
    func newSessionTab() {
        guard let f = newSession, !f.resume else { return }
        let rows = newSessionRows
        guard !rows.isEmpty else { return }
        let p = rows[max(0, f.index)].path
        newSessionDirChanged(p.hasSuffix("/") ? p : p + "/", typed: true)
    }

    /// ↩ in WHERE: uses the list row the keyboard is on, if any; once the directory is set, the cursor jumps to the composer at the bottom
    func confirmNewSessionDir() {
        guard var f = newSession else { return }
        if !f.resume, f.index >= 0, f.index < newSessionRows.count {
            f.dir = newSessionRows[f.index].path
            f.index = -1
            newSession = f
            newSessionDirChanged(f.dir, typed: false)
        }
        f = newSession!
        f.dir = Self.trimSlash(f.dir)
        f.stage = .message
        newSession = f
        if f.resume { backend?.loadConversations(f.dir) }
        AppLog.write("新建会话：目录 \(f.dir)，光标到输入框")
        DispatchQueue.main.async {
            if let tv = ComposerField.field(for: Self.newSessionField), let w = tv.window { w.makeFirstResponder(tv) }
        }
    }

    func setNewSessionResume(_ on: Bool) {
        guard var f = newSession, f.resume != on else { return }
        f.resume = on
        f.index = -1
        f.resumeId = nil
        newSession = f
        if on { backend?.loadConversations(Self.trimSlash(f.dir)) }
    }

    func setNewSessionOption(_ change: (inout NewSessionForm) -> Void) {
        guard var f = newSession else { return }
        change(&f)
        newSession = f
    }

    /// ↩ in the bottom composer: creates the session; a first message is sent once the session is ready, without one it just opens
    func submitNewSession() {
        guard var f = newSession, !f.creating else { return }
        let dir = Self.trimSlash(f.dir)
        guard !dir.isEmpty else {
            f.error = L("Pick a folder first")
            newSession = f
            return
        }
        guard let info = newSessionDirInfo, info.path == dir || Self.trimSlash(info.path) == dir else {
            f.error = L("No such folder on the host: %@", dir)
            newSession = f
            backend?.complete(dir)
            return
        }
        if f.resume, f.resumeId == nil {
            f.error = L("Pick an earlier conversation (↑↓), or switch to “New”")
            newSession = f
            return
        }
        f.creating = true
        f.error = nil
        newSession = f
        store.lastOptions = f.options
        scheduleStoreSave()
        let message = (drafts[Self.newSessionField] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let grid = paneGrid(f.pane)
        backend?.createSession(form: f, dirInfo: info, message: message, cols: grid.cols, rows: grid.rows)
    }

    /// Columns and rows of a pane: the real ones if it is showing a terminal (reported by libghostty), otherwise computed from the pane size
    func paneGrid(_ pane: Int) -> (cols: Int, rows: Int) {
        if let s = layout.panes[pane]?.session, let b = backend?.boxes[s], let sz = b.size, b.isVisible { return sz }
        let l = liveLayout ?? layout
        let f = l.frames(in: area(single: l.isSingle), gap: Theme.gap, zoom: isZoomed)
        guard let r = f[pane] else { return (100, 30) }
        let g = metrics.grid(for: r.size)
        return (max(20, g.cols), max(8, g.rows))
    }

    /// The backend created it: the new session goes into that pane (the session that was there goes back to the sidebar and keeps running)
    func newSessionCreated(_ addr: String, pane: Int) {
        let message = drafts[Self.newSessionField] ?? ""
        drafts[Self.newSessionField] = nil
        newSession = nil
        // Step 4: attachments in the New Session pane now belong to this session; they upload once it is open and are sent with the first message
        let files = moveNewSessionAttachments(to: addr)
        if !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !files.isEmpty {
            stash(addr, message, reason: .notReady, autoFor: 90, files: files)
        }
        if pendingPane == pane {
            pick(addr, into: pane)
        } else if layout.panes[pane] != nil {
            if let before = layout.focusedSession, before != addr { recent.touch(before) }
            paneNotes[pane] = nil
            var l = layout
            l.put(addr, in: pane)
            l.setFocus(pane)
            layout = l
            recent.touch(addr)
        } else {
            go(to: addr)
        }
        AppLog.write("新建会话：\(addr) 放进格 \(pane)，布局 \(Self.describe(layout))")
    }

    func newSessionFailed(_ msg: String) {
        guard var f = newSession else { return }
        f.creating = false
        f.error = msg
        newSession = f
    }

    // MARK: ⌘K

    func openPalette() {
        guard mode == .real || mode == .demo else { return }
        if palette != nil { return closePalette() }
        palette = PaletteState()
        AppLog.write("⌘K：打开（草稿 \((drafts[selection] ?? "").count) 字先收起）；顺序 \(paletteItems.prefix(8).map(\.id))")
    }

    func closePalette() {
        guard palette != nil else { return }
        palette = nil
        AppLog.write("⌘K：关掉，草稿原样还回（\((drafts[selection] ?? "").count) 字）")
        DispatchQueue.main.async {
            if let tv = ComposerField.focusedField(), let w = tv.window { w.makeFirstResponder(tv) }
        }
    }

    /// Order: needs you (longest wait first), done and unseen, stopped and unseen, working (most recent first), the rest; the current session never comes first
    var paletteSessions: [Session] {
        let rank = Dictionary(uniqueKeysWithValues: recent.items.enumerated().map { ($1, $0) })
        let entries = sessions.map { s -> PaletteOrder.Entry in
            let u: PaletteOrder.Urgency
            switch s.status {
            case .needsYou: u = .waiting
            case .done: u = s.unread ? .doneUnread : .other
            case .stopped: u = s.unread ? .stoppedUnread : .other
            case .working: u = .working
            }
            return PaletteOrder.Entry(id: s.id, urgency: u, sinceMs: s.sinceMs, recentRank: rank[s.id])
        }
        let order = PaletteOrder.order(entries, current: selection.isEmpty ? nil : selection)
        let byId = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
        return order.compactMap { byId[$0] }
    }

    /// Filters sessions first, then actions; the last item searches earlier conversations on the host
    var paletteItems: [PaletteItem] {
        let q = (palette?.query ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        func hit(_ s: String) -> Bool { q.isEmpty || s.lowercased().contains(q) }
        let cards = visibleCards.map(\.id)
        var out: [PaletteItem] = paletteSessions
            .filter { hit($0.name) || hit($0.prompt) || hit($0.cwd) }
            .map { s in .session(s, number: cards.firstIndex(of: s.id).map { $0 + 1 }) }
        var actions: [PaletteItem] = [
            .action(id: "new", icon: "plus", title: L("New Session"), key: "⌘N"),
            .action(id: "resume-past", icon: "clock.arrow.circlepath", title: L("Resume an Earlier Conversation…"), key: nil),
        ]
        if let s = selected, mode == .real {
            actions.append(.action(id: "rename", icon: "pencil", title: L("Rename: %@", s.name), key: nil))
            if s.ended {
                actions.append(.action(id: "continue", icon: "arrow.uturn.right", title: L("Resume: %@", s.name), key: nil))
                actions.append(.action(id: "archive", icon: "archivebox", title: L("Archive: %@", s.name), key: nil))
            } else {
                actions.append(.action(id: "end", icon: "stop.circle", title: L("End Session: %@", s.name), key: nil))
            }
        }
        if mode == .real {
            // Step 4: clipboard and fetching files
            if let s = selected {
                actions.append(.action(id: "copy-last", icon: "doc.on.doc", title: L("Copy Last Reply: %@", s.name), key: "⌥⌘C"))
            }
            if hostCaps.clipboardBlock == nil {
                actions.append(.action(id: "clip-push", icon: "arrow.up.doc.on.clipboard", title: L("Push This Mac's Clipboard to %@", hostLabel), key: "⌘⇧C"))
                actions.append(.action(id: "clip-pull", icon: "arrow.down.doc.on.clipboard", title: L("Pull Clipboard from %@", hostLabel), key: "⌘⇧V"))
            }
            actions.append(.action(id: "fetch-hint", icon: "arrow.down.doc", title: L("Fetch File from Host… (type a path)"), key: nil))
        }
        out += actions.filter { if case let .action(_, _, t, _) = $0 { return hit(t) } else { return false } }
        // Step 4: the query looks like a path (starts with /, ~ or ./, or contains /): the first item is “Fetch … from Host”
        let raw = (palette?.query ?? "").trimmingCharacters(in: .whitespaces)
        if mode == .real, Self.looksLikePath(raw) {
            out.insert(.action(id: "fetch:" + raw, icon: "arrow.down.doc", title: L("Fetch %@ from Host", raw), key: "↩"), at: 0)
        }
        if !q.isEmpty {
            out.append(.action(id: "search-host", icon: "magnifyingglass", title: L("Search Earlier Conversations on Host for “%@”…", q), key: nil))
        }
        return out
    }

    func paletteMove(_ step: Int) {
        guard var p = palette else { return }
        let n = paletteItems.count
        guard n > 0 else { return }
        p.index = max(0, min(n - 1, p.index + step))
        palette = p
    }

    func paletteChoose(_ i: Int? = nil) {
        guard let p = palette else { return }
        let items = paletteItems
        let k = i ?? p.index
        guard k >= 0, k < items.count else { return }
        let item = items[k]
        palette = nil
        AppLog.write("⌘K：选了 \(item.id)")
        switch item {
        case .session(let s, _):
            go(to: s.id)
            DispatchQueue.main.async {
                if let tv = ComposerField.focusedField(), let w = tv.window { w.makeFirstResponder(tv) }
            }
        case .action(let id, _, _, _):
            let cur = selection
            switch id {
            case "new": beginNewSession()
            case "resume-past", "search-host": beginNewSession(resume: true)
            case "rename": beginRename(cur)
            case "end": endSession(cur, confirm: true)
            case "archive": archive(cur)
            case "continue": continueSession(cur)
            case "copy-last": copyLastReply(cur)
            case "clip-push": pushClipboard()
            case "clip-pull": pullClipboard()
            case "fetch-hint":
                palette = PaletteState(query: "~/", index: 0)
            default:
                if id.hasPrefix("fetch:") {
                    fetch(String(id.dropFirst(6)), from: cur.isEmpty ? nil : cur, preview: true)
                }
            }
        }
    }

    /// Whether the ⌘K query looks like a path on the host
    static func looksLikePath(_ s: String) -> Bool {
        guard s.count >= 2, !s.contains(" ") || s.hasPrefix("/") || s.hasPrefix("~") else { return false }
        return s.hasPrefix("/") || s.hasPrefix("~/") || s.hasPrefix("./") || s.hasPrefix("../") || s.contains("/")
    }

    // MARK: Stash

    func stash(_ addr: String, _ text: String, reason: TrayItem.Reason, autoFor: TimeInterval? = nil, files: [TrayFile] = []) {
        var item = TrayItem(text: text, reason: reason, statusMs: backend?.statusMs(addr),
                            autoUntil: autoFor.map { Date().addingTimeInterval($0) })
        if !files.isEmpty { item.files = files }
        tray[addr, default: []].append(item)
        if drafts[addr] == text { drafts[addr] = "" }
        AppLog.write("暂存：\(addr) 原因 \(reason.label)，\(text.count) 字\(files.isEmpty ? "" : "、附件 \(files.count) 个")\(autoFor.map { "，\(Int($0)) 秒内能自动补发" } ?? "")")
        scheduleStoreSave()
    }

    func trayRemove(_ addr: String, _ id: UUID) {
        // Step 4: this message's attachments: stop those still uploading, drop the uploaded ones from the table (those already back in a composer stay)
        if let it = tray[addr]?.first(where: { $0.id == id }), !it.fileList.isEmpty {
            let inComposer = Set(attachments.values.flatMap { $0 })
            for f in it.fileList where !inComposer.contains(f.id) {
                if uploads[f.id]?.pending == true { removeAttachment(f.id) } else { uploads[f.id] = nil }
            }
        }
        tray[addr]?.removeAll { $0.id == id }
        if tray[addr]?.isEmpty == true { tray[addr] = nil }
        scheduleStoreSave()
    }

    /// [Edit]: puts it back into the composer (after any text that is already there)
    func trayEdit(_ addr: String, _ id: UUID) {
        guard let it = tray[addr]?.first(where: { $0.id == id }) else { return }
        let cur = drafts[addr] ?? ""
        drafts[addr] = cur.isEmpty ? it.text : cur + "\n" + it.text
        if !it.fileList.isEmpty { restoreTrayFiles(addr, it.fileList) }
        trayRemove(addr, id)
        AppLog.write("暂存：\(addr) 一条放回输入框")
    }

    /// [Send]: same path as Return (checks the state again; if it can't send, it stays in the stash with the reason)
    func traySend(_ addr: String, _ id: UUID, auto: Bool = false) {
        guard let it = tray[addr]?.first(where: { $0.id == id }), let b = backend else { return }
        // Step 4: with attachments, add the host paths; don't send until all are uploaded
        guard let text = trayComposed(it) else {
            let bad = it.fileList.filter { $0.remotePath == nil && (uploads[$0.id] == nil || uploads[$0.id]?.problem != nil) }
            notes[addr] = bad.isEmpty ? L("Attachments are still uploading; it sends when they finish")
                : L("Attachments not uploaded: %@ (%@). Click “Edit” to put the message back in the input box and add them again", bad.count, bad.first?.problem ?? uploads[bad.first!.id]?.problem ?? "")
            AppLog.write("暂存：\(addr) 一条的附件没全传好（传好 \(it.fileList.filter { $0.remotePath != nil }.count)/\(it.fileList.count)），不发")
            return
        }
        if b.sendFromTray(addr, text, auto: auto) {
            trayRemove(addr, id)
            AppLog.write("暂存：\(addr) 一条发出去了（原因 \(it.reason.label)\(auto ? "，自动补发" : "")）")
        }
    }

    /// Called by the backend when a new session is first idle or after a reconnect: sends what may go automatically, leaves a note for what has expired
    func trayAutoSend(_ addr: String, when reasons: Set<TrayItem.Reason>, statusMs: UInt64?) {
        guard let items = tray[addr] else { return }
        let now = Date()
        for it in items where reasons.contains(it.reason) {
            guard let until = it.autoUntil else { continue }
            // Step 4: attachments still uploading: don't send yet (trayFilesUpdated tries again when they finish), and don't count it as expired
            guard it.filesReady else { continue }
            if now <= until, it.reason != .offline || it.statusMs == nil || it.statusMs == statusMs {
                traySend(addr, it.id, auto: true)
            } else if let i = tray[addr]?.firstIndex(where: { $0.id == it.id }) {
                tray[addr]?[i].autoUntil = nil
                notes[addr] = it.reason == .offline ? L("Reconnected; this message hasn't been sent yet") : L("The session took longer to start than expected; the first message is still in the stash")
                AppLog.write("暂存：\(addr) 一条过了自动补发的期限（\(it.reason.label)），留着手动发")
            }
        }
    }

    // MARK: ↑ history

    func recordHistory(_ addr: String, _ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        var h = history[addr] ?? []
        h.removeAll { $0 == t }
        h.append(t)
        if h.count > SessionStore.maxHistory { h.removeFirst(h.count - SessionStore.maxHistory) }
        history[addr] = h
        historyIndex[addr] = nil
        scheduleStoreSave()
    }

    /// With an empty composer (or while browsing), ↑ takes the previous message and ↓ goes back; false = not handled (the text view moves the cursor)
    func historyStep(_ addr: String, _ step: Int) -> Bool {
        let h = history[addr] ?? []
        let cur = drafts[addr] ?? ""
        if let i = historyIndex[addr] {
            guard cur == h[safe: i] else { historyIndex[addr] = nil; return false }
            let n = i + step
            if n >= h.count {
                historyIndex[addr] = nil
                drafts[addr] = ""
            } else if n >= 0 {
                historyIndex[addr] = n
                drafts[addr] = h[n]
            }
            return true
        }
        guard step < 0, cur.isEmpty, !h.isEmpty else { return false }
        historyIndex[addr] = h.count - 1
        drafts[addr] = h[h.count - 1]
        AppLog.write("↑ 历史：\(addr) 第 \(h.count)/\(h.count) 条")
        return true
    }

    // MARK: / passthrough

    /// `/` first in an empty composer: one-shot passthrough, `/` goes to the terminal for the original menu; Return or Esc comes back (UI-PLAN-v5 E, slash type 1)
    func slashPassthrough(_ addr: String) {
        guard mode == .real, let b = backend?.boxes[addr], b.attachment != nil else { return }
        slashOneShot = true
        passthrough = true
        b.markKey()
        b.sendHuman(Data("/".utf8))
        AppLog.write("/ 直通：\(addr) 进一次性键盘直通，/ 已转给终端")
    }

    func endSlashPassthrough(_ why: String, esc: Bool = false) {
        guard slashOneShot else { return }
        slashOneShot = false
        passthrough = false
        AppLog.write("/ 直通：\(why)，回到输入框")
        // Esc = never mind: Claude Code closes its menu but leaves `/…` on the input line, and the next send would be stopped by “unsent text in the terminal”.
        // Clear it (ctrl+u) only if what is left on the input line starts with a slash; leave anything else alone
        guard esc, let addr = layout.focusedSession, let b = backend?.boxes[addr] else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            if let d = b.screenDraft(), d.hasPrefix("/") {
                b.sendHuman(Data([0x15]))
                AppLog.write("/ 直通：输入行里还留着「\(d)」，清掉（ctrl+u）")
            }
        }
    }

    // MARK: Esc interrupts only when pressed twice

    /// true = this Esc was used up
    func escInterrupt() -> Bool {
        guard let s = selected, s.status == .working, mode == .real else { return false }
        if let t = escHint[s.id], Date().timeIntervalSince(t) < 1.5 {
            escHint[s.id] = nil
            AppLog.write("Esc 第二下：中断 \(s.id)")
            interrupt(s.id)
        } else {
            escHint[s.id] = Date()
            AppLog.write("Esc 第一下：\(s.id) 在干活，标题条提示「再按一次 Esc 中断」")
            let id = s.id
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { [weak self] in
                if let t = self?.escHint[id], Date().timeIntervalSince(t) >= 1.5 { self?.escHint[id] = nil }
            }
        }
        return true
    }

    // MARK: Rename, end, archive, resume

    func beginRename(_ id: String) {
        guard mode == .real, let s = sessions.first(where: { $0.id == id }) else { return }
        renaming = RenameState(id: id, text: s.name)
        AppLog.write("改名：开始 \(id)（\(s.name)）")
    }

    func commitRename() {
        guard let r = renaming else { return }
        renaming = nil
        let t = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
        backend?.rename(r.id, to: t)
    }

    func cancelRename() {
        guard renaming != nil else { return }
        renaming = nil
        AppLog.write("改名：取消")
    }

    /// Ends a session (hc: hang up, then terminate, then kill). Asks first if it is working or waiting for you
    func endSession(_ id: String, confirm: Bool) {
        guard mode == .real, let s = sessions.first(where: { $0.id == id }), !s.ended else { return }
        if confirm, s.status == .working || s.status == .needsYou {
            let a = NSAlert()
            a.messageText = L("End %@?", s.name)
            a.informativeText = s.status == .working ? L("It's still working; ending it stops this turn halfway. The conversation stays on the host, so you can “Resume” later.")
                : L("It's waiting for your answer. After ending, the conversation stays on the host, so you can “Resume” later.")
            a.addButton(withTitle: L("End"))
            a.addButton(withTitle: L("Cancel"))
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        backend?.end(id)
    }

    /// Archive: an ended session is removed from the host (hc rm); a running one is ended first, then removed
    func archive(_ id: String) {
        guard mode == .real, let s = sessions.first(where: { $0.id == id }) else { return }
        if !s.ended {
            let a = NSAlert()
            a.messageText = L("End and archive %@?", s.name)
            a.informativeText = L("The session is still running. Archiving ends it and removes it from the host's session list. The conversation stays on the host (~/.claude/projects).")
            a.addButton(withTitle: L("End and Archive"))
            a.addButton(withTitle: L("Cancel"))
            if !ReviewMode.isOn, !CommandLine.arguments.contains("--dev-no-confirm") {
                guard a.runModal() == .alertFirstButtonReturn else { return }
            }
        }
        backend?.archive(id)
    }

    /// “Resume” in a pane whose session ended: new terminal, same directory and name, `claude --resume <conversation ID>`, back in the same pane
    func continueSession(_ id: String) {
        guard mode == .real else { return }
        let pane = layout.pane(showing: id) ?? layout.focus
        let g = paneGrid(pane)
        backend?.continueSession(id, pane: pane, cols: g.cols, rows: g.rows)
    }

    /// After a relaunch the pane's session is gone from the host: resume with the saved directory and conversation ID
    func continueGone(pane: Int) {
        guard mode == .real, let old = goneSessions[pane], let k = store.known[old] else { return }
        let g = paneGrid(pane)
        backend?.continueKnown(old: old, known: k, pane: pane, cols: g.cols, rows: g.rows)
    }

    /// The resumed session is ready: it goes into the same pane, and the draft and history move along
    func continued(old: String, new: String, pane: Int) {
        migrate(from: old, to: new)
        goneSessions[pane] = nil
        paneNotes[pane] = nil
        var l = layout
        if l.panes[pane] != nil {
            l.put(new, in: pane)
            l.setFocus(pane)
            layout = l
        } else {
            go(to: new)
        }
        recent.touch(new)
        AppLog.write("接着聊：\(old) → \(new) 放进格 \(pane)，布局 \(Self.describe(layout))")
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { i >= 0 && i < count ? self[i] : nil }
}
