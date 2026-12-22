import AppKit
import IsletKit
import SwiftUI

// MARK: - Step 3 UI: new session, ⌘K list, stash tray, the pane of an ended session (DESIGN.md §19)

/// New session: takes the focused pane's terminal area and shows WHERE (UI-PLAN-v5 B). The first message goes in the bar at the bottom (NewSessionBar)
struct NewSessionPanel: View {
    @ObservedObject var model: AppModel
    let width: CGFloat
    @FocusState private var whereFocused: Bool

    var body: some View {
        if let f = model.newSession {
            content(f)
        }
    }

    private func content(_ f: NewSessionForm) -> some View {
        let info = model.newSessionDirInfo
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("NEW SESSION").readout(.tag).foregroundStyle(Theme.t1)
                Text("on \(model.host?.name.uppercased() ?? "HOST")").readout(.label).foregroundStyle(Theme.t3)
                Spacer(minLength: 8)
                Button("ESC") { model.closeNewSession("点了 ESC") }
                    .buttonStyle(.plain)
                    .readout(.label)
                    .foregroundStyle(Theme.t3)
                    .help(L("Cancel (Esc)"))
            }
            // WHERE: the current session's folder by default; while typing, the list becomes path completion on the host
            HStack(spacing: 10) {
                Text("WHERE").readout(.label).foregroundStyle(Theme.t3).frame(width: Theme.s(52), alignment: .leading)
                TextField("~/work/…", text: Binding(
                    get: { model.newSession?.dir ?? "" },
                    set: { model.newSessionDirChanged($0, typed: true) }))
                    .textFieldStyle(.plain)
                    .font(Theme.mono(13))
                    .foregroundStyle(Theme.t1)
                    .focused($whereFocused)
                    .padding(.horizontal, 10)
                    .frame(height: Theme.s(30))
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.lift))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(f.stage == .dir ? Theme.coral.opacity(0.6) : Theme.ink(0.10), lineWidth: 1))
                    .background(DevMarker(id: "new-where"))
            }
            dirLine(f, info)
            Divider().overlay(Theme.ink(0.08))
            if f.resume { conversations(f) } else { dirList(f) }
            Spacer(minLength: 0)
            startRow(f, info)
            if let e = f.error {
                Text(e).font(Theme.ui(12)).foregroundStyle(Theme.amber).lineLimit(2)
            } else if let n = model.newSessionData.note {
                Text(n).font(Theme.ui(12)).foregroundStyle(Theme.t3).lineLimit(2)
            }
            Text(f.stage == .dir ? L("↑↓ select · Tab complete · ↩ use this folder · Esc cancel") : L("Write the first message below (optional), ↩ start session · Esc cancel"))
                .font(Theme.ui(11)).foregroundStyle(Theme.t3)
        }
        .padding(16)
        .frame(maxWidth: min(720, width), maxHeight: .infinity, alignment: .topLeading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.solid)
        .onAppear { if f.stage == .dir { whereFocused = true } }
        .onChange(of: model.newSession?.stage) { _, st in if st == .dir { whereFocused = true } }
        .onChange(of: whereFocused) { _, on in
            if on, model.newSession?.stage == .message { model.setNewSessionOption { $0.stage = .dir } }
        }
    }

    @ViewBuilder
    private func dirLine(_ f: NewSessionForm, _ info: HostDir?) -> some View {
        HStack(spacing: 8) {
            Spacer().frame(width: Theme.s(52))
            if let info {
                if info.isGit {
                    Symbol.branch.image(Theme.t3)
                    Text(info.branch ?? "git").font(Theme.mono(11)).foregroundStyle(Theme.t3)
                }
                let n = model.openCount(info.path)
                if n > 0 { Text(L("Open sessions: %@", n)).font(Theme.ui(11)).foregroundStyle(Theme.t3) }
                if !info.trusted {
                    Text(L("Claude hasn't been used here")).font(Theme.ui(11)).foregroundStyle(Theme.amber)
                }
            } else if !AppModel.trimSlash(f.dir).isEmpty {
                Text(model.newSessionData.completionFor.isEmpty ? L("Asking the host…") : L("No such folder on the host"))
                    .font(Theme.ui(11)).foregroundStyle(Theme.t3)
            }
        }
        .frame(height: Theme.s(16))
    }

    private func dirList(_ f: NewSessionForm) -> some View {
        let rows = model.newSessionRows
        return VStack(alignment: .leading, spacing: 2) {
            Text(f.edited ? L("Folders on the host") : L("Recent folders")).font(Theme.ui(11)).foregroundStyle(Theme.t3)
            if rows.isEmpty {
                Text(model.newSessionData.dirsLoaded || f.edited ? L("(none)") : L("Reading…")).font(Theme.ui(12)).foregroundStyle(Theme.t4)
                    .frame(height: Theme.s(24))
            }
            ForEach(Array(rows.prefix(8).enumerated()), id: \.element.id) { i, r in
                Button {
                    model.setNewSessionOption { $0.index = i }
                    model.confirmNewSessionDir()
                } label: {
                    HStack(spacing: 10) {
                        Text(i == f.index ? ">" : " ").font(Theme.code(12)).foregroundStyle(Theme.coral).frame(width: Theme.s(10))
                        Text(Self.tilde(r.path, home: model.newSessionData.completion?.home))
                            .font(Theme.mono(12, 600)).foregroundStyle(Theme.t1).lineLimit(1).truncationMode(.head)
                        Spacer(minLength: 8)
                        if let b = r.info?.branch {
                            Text(b).font(Theme.mono(11)).foregroundStyle(Theme.t3).lineLimit(1).truncationMode(.middle).frame(maxWidth: Theme.s(140), alignment: .trailing)
                        }
                        let n = model.openCount(r.path)
                        Text(n > 0 ? "\(n) open" : (r.info?.lastUsed.map(Self.ago) ?? ""))
                            .readout(.value).foregroundStyle(Theme.t3).frame(width: Theme.s(64), alignment: .trailing)
                    }
                    .padding(.horizontal, 6)
                    .frame(height: Theme.s(24))
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(i == f.index ? Theme.ink(0.10) : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func conversations(_ f: NewSessionForm) -> some View {
        let list = model.newSessionData.conversations
        let loaded = model.newSessionData.conversationsFor == AppModel.trimSlash(f.dir)
        return VStack(alignment: .leading, spacing: 2) {
            Text(L("Earlier conversations in this folder")).font(Theme.ui(11)).foregroundStyle(Theme.t3)
            if list.isEmpty || !loaded {
                Text(loaded ? L("(No earlier conversations in this folder)") : L("Pick a folder first (↩)")).font(Theme.ui(12)).foregroundStyle(Theme.t4).frame(height: Theme.s(24))
            } else {
                ForEach(Array(list.prefix(8).enumerated()), id: \.element.id) { i, c in
                    Button {
                        model.setNewSessionOption {
                            $0.index = i
                            $0.resumeId = c.sessionId
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Text(c.sessionId == f.resumeId ? ">" : " ").font(Theme.code(12)).foregroundStyle(Theme.coral).frame(width: Theme.s(10))
                            Text(c.title).font(Theme.ui(12, .medium)).foregroundStyle(Theme.t1).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(Self.ago(c.modified)).readout(.value).foregroundStyle(Theme.t3)
                        }
                        .padding(.horizontal, 6)
                        .frame(height: Theme.s(24))
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(c.sessionId == f.resumeId ? Theme.ink(0.10) : .clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func startRow(_ f: NewSessionForm, _ info: HostDir?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Text("START").readout(.label).foregroundStyle(Theme.t3).frame(width: Theme.s(52), alignment: .leading)
                radio(L("New"), on: !f.resume) { model.setNewSessionResume(false) }
                radio(L("Resume earlier"), on: f.resume) { model.setNewSessionResume(true) }
            }
            if !f.resume, let info, info.isGit {
                HStack(spacing: 8) {
                    Spacer().frame(width: Theme.s(52))
                    // claude --worktree needs an already trusted folder (its words: Workspace trust not yet accepted…, logs/step3/B-app.log)
                    Toggle(L("In a new git worktree (claude --worktree)"), isOn: Binding(
                        get: { info.trusted && (model.newSession?.options.worktree ?? false) },
                        set: { v in model.setNewSessionOption { $0.options.worktree = v } }))
                        .toggleStyle(.checkbox)
                        .font(Theme.ui(12))
                        .foregroundStyle(Theme.t2)
                        .disabled(!info.trusted)
                    if !info.trusted {
                        Text(L("Available after you've opened it here once and answered “Trust”")).font(Theme.ui(11)).foregroundStyle(Theme.t3)
                    }
                }
            }
            if let info, !info.trusted {
                HStack(spacing: 8) {
                    Spacer().frame(width: Theme.s(52))
                    Toggle(L("First time using Claude in this folder: answer “Trust this folder” for you when the session starts"), isOn: Binding(
                        get: { model.newSession?.autoTrust ?? true },
                        set: { v in model.setNewSessionOption { $0.autoTrust = v } }))
                        .toggleStyle(.checkbox)
                        .font(Theme.ui(12))
                        .foregroundStyle(Theme.t2)
                        .help(L("Unchecked: the trust prompt shows on the approval bar as usual and you click it"))
                }
            }
        }
    }

    private func radio(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Circle().strokeBorder(on ? Theme.coral : Theme.t3, lineWidth: 1.5)
                    .background(Circle().fill(on ? Theme.coral : .clear).padding(3))
                    .frame(width: Theme.s(12), height: Theme.s(12))
                Text(title).font(Theme.ui(12, .medium)).foregroundStyle(on ? Theme.t1 : Theme.t2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    static func tilde(_ p: String, home: String?) -> String {
        let h = home ?? NSHomeDirectory()
        if !h.isEmpty, p == h { return "~" }
        if !h.isEmpty, p.hasPrefix(h + "/") { return "~" + p.dropFirst(h.count) }
        return p
    }

    static func ago(_ d: Date) -> String {
        let s = max(0, Date().timeIntervalSince(d))
        if s < 3600 { return "\(Int(s / 60))M AGO" }
        if s < 86400 { return "\(Int(s / 3600))H AGO" }
        return "\(Int(s / 86400))D AGO"
    }
}

/// Bottom bar for a new session: first message, plus model, effort and permission mode where the mode label usually is (keeps the last choice)
struct NewSessionBar: View {
    @ObservedObject var model: AppModel
    var compact = false
    var width: CGFloat = .infinity
    @State private var fieldHeight: CGFloat = 22

    private var baseHeight: CGFloat { compact ? Theme.s(40) : Theme.composerHeight }

    var body: some View {
        let f = model.newSession
        let shape = RoundedRectangle(cornerRadius: compact ? 12 : Theme.islandRadius, style: .continuous)
        let text = Binding(get: { model.drafts[AppModel.newSessionField] ?? "" }, set: { model.drafts[AppModel.newSessionField] = $0 })
        HStack(alignment: .bottom, spacing: 8) {
            ZStack(alignment: .topLeading) {
                if text.wrappedValue.isEmpty {
                    // In a split pane the long version doesn't fit next to the menus: use the short one instead of cutting it off
                    ViewThatFits(in: .horizontal) {
                        Text(f?.resume == true ? L("First message when resuming (optional)…") : L("First message (optional; ↩ just starts the session)…")).fixedSize()
                        Text(L("First message (optional)…")).fixedSize()
                        Text(L("First message…"))
                    }
                    .lineLimit(1)
                    .font(Theme.ui(14)).foregroundStyle(Theme.t3).padding(.top, 2).allowsHitTesting(false)
                }
                ComposerField(address: AppModel.newSessionField, text: text, height: $fieldHeight, submitsEmpty: true,
                              grabsFocus: false) {
                    model.submitNewSession()
                }
                .frame(height: fieldHeight)
            }
            .padding(.vertical, 5)
            if !compact || width >= 560 {
                optionMenu("MODEL", value: f?.options.model ?? "", choices: [("", L("Default"))] + model.newSessionData.models.map { ($0.id, $0.name) }) { v in
                    model.setNewSessionOption { $0.options.model = v }
                }
            }
            optionMenu("EFFORT", value: f?.options.effort ?? "", choices: [("", L("Default"))] + ClaudeLaunch.efforts.map { ($0, $0) }) { v in
                model.setNewSessionOption { $0.options.effort = v }
            }
            optionMenu("MODE", value: f?.options.permission ?? "", choices: [("", L("Default"))] + ClaudeLaunch.permissionModes.map { ($0, $0) }) { v in
                model.setNewSessionOption { $0.options.permission = v }
            }
            Button {
                model.submitNewSession()
            } label: {
                ZStack {
                    Circle().fill(Theme.coral)
                    if f?.creating == true {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.up").font(.system(size: Theme.s(13), weight: .medium)).foregroundStyle(Theme.onFill(0.9))
                    }
                }
                .frame(width: Theme.s(32), height: Theme.s(32))
            }
            .buttonStyle(.plain)
            .help(L("Start session (↩)"))
        }
        .padding(.leading, compact ? 10 : 16)
        .padding(.trailing, compact ? 4 : 10)
        .padding(.vertical, compact ? 4 : 10)
        .frame(height: min(max(baseHeight, fieldHeight + Theme.s(compact ? 18 : 30)), 200))
        .modifier(ComposerSurface(shape: shape, compact: compact, multiline: fieldHeight > 22))
        .overlay(shape.strokeBorder(Theme.coral.opacity(f?.stage == .message ? 0.55 : 0.18), lineWidth: 1))
        .overlay(alignment: .bottom) {
            // Step 4: attachments of this new-session pane (uploaded once the session is up, sent with the first message)
            if !(model.attachments[AppModel.newSessionField] ?? []).isEmpty {
                let h = min(max(baseHeight, fieldHeight + Theme.s(compact ? 18 : 30)), 200)
                AttachmentStrip(model: model, address: AppModel.newSessionField)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(height: h, alignment: .bottom)
                    .offset(y: -(h + 6))
            }
        }
    }

    private func optionMenu(_ label: String, value: String, choices: [(String, String)], set: @escaping (String) -> Void) -> some View {
        Menu {
            ForEach(choices, id: \.0) { c in
                Button(c.1 + (c.0 == value ? "  ✓" : "")) { set(c.0) }
            }
        } label: {
            HStack(spacing: 4) {
                Text(label).readout(.label).foregroundStyle(Theme.t3)
                Text((choices.first { $0.0 == value }?.1 ?? value).uppercased()).readout(.label).foregroundStyle(Theme.t1)
            }
            .padding(.horizontal, 7)
            .frame(height: Theme.s(22))
            .background(Capsule().fill(Theme.lift))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(height: Theme.s(32))
    }
}

/// ⌘K: the query field (takes the composer's row); the list grows upward from it
struct PaletteQueryRow: View {
    @ObservedObject var model: AppModel
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            Text(">").font(Theme.code(14, 600)).foregroundStyle(Theme.coral)
            TextField(L("Find a session or action"), text: Binding(get: { model.palette?.query ?? "" }, set: { q in
                guard var p = model.palette else { return }
                p.query = q
                p.index = 0
                model.palette = p
            }))
            .textFieldStyle(.plain)
            .font(Theme.ui(14))
            .foregroundStyle(Theme.t1)
            .focused($focused)
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                Keycap(keys: "↩")
                Text(L("Go")).font(Theme.ui(12, .medium)).foregroundStyle(Theme.ink(0.55))
                Text("·").font(Theme.ui(12)).foregroundStyle(Theme.t4)
                Keycap(keys: "Esc")
                Text(L("Back to draft")).font(Theme.ui(12, .medium)).foregroundStyle(Theme.ink(0.55))
            }
            .fixedSize()
        }
        .padding(.horizontal, 16)
        .onAppear { focused = true }
    }
}

struct PaletteList: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let items = model.paletteItems
        let sel = model.palette?.index ?? 0
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(items.prefix(14).enumerated()), id: \.element.id) { i, it in
                Button { model.paletteChoose(i) } label: { row(it, selected: i == sel) }
                    .buttonStyle(.plain)
            }
            if items.isEmpty {
                Text(L("No matches")).font(Theme.ui(12)).foregroundStyle(Theme.t3).frame(height: Theme.s(28)).padding(.horizontal, 12)
            }
        }
        .padding(6)
        .background(shape.fill(Theme.lift))
        .background(shape.fill(Theme.solid))
        .overlay(shape.strokeBorder(Theme.edgeSolid, lineWidth: 1))
    }

    @ViewBuilder
    private func row(_ it: PaletteItem, selected: Bool) -> some View {
        HStack(spacing: 10) {
            switch it {
            case let .session(s, n):
                Circle().fill(s.mascotColor).frame(width: Theme.lampSize, height: Theme.lampSize)
                Text(s.name).font(Theme.code(12, 600)).foregroundStyle(Theme.t1).lineLimit(1).frame(width: Theme.s(150), alignment: .leading)
                Text(Self.line(s)).font(Theme.code(12)).foregroundStyle(s.status == .needsYou ? Theme.amber : Theme.t2).lineLimit(1)
                Spacer(minLength: 8)
                Text(s.status.label).readout(.label).foregroundStyle(s.status == .needsYou ? Theme.amber : Theme.t3)
                Text(s.elapsed).readout(.value).foregroundStyle(Theme.t3).frame(width: Theme.s(34), alignment: .trailing)
                Text(n.map { "#\($0)" } ?? "").readout(.value).foregroundStyle(Theme.t4).frame(width: Theme.s(24), alignment: .trailing)
            case let .action(_, icon, title, key):
                Image(systemName: icon).font(.system(size: Theme.s(11), weight: .medium)).foregroundStyle(Theme.t2).frame(width: Theme.s(14))
                Text(title).font(Theme.ui(12, .medium)).foregroundStyle(Theme.t1).lineLimit(1)
                Spacer(minLength: 8)
                if let key { Keycap(keys: key, color: Theme.t3) }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: Theme.s(28))
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(selected ? Theme.ink(0.10) : .clear))
        .contentShape(Rectangle())
    }

    /// Second column of a session row: what it's waiting for (no approving from the list), what it's working on, or how it ended
    static func line(_ s: Session) -> String {
        if let p = s.permission { return "\(p.tool) \(p.command)" }
        if let q = s.question { return q }
        if let a = s.activity { return a.verb.isEmpty ? a.target : "\(a.verb) \(a.target)" }
        if s.status == .done || s.status == .stopped, let sm = s.summary { return (s.status == .stopped ? "stopped: " : "done: ") + sm }
        return s.prompt
    }
}

/// Stash tray: one row per item above the composer, with reason, first line and [Send][Edit][×] (UI-PLAN-v5 E item 4)
struct TrayList: View {
    @ObservedObject var model: AppModel
    let address: String

    var body: some View {
        let items = model.tray[address] ?? []
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(spacing: 1) {
            ForEach(items) { it in
                HStack(spacing: 8) {
                    Text("NOT SENT").readout(.label).foregroundStyle(Theme.amber)
                    Text(it.reason.label).font(Theme.ui(11, .medium)).foregroundStyle(Theme.t2)
                    if !it.fileList.isEmpty {
                        // Step 4: how many attachments are uploaded; red if one has a problem
                        let ready = it.fileList.filter { $0.remotePath != nil }.count
                        let bad = it.fileList.contains { $0.problem != nil && $0.remotePath == nil }
                        Text(bad ? L("Files %@/%@ · some failed", ready, it.fileList.count) : L("Files %@/%@", ready, it.fileList.count))
                            .readout(.value)
                            .foregroundStyle(bad ? Theme.danger : Theme.t3)
                            .fixedSize()
                            .help(it.fileList.map { L("%@: %@", $0.name, $0.remotePath ?? $0.problem ?? L("uploading")) }.joined(separator: "\n"))
                    }
                    Text(it.firstLine).font(Theme.code(12)).foregroundStyle(Theme.t1).lineLimit(1).truncationMode(.tail).help(it.text)
                    Spacer(minLength: 8)
                    Button(L("Send")) { model.traySend(address, it.id) }.buttonStyle(SecondaryButtonStyle(minWidth: 44))
                        .background(DevMarker(id: "tray-send-\(address)"))
                    Button(L("Edit")) { model.trayEdit(address, it.id) }.buttonStyle(PlainTextButtonStyle())
                    Button { model.trayRemove(address, it.id) } label: {
                        Image(systemName: "xmark").font(.system(size: Theme.s(9), weight: .bold)).foregroundStyle(Theme.t3).frame(width: Theme.s(18), height: Theme.s(18))
                    }
                    .buttonStyle(.plain)
                    .help(L("Delete this"))
                }
                .padding(.horizontal, 12)
                .frame(height: Theme.s(32))
            }
        }
        .background(shape.fill(Theme.lift))
        .background(shape.fill(Theme.solid))
        .overlay(shape.strokeBorder(Theme.ink(0.14), lineWidth: 1))
    }
}

/// The session ended: a Resume / Archive bar at the bottom of its pane (the last frame is still above it)
struct EndedBar: View {
    let session: Session
    @ObservedObject var model: AppModel
    var compact = true

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: compact ? 12 : Theme.islandRadius, style: .continuous)
        HStack(spacing: 10) {
            Circle().fill(Theme.danger).frame(width: 6, height: 6)
            Text(L("Session has ended")).font(Theme.ui(13, .semibold)).foregroundStyle(Theme.t1).fixedSize()
            Text(session.summary ?? "").font(Theme.code(12)).foregroundStyle(Theme.t3).lineLimit(1).layoutPriority(-1)
            Spacer(minLength: 8)
            Button(L("Archive")) { model.archive(session.id) }
                .buttonStyle(SecondaryButtonStyle(minWidth: 52))
                .help(L("Remove from the host's session list (the conversation stays in ~/.claude/projects)"))
                .background(DevMarker(id: "archive-\(session.id)"))
            Button(L("Resume")) { model.continueSession(session.id) }
                .buttonStyle(PrimaryButtonStyle(minWidth: 72))
                .help(L("Continue this conversation in the same folder (claude --resume)"))
                .background(DevMarker(id: "continue-\(session.id)"))
        }
        .padding(.leading, 14)
        .padding(.trailing, compact ? 6 : 12)
        .frame(height: compact ? Theme.s(40) : Theme.composerHeight)
        .background(shape.fill(Theme.lift))
        .background(shape.fill(Theme.solid))
        .overlay(shape.strokeBorder(Theme.ink(0.18), lineWidth: 1))
    }
}
