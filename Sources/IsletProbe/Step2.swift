// 第 2 步的自测和实测：读数助手、额度解析、格的布局、三种 attach 对尺寸的影响
import Foundation
import IsletKit

// MARK: - 不连网的自测

func selftestStep2() {
    // 额度：格式照 E13 第 2 次实测的原话（DESIGN.md 第 17 节），时区换成了示例值 Asia/Tokyo（+09，没有夏令时）
    let now = ISO8601DateFormatter().date(from: "2026-12-19T04:40:00Z")!
    let lines = [
        "Current session: 2% used · 24m of 5h · resets Dec 19 at 6pm (Asia/Tokyo)",
        "Current week (all models): 12% used · day 7 of 7 · resets Dec 20 at 6am (Asia/Tokyo)",
        "Current week (Fable): 8% used · resets Dec 20 at 6am (Asia/Tokyo)",
    ]
    let q = QuotaReading.parse(lines: lines, now: now)
    let iso = ISO8601DateFormatter()
    check("quota.count", q.windows.count == 3, "\(q.windows.map(\.title))")
    check("quota.session", q.session?.usedPercent == 2 && q.session?.resetsAt.map(iso.string) == "2026-12-19T09:00:00Z",
          "\(q.session?.usedPercent ?? -1)% \(q.session?.resetsAt.map(iso.string) ?? "nil")")
    check("quota.week", q.week?.usedPercent == 12 && q.week?.resetsAt.map(iso.string) == "2026-12-19T21:00:00Z",
          "\(q.week?.title ?? "nil") \(q.week?.resetsAt.map(iso.string) ?? "nil")")
    // 5 小时窗口 18:00（+09）重置、现在 13:40（+09）：还剩 4 小时 20 分，已过 40 分钟
    let el = q.session?.elapsedFraction(now: now) ?? -1
    check("quota.elapsed", abs(el - 40.0 / 300) < 0.001, String(format: "%.4f", el))
    // 反向：时区写错（按本机时区解析）结果必须不同，证明时区真的参与了计算
    var wrongTZ = lines[0].replacingOccurrences(of: " (Asia/Tokyo)", with: "")
    wrongTZ = wrongTZ.replacingOccurrences(of: "6pm", with: "6pm (Pacific/Honolulu)")
    let q2 = QuotaReading.parse(lines: [wrongTZ], now: now)
    check("quota.reverse-tz", q2.session?.resetsAt != q.session?.resetsAt, "\(q2.session?.resetsAt.map(iso.string) ?? "nil")")
    // 跨年：12 月 30 日说「Jan 2」是明年
    let dec30 = iso.date(from: "2026-12-30T10:00:00Z")!
    let jan = QuotaReading.parseReset("Jan 2 at 9am (UTC)", now: dec30).map(iso.string)
    check("quota.year-wrap", jan == "2027-01-02T09:00:00Z", jan ?? "nil")
    let timeOnly = QuotaReading.parseReset("6pm (UTC)", now: iso.date(from: "2026-12-19T19:00:00Z")!).map(iso.string)
    check("quota.time-only", timeOnly == "2026-12-20T18:00:00Z", timeOnly ?? "nil")
    check("quota.garbage", QuotaReading.parse(lines: ["What's contributing", "Current session: n/a"]).windows.isEmpty)

    // 模型名和 token 写法
    check("model.name", SessionStats.nameFromId("claude-opus-5-5") == "Opus 5.5"
        && SessionStats.nameFromId("claude-haiku-4-5-20251001") == "Haiku 4.5", SessionStats.nameFromId("claude-haiku-4-5-20251001"))
    check("tokens.fmt", SessionStats.tokens(270_000) == "270K" && SessionStats.tokens(1_000_000) == "1M" && SessionStats.tokens(1_250_000) == "1.2M"
        && SessionStats.tokens(512) == "512", "\(SessionStats.tokens(1_250_000))")
    let st = SessionStats(json: ["p": 1, "m": "claude-opus-5-5", "in": 100_000, "max": 1_000_000, "at": "2026-12-19T04:52:31.811Z"])
    check("stats.fraction", st.contextFraction == 0.25 && st.at != nil && st.displayModel == "Opus 5.5", "\(st.contextFraction ?? -1)（分母 400K）")
    let st2 = SessionStats(json: ["p": 1, "in": 100_000, "max": 200_000])
    let st3 = SessionStats(json: ["p": 1, "in": 100_000, "max": 1_000_000, "acw": 800_000])
    check("stats.window", st2.contextWindow == 200_000 && st3.contextWindow == 800_000, "\(st2.contextWindow ?? -1) \(st3.contextWindow ?? -1)")
    // 命令行：脚本以 base64 传，没有会被 shell 改写的字符
    let cmd = HostStatsScript.command(claudePath: "/Users/x/.local/bin/claude", hcPath: "/Users/x/.local/bin/hc")
    check("stats.command", cmd.hasPrefix("exec /usr/bin/perl ") && cmd.count < 64 * 1024, "\(cmd.count) 字节")

    // 格的布局：统一的「去某个会话」规则
    var l = PaneLayout()
    l.go(to: "t1")
    check("pane.single", l.isSingle && l.focusedSession == "t1")
    l.setPassthrough(true)
    let swapped = l.go(to: "t2")
    check("pane.swap", swapped == "t1" && l.focusedSession == "t2" && !l.focused.passthrough, "换下 \(swapped ?? "nil")")
    let right = l.split(l.focus, axis: .horizontal, session: "t3")!
    check("pane.split", l.order.count == 2 && l.focus == right && l.visibleSessions == ["t2", "t3"], "\(l.visibleSessions)")
    l.setPassthrough(true)
    l.go(to: "t2") // 已在左格：只移焦点，不换
    check("pane.go-existing", l.focusedSession == "t2" && l.visibleSessions == ["t2", "t3"] && l.panes[right]?.passthrough == false,
          "焦点 \(l.focusedSession ?? "nil")，离开的格直通 \(l.panes[right]?.passthrough ?? true)")
    l.go(to: "t4") // 不在分屏区：换进焦点格（左格），t2 退回侧栏
    check("pane.go-new", l.visibleSessions == ["t4", "t3"], "\(l.visibleSessions)")
    l.sessionGone("t3")
    check("pane.gone-keeps-pane", l.order.count == 2 && l.visibleSessions == ["t4"])
    l.close(right)
    check("pane.close", l.isSingle && l.focusedSession == "t4")
    l.close(l.focus)
    check("pane.close-last-noop", l.isSingle, "只剩一格时不收")

    selftestSplitGeometry()

    // 最近用过（⌃Tab）
    var r = RecentList()
    for s in ["a", "b", "c"] { r.touch(s) }
    check("recent.order", r.items == ["c", "b", "a"])
    check("recent.step", r.candidate(step: 1, alive: ["a", "b", "c"]) == "b" && r.candidate(step: 2, alive: ["a", "b", "c"]) == "a"
        && r.candidate(step: 3, alive: ["a", "b", "c"]) == "c" && r.candidate(step: -1, alive: ["a", "b", "c"]) == "a")
    check("recent.skip-dead", r.candidate(step: 1, alive: ["a", "c"]) == "a")
}

