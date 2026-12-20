// 第 3 步的自测和实测：会话起名、claude 启动参数、⌘K 排序、输入条上移量、画面内容行数、标签；新建会话用的主机读数
import CoreGraphics
import Foundation
import IsletKit

// MARK: - 不连网的自测

func selftestStep3() {
    // 起名：目录最后一段、非法字符换成 -、同一目录第二个先带分支再带序号
    check("name.sanitize", SessionNaming.sanitize("My Project (v2)") == "my-project-v2", SessionNaming.sanitize("My Project (v2)"))
    check("name.cjk", SessionNaming.unique(forDirectory: "/tmp/中文目录", branch: nil, taken: []) == "claude",
          SessionNaming.unique(forDirectory: "/tmp/中文目录", branch: nil, taken: []))
    check("name.first", SessionNaming.unique(forDirectory: "/tmp/islet4-a", branch: "main", taken: []) == "islet4-a")
    check("name.branch", SessionNaming.unique(forDirectory: "/tmp/islet4-a", branch: "feat/x", taken: ["islet4-a"]) == "islet4-a-feat-x")
    check("name.seq", SessionNaming.unique(forDirectory: "/tmp/islet4-a", branch: nil, taken: ["islet4-a", "islet4-a-2"]) == "islet4-a-3")
    let long = SessionNaming.unique(forDirectory: "/x/" + String(repeating: "a", count: 40), branch: nil, taken: [String(repeating: "a", count: 28)])
    check("name.len", long.count <= 32 && SessionNaming.isValid(long), long)
    // 反向：带空格的名字必须判不合法
    check("name.reverse", !SessionNaming.isValid("a b"))

    // 启动参数（mini 上 claude --help 2.1.353 核对过的那几个）
    let fresh = ClaudeLaunch(claudePath: "/c", start: .fresh(sessionId: "S"), model: "opus", effort: "high", permissionMode: "plan", worktree: true)
    check("argv.fresh", fresh.argv == ["/c", "--session-id", "S", "--model", "opus", "--effort", "high", "--permission-mode", "plan", "--worktree"],
          fresh.argv.joined(separator: " "))
    let res = ClaudeLaunch(claudePath: "/c", start: .resume("R"), effort: "bogus", permissionMode: "bypassPermissions", worktree: true)
    check("argv.resume-filters", res.argv == ["/c", "--resume", "R"], res.argv.joined(separator: " "))
    let cont = ClaudeLaunch.resumeArgv(from: ["/c", "--session-id", "S", "--model", "opus", "--worktree", "--effort", "max"], sessionId: "S2")
    check("argv.continue", cont == ["/c", "--resume", "S2", "--model", "opus", "--effort", "max"], cont.joined(separator: " "))
    let fr = ClaudeLaunch.freshArgv(fromResume: cont)
    check("argv.fresh-fallback", fr == ["/c", "--session-id", "S2", "--model", "opus", "--effort", "max"], fr.joined(separator: " "))
    let cont2 = ClaudeLaunch.resumeArgv(from: ["claude"], sessionId: nil)
    check("argv.continue-last", cont2 == ["claude", "--continue"], cont2.joined(separator: " "))

    // ⌘K 排序：等你的（等得久的在前）> 做完没看 > 停了没看 > 干活（最近用过在前）> 其余；当前会话不排第一
    typealias E = PaletteOrder.Entry
    let items = [
        E(id: "work-old", urgency: .working, sinceMs: 1, recentRank: 3),
        E(id: "wait-new", urgency: .waiting, sinceMs: 200, recentRank: nil),
        E(id: "done", urgency: .doneUnread, sinceMs: 5, recentRank: nil),
        E(id: "wait-old", urgency: .waiting, sinceMs: 100, recentRank: nil),
        E(id: "work-recent", urgency: .working, sinceMs: 9, recentRank: 0),
        E(id: "idle", urgency: .other, sinceMs: 0, recentRank: 1),
        E(id: "stopped", urgency: .stoppedUnread, sinceMs: 0, recentRank: nil),
    ]
    let order = PaletteOrder.order(items, current: "idle")
    check("palette.order", order == ["wait-old", "wait-new", "done", "stopped", "work-recent", "work-old", "idle"], "\(order)")
    let order2 = PaletteOrder.order(items, current: "wait-old")
    check("palette.current-not-first", order2.first == "wait-new" && order2.last == "wait-old", "\(order2)")

    // 输入条上移量：只占上半截的画面不移；内容到底时移满 46；中间移到刚好露出来
    let cell: CGFloat = 14.5, pad: CGFloat = 12, h: CGFloat = 400, bar: CGFloat = 46
    check("shift.short", BarShift.needed(contentRows: 10, cellHeight: cell, padTop: pad, viewHeight: h, bar: bar) == 0)
    // 400 pt 高的终端整屏是 25 行（(400-24)/14.5 取整）：写满时底边 374.5，要露出来只需移 21（原来一律 46，多移了 25）
    let full = BarShift.needed(contentRows: 25, cellHeight: cell, padTop: pad, viewHeight: h, bar: bar)
    check("shift.fullscreen", full == 21, "\(full)")
    // 上限：算出来超过 46 也只移 46
    let cap = BarShift.needed(contentRows: 30, cellHeight: cell, padTop: pad, viewHeight: h, bar: bar)
    check("shift.cap", cap == 46, "\(cap)")
    // 22 行：底边 12+22*14.5=331，可用 400-46=354 → 不移；24 行：360 → 移 6
    check("shift.edge", BarShift.needed(contentRows: 22, cellHeight: cell, padTop: pad, viewHeight: h, bar: bar) == 0
          && BarShift.needed(contentRows: 24, cellHeight: cell, padTop: pad, viewHeight: h, bar: bar) == 6)
    check("shift.unknown", BarShift.needed(contentRows: 0, cellHeight: cell, padTop: pad, viewHeight: h, bar: bar) == 0)

    // 画面内容行数：最后一行有字的行和光标行取大
    let sm = ScreenModel(cols: 20, rows: 10)
    sm.feed(Data("a\r\nb\r\nc".utf8))
    check("rows.text", sm.contentRows() == 3, "\(sm.contentRows())")
    sm.feed(Data("\r\n".utf8))
    check("rows.cursor", sm.contentRows() == 4, "光标在第 4 行：\(sm.contentRows())")
    sm.feed(Data("\u{1b}[9;1Hz".utf8))
    check("rows.bottom", sm.contentRows() == 9, "\(sm.contentRows())")
    let empty = ScreenModel(cols: 20, rows: 10)
    check("rows.empty", empty.contentRows() == 1, "空屏光标在第 1 行：\(empty.contentRows())")

    // 标签：hc 的 labels 对象 → 改过的名字、对话号；改名事件
    var t = HCTerminal(json: .object(["address": .string("t9"), "name": .string("islet4-a"),
                                      "labels": .object(["islet.title": .string("改过的名字"), "islet.sid": .string("abc")])]))
    check("labels.parse", t.shownName == "改过的名字" && t.claudeSessionId == "abc", "\(t.shownName) \(t.claudeSessionId ?? "nil")")
    t.apply(type: "labels", data: .object(["labels": .object(["islet.sid": .string("abc")])]))
    check("labels.event", t.shownName == "islet4-a", t.shownName)
    check("hex", HexArg.encode("/tmp/a b") == "2f746d702f612062", HexArg.encode("/tmp/a b"))
}