// MARK: - stats：读数助手实测

func cmdStats(_ o: Opts) async throws {
    let c = try await connectDirect(o)
    let t0 = Date()
    let hs = try await HostStats.start(on: c.transport, claudePath: o.claude, hcPath: o.hc)
    log("stats: 助手起来了 \(f0(ms(t0))) ms（命令 \(HostStatsScript.command(claudePath: o.claude, hcPath: o.hc).count) 字节）")
    check("stats.start", true)
    // 额度要经 hc exec 跑 claude：先用不花额度的 auth status 确认这条路是登录状态
    let auth = try await hs.authCheck()
    check("stats.auth-via-hc", auth.loggedIn && auth.via == "hc", "loggedIn=\(auth.loggedIn) via=\(auth.via) \(auth.ms) ms")
    var round = 0
    repeat {
        let ts = try await c.client.list()
        let pids = ts.compactMap(\.pid)
        let b0 = hs.bytesIn
        let t1 = Date()
        let items = try await hs.stat(pids: pids, all: round == 0)
        let took = ms(t1)
        log("stats: 第 \(round + 1) 轮 \(pids.count) 个进程，回 \(items.count) 项，\(hs.bytesIn - b0) 字节，\(f0(took)) ms")
        for it in items {
            let t = ts.first { $0.pid == it.pid }
            let name = t?.displayName ?? "?"
            var line = "  \(t?.address ?? "?") \(name) pid=\(it.pid)"
            if let e = it.error { line += " err=\(e)"; log(line); continue }
            line += " model=\(it.model ?? "-")（\(it.displayModel ?? "-")）effort=\(it.effort ?? "-")"
            line += " ctx=\(it.inputTokens.map(SessionStats.tokens) ?? "-")/\(it.contextWindow.map(SessionStats.tokens) ?? "-")（模型上限 \(it.maxTokens.map(SessionStats.tokens) ?? "-")）"
            line += it.contextFraction.map { String(format: "（%.1f%%）", $0 * 100) } ?? ""
            line += " at=\(it.at.map { "\(Int(Date().timeIntervalSince($0)))s 前" } ?? "-") 状态=\(it.claudeStatus ?? "-") 模式=\(it.permissionMode ?? "-")"
            if name.hasPrefix(o.showTextPrefix) {
                line += " last=\(it.last ?? "-") tool=\(it.tool ?? "-") target=\(it.target ?? "-") text=\(it.text ?? "-")"
            } else {
                line += " last=\(it.last ?? "-")（不是测试会话，不打印原文）"
            }
            log(line)
        }
        if round == 0 {
            check("stats.items", items.count == pids.count, "\(items.count)/\(pids.count)")
            // 第二次不带 all：没变化的不回
            let b1 = hs.bytesIn
            let again = try await hs.stat(pids: pids)
            check("stats.unchanged-empty", again.isEmpty, "第二次回 \(again.count) 项，\(hs.bytesIn - b1) 字节")
        }
        round += 1
        if o.watch > 0 { await sleepS(o.watch) }
    } while o.watch > 0 && round < 60
    if o.usageOnce {
        let t2 = Date()
        let (q, raw) = try await hs.usage()
        log("usage: \(f0(ms(t2))) ms（主机上 \(q.ms ?? -1) ms），\(raw.count) 行")
        for l in raw { log("  \(l)") }
        for w in q.windows {
            log("  解析：\(w.title) \(w.usedPercent)% 重置 \(w.resetsAt.map { "\($0)" } ?? w.resetsText ?? "-") 已过 \(w.elapsedFraction().map { String(format: "%.3f", $0) } ?? "-")")
        }
        check("usage.parsed", q.session != nil && q.week != nil, "\(q.windows.count) 个窗口")
    }
    log("stats: 一共收 \(hs.bytesIn) 字节、发 \(hs.bytesOut) 字节")
    hs.close()
    c.close()
}

// MARK: - attachmodes：三种 attach 对远端尺寸的影响（15.7 第 1 条）

final class ViewerRec: @unchecked Sendable {
    let name: String
    let t0 = Date()
    private let lock = NSLock()
    private(set) var bytes = 0
    private(set) var firstPaintMs: Double?
    private(set) var firstPaintBytes = 0
    private(set) var text = Data()
    private(set) var controls: [String] = []

    init(_ name: String) { self.name = name }

    func hook(_ a: HCAttachment) {
        a.setControlHandler { [weak self] kind, p in
            guard let self else { return }
            let b = [UInt8](p)
            var s = "kind\(kind)"
            if b.count >= 4 {
                let cols = Int(b[0]) | Int(b[1]) << 8, rows = Int(b[2]) | Int(b[3]) << 8
                s = (kind == HCFrame.sizeControl ? "SIZE_CONTROL" : kind == HCFrame.resize ? "RESIZE" : "kind\(kind)") + " \(cols)x\(rows)"
                if b.count >= 5 { s += " leads=\(b[4])" }
            }
            self.lock.withLock { self.controls.append(s) }
            log("    [\(self.name)] 收到 \(s)")
        }
        a.setHandlers(onOutput: { [weak self] d, first in
            guard let self else { return }
            self.lock.withLock {
                self.bytes += d.count
                self.text.append(d)
                if first { self.firstPaintBytes += d.count }
                if !first, self.firstPaintMs == nil { self.firstPaintMs = ms(self.t0) }
            }
        }, onEnd: { _ in })
    }