// MARK: - 连 mini：新建会话用的读数（最近用过的目录、补全、历史对话、模型清单）

/// 只读。日志里只写个数，和 /tmp/islet4 开头的目录（测试目录）；别的目录不打印
func cmdStep3(_ o: Opts) async throws {
    let c = try await connectDirect(o)
    let hs = try await HostStats.start(on: c.transport, claudePath: o.claude, hcPath: o.hc)
    var t0 = Date()
    let dirs = try await hs.recentDirs()
    log("step3: 最近用过的目录 \(dirs.count) 个，\(f0(ms(t0))) ms；其中测试目录 \(dirs.filter { $0.path.contains("/islet4-") }.map { "\($0.path) 信任=\($0.trusted)" })")
    check("step3.dirs", !dirs.isEmpty, "\(dirs.count)")
    check("step3.dirs-exist", dirs.allSatisfy { !$0.path.isEmpty }, "")
    t0 = Date()
    let comp = try await hs.complete("/tmp/islet4-")
    log("step3: 补全 /tmp/islet4- → \(comp.items) 另有 \(comp.more)，\(f0(ms(t0))) ms")
    check("step3.complete", comp.items.allSatisfy { $0.hasPrefix("/private/tmp/islet4-") || $0.hasPrefix("/tmp/islet4-") }, "\(comp.items)")
    let tmp = try await hs.complete("/tmp")
    check("step3.complete-dir", tmp.dir != nil, "/tmp 是目录：\(tmp.dir.map { "信任=\($0.trusted) git=\($0.isGit)" } ?? "nil")")
    let none = try await hs.complete("/tmp/islet4-没有这个目录/")
    check("step3.complete-missing", none.dir == nil && none.items.isEmpty, "\(none.items)")
    let home = try await hs.complete("~/")
    check("step3.complete-home", !home.items.isEmpty && !home.home.isEmpty, "~/ 下 \(home.items.count) 项")
    t0 = Date()
    let models = try await hs.models()
    log("step3: 模型 \(models.map { "\($0.id)（\($0.name)，思考强度 \($0.efforts)）" })，\(f0(ms(t0))) ms")
    check("step3.models", !models.isEmpty, "\(models.count)")
    for d in o.step3Dirs {
        t0 = Date()
        let cv = try await hs.conversations(cwd: d)
        log("step3: \(d) 下以前的对话 \(cv.count) 段，\(f0(ms(t0))) ms：\(cv.map { "\($0.sessionId.prefix(8)) \($0.title)" })")
    }
    hs.close()
}