    var controlList: [String] { lock.withLock { controls } }
    var received: Int { lock.withLock { bytes } }
    func contains(_ s: String) -> Bool { lock.withLock { text.range(of: Data(s.utf8)) != nil } }
}

func cmdAttachModes(_ o: Opts) async throws {
    let name = "islet2-am"
    let c = try await connectDirect(o)
    func size(_ a: String) async throws -> String {
        let t = try await c.client.get(a)
        return "\(t.cols)x\(t.rows)"
    }
    // 只用自己建的 shell 终端：不花额度，不碰别人的会话
    for t in try await c.client.list(all: true) where t.name == name {
        if t.isLive { try? await c.client.kill(t.address) }
        try? await c.client.rm(t.address)
    }
    let term = try await c.client.run(name: name, cwd: "/tmp", argv: ["/bin/sh"], cols: 120, rows: 40)
    let addr = term.address
    log("attachmodes: 建了 \(addr) \(name) 120x40")
    // mini 上的 hc 0.1.23 不认 size_control（二进制里没有这个字段名，resize_notifications 有），
    // 谁在管尺寸只能看远端尺寸（terminal.get）和 observe 收到的 RESIZE 推出来
    defer { log("attachmodes: 结束（清理在下面）") }
    await sleepS(1)

    // A：可写
    let ra = ViewerRec("A 可写")
    let ta = Date()
    let a = try await c.client.attach(addr, cols: 100, rows: 30)
    ra.hook(a)
    log("  A 可写 attach 100x30：回复 \(f0(ms(ta))) ms")
    await sleepS(1)
    let s0 = try await size(addr)
    check("am.writable-claims", s0 == "100x30", "可写 attach 把远端从 120x40 改成 \(s0)")

    // O：observe，尺寸和远端不一样
    let ro = ViewerRec("O observe")
    let to = Date()
    let ob = try await c.client.attach(addr, cols: 80, rows: 24, observe: true, resizeNotifications: true)
    ro.hook(ob)
    await sleepS(1)
    let s1 = try await size(addr)
    log("  O observe attach 80x24：回复 \(f0(ms(to))) ms，第一帧 \(ro.received) 字节，远端 \(s1)，控制帧 \(ro.controlList)")
    check("am.observe-no-resize", s1 == "100x30", "observe 不改远端尺寸：\(s1)")
    check("am.observe-told-size", ro.controlList.contains("RESIZE 100x30"), "observe 收到远端尺寸 \(ro.controlList)")

    // R：可写但 resumed，有人在管尺寸时不接管
    let rr = ViewerRec("R resumed")
    let tr = Date()
    let rv = try await c.client.attach(addr, cols: 90, rows: 28, resumed: true)
    rr.hook(rv)
    await sleepS(1)
    let s2 = try await size(addr)
    log("  R resumed attach 90x28：回复 \(f0(ms(tr))) ms，远端 \(s2)")
    check("am.resumed-passive", s2 == "100x30", "有人在用时 resumed 不改尺寸：\(s2)")

    // A 改尺寸：observe 先收到 RESIZE
    a.resize(cols: 110, rows: 32)
    await sleepS(1)
    let s3 = try await size(addr)
    check("am.leader-resize", s3 == "110x32" && ro.controlList.contains("RESIZE 110x32"), "\(s3) O 收到 \(ro.controlList)")

    // R 发 RESIZE：接管
    rv.resize(cols: 90, rows: 28)
    await sleepS(1)
    let s4 = try await size(addr)
    check("am.resumed-claims-on-resize", s4 == "90x28", "resumed 发 RESIZE 后接管：\(s4)")

    // A 的终端自动回复（焦点报告）不算人在用：不接管
    a.send(Data("\u{1b}[I".utf8), automatic: true)
    await sleepS(0.8)
    let s5 = try await size(addr)
    check("am.automatic-no-claim", s5 == "90x28", "\(s5)")

    // A 打一个回车：接管回来
    a.send(Data("\r".utf8))
    await sleepS(1)
    let s6 = try await size(addr)
    check("am.typing-claims", s6 == "110x32", "\(s6)")

    // 隐藏的终端照样收字节：R 一直挂着，A 打的命令输出 R 也收到
    let before = rr.received
    a.send(Data("echo islet2-ping-$((40+2))\r".utf8))
    let got = await waitUntil(5) { rr.contains("islet2-ping-42") }
    check("am.hidden-keeps-stream", got, "R 多收 \(rr.received - before) 字节")

    // 可写的都离开、只剩 observe：远端回到 hc 不挂人时的默认尺寸
    a.detach()
    rv.detach()
    await sleepS(1)
    let sFree = try await size(addr)
    check("am.no-writer-default-size", sFree != "110x32", "只剩 observe 时远端是 \(sFree)（observe 自己是 80x24，看不全）")
    // 没有可写的人时 resumed 直接接管（不管尺寸是不是一样）
    let r2 = ViewerRec("R2 resumed")
    let v2 = try await c.client.attach(addr, cols: 70, rows: 20, resumed: true)
    r2.hook(v2)
    await sleepS(0.8)
    let s7 = try await size(addr)
    check("am.resumed-claims-when-free", s7 == "70x20", "\(s7)")
    v2.detach()
    await sleepS(0.8)

    // 切换的代价：一次 observe → 可写要多一次 attach，量第一帧
    var costs: [String] = []
    for (label, observe) in [("observe", true), ("可写", false), ("observe", true), ("可写", false)] {
        let rec = ViewerRec(label)
        let t = Date()
        let v = try await c.client.attach(addr, cols: 70, rows: 20, observe: observe)
        let reply = ms(t)
        rec.hook(v)
        _ = await waitUntil(3) { rec.received > 0 }
        await sleepS(0.3)
        costs.append("\(label) 回复 \(f0(reply)) ms 第一帧 \(rec.received) 字节")
        v.detach()
    }
    log("  切换代价：\(costs)")
    ob.detach()

    try? await c.client.kill(addr)
    await sleepS(0.5)
    try? await c.client.rm(addr)
    log("attachmodes: 已删除 \(addr)")
    c.close()
}

// MARK: - 分屏几何（第 2 步后半，DESIGN.md 第 18 节）

func selftestSplitGeometry() {
    // 一格字 7 × 14.5 pt（第 2 步前半 1320×840 窗口 133x48 反推），内边距 16/12，标题条 37
    let m = PaneLayout.Metrics(cell: CGSize(width: 7, height: 14.5))
    let minPane = m.minPane
    check("split.min-pane", minPane == CGSize(width: 452, height: 235) && m.grid(for: minPane) == (60, 12),
          "\(minPane) → \(m.grid(for: minPane))")
    // 反向：少 1 pt 宽就掉到 59 列，判成低于下限
    let narrower = CGSize(width: minPane.width - 1, height: minPane.height)
    check("split.min-pane-reverse", m.grid(for: narrower).cols == 59 && m.fit(narrower) == .belowMin, "\(m.grid(for: narrower))")
    check("split.fit-tight", m.fit(m.paneSize(cols: 70, rows: 30)) == .tight && m.fit(m.paneSize(cols: 80, rows: 16)) == .comfortable)

    // 左一格 + 右边上下两格：几何和邻居
    var l = PaneLayout(session: "a")
    let rect = CGRect(x: 0, y: 0, width: 972, height: 824)
    let b = l.split(l.focus, axis: .horizontal, session: "b")!
    let c = l.split(b, axis: .vertical, session: "c")!
    let f = l.frames(in: rect, gap: 8)
    check("split.frames-count", f.count == 3 && l.order == [1, b, c], "\(l.order)")
    check("split.frames-tile", f[1]!.width + 8 + f[b]!.width == rect.width && f[b]!.height + 8 + f[c]!.height == rect.height
        && f[b]!.minX == f[c]!.minX, "\(f)")
    check("split.neighbor", l.neighbor(of: 1, .right) != nil && l.neighbor(of: c, .up) == b && l.neighbor(of: b, .left) == 1
        && l.neighbor(of: 1, .left) == nil, "右 \(String(describing: l.neighbor(of: 1, .right)))")
    check("split.dividers", l.dividers(in: rect, gap: 8).count == 2)

    // 拖分隔线夹在下限：往左拖到 0 也只能到 452 宽
    let (r0, clamped) = l.clampRatio(0.0, at: [], in: rect, m)
    let leftW = ((rect.width - 8) * r0).rounded()
    check("split.clamp", clamped && leftW == minPane.width, "比例 \(r0) 左格 \(leftW)")
    let (r1, c1) = l.clampRatio(0.5, at: [], in: rect, m)
    check("split.clamp-reverse", !c1 && r1 == 0.5, "\(r1) \(c1)")

    // ⌃⌘→ 一步 14 pt
    var n = l
    n.setFocus(1)
    let before = n.frames(in: rect, gap: 8)[1]!.width
    n.nudge(.right, step: 14, in: rect, m)
    check("split.nudge", n.frames(in: rect, gap: 8)[1]!.width == before + 14, "\(before) → \(n.frames(in: rect, gap: 8)[1]!.width)")

    // 分不下去：右上格高 408，对半是 200，低于 235
    check("split.cant-split", !l.canSplit(b, .vertical, in: rect, m) && l.canSplit(1, .vertical, in: rect, m))
    // 最小尺寸：宽 = 两个最小格 + 缝，高 = 两个最小格 + 缝
    check("split.min-size", l.minSize(m) == CGSize(width: 452 * 2 + 8, height: 235 * 2 + 8), "\(l.minSize(m))")

    // 放大：只剩焦点格，占满
    var z = l
    z.toggleZoom()
    check("split.zoom", z.frames(in: rect, gap: 8) == [c: rect] && z.zoomed)
    z.setFocus(1)
    check("split.zoom-off-on-focus", !z.zoomed)

    // 均分
    var e = l
    e.setRatio(0.8, at: [])
    e.equalize()
    check("split.equalize", e.ratio(at: []) == 0.5 && e.ratio(at: [1]) == 0.5)

    // 存盘：编码再解码完全相同
    let data = try? JSONEncoder().encode(l)
    let back = data.flatMap { try? JSONDecoder().decode(PaneLayout.self, from: $0) }
    check("split.codable", back == l, data.map { String(decoding: $0, as: UTF8.self) } ?? "nil")
    // 反向：焦点指向不存在的格，解码必须失败
    if let d = data, var obj = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] {
        obj["focus"] = 99
        let bad = try? JSONSerialization.data(withJSONObject: obj)
        let decoded = bad.flatMap { try? JSONDecoder().decode(PaneLayout.self, from: $0) }
        check("split.codable-reverse", decoded == nil, decoded == nil ? "焦点指向不存在的格：拒收" : "坏数据解出来了")
    }
    // 关掉中间那格：剩下两格，焦点落到相邻的
    var k = l
    k.close(b)
    check("split.close-middle", k.order == [1, c] && k.panes[b] == nil, "\(k.order)")
    k.keepOnly(c)
    check("split.keep-only", k.isSingle && k.focusedSession == "c")
}
