import AppKit
import IsletPlay
import SwiftUI

// MARK: - The islander on the home page (DESIGN.md §28)
//
// The mouse always works and needs no permission. The camera runs only after “Play with it” is clicked and stops with
// the page, the window, the Mac's sleep, or after a while without anyone playing.

@MainActor
final class PlayBrain: NSObject, ObservableObject {
    enum Camera: Equatable { case off, asking, on, failed(PlayCamera.Failure) }

    /// The pose is published on its own: only the drawing is redone for every frame, not the page around it
    final class Stage: ObservableObject {
        @Published var pose = PuppetPose()
        @Published var ground = CGPoint.zero
        @Published var unit: CGFloat = 1
        /// A hand comes out of the screen: `ReachWindow` draws it, beyond the window's edge too
        @Published var reaching = false
    }

    /// For the dev script
    static weak var current: PlayBrain?

    let stage = Stage()
    @Published private(set) var camera = Camera.off
    @Published private(set) var choices: [PlayCamera.Choice] = []
    /// The chosen camera; nil = the Mac's own. Forgotten when play ends, so an iPhone is only ever used when picked again
    @Published private(set) var choice: String?
    @Published private(set) var learned = 0
    /// Someone is in the picture
    @Published private(set) var seesYou = false
    /// The name its person gave it; nil = none yet
    @Published private(set) var name: String?
    /// What it says in the bubble beside its head
    @Published private(set) var bubble: Bubble? {
        didSet { puppet.rightIsTaken = bubble != nil }
    }
    /// It shows a gesture and waits for the person to do it
    @Published private(set) var asking = false
    /// Why the camera went off by itself, shown for a few seconds
    @Published private(set) var note: String?

    /// `ask` = the field for its name
    enum Bubble: Equatable { case ask, thanks }
    /// Rock paper scissors: the score while a game goes on
    @Published private(set) var match: Puppet.Match?
    /// What it says above its head about the game: the question, the words it counts with
    @Published private(set) var says: Puppet.Say?
    /// It is learning its person's hand: the gesture it shows and waits for
    @Published private(set) var lesson: Puppet.Lesson?
    /// How the last class went, shown for a few seconds
    @Published private(set) var report: String?
    /// It has been taught before
    @Published private(set) var knowsHand = false
    /// Without the camera: three signs to click instead of the words
    @Published var choosing = false
    private let reach = ReachWindow()

    private var puppet = Puppet()
    private let source = PlayCamera()
    private var size = CGSize.zero
    private var zoom: CGFloat = 0
    private var link: CADisplayLink?
    private weak var host: NSView?
    private var lastSeen = 0.0
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    /// Looks once a second whether the camera should still be on. Not tied to drawing: that stops when nobody can see the window
    private var watch: Task<Void, Never>?
    /// Dev: a film plays instead of the camera, so a covered window doesn't end it
    private var filming = false
    /// Draws when the display link doesn't: it goes on behind other windows too
    private var stand: Task<Void, Never>?
    private var lastTick = 0.0
    private(set) var timing = PlayCamera.Timing()
    private(set) var draws = 0

    /// Camera off after this long without a raised hand, a new place or a click, with nobody there, and with the window
    /// out of sight (looking something up in another window doesn't end the game)
    static let awayLimit = 60.0, hiddenLimit = 30.0
    private var hiddenSince: Double?
    /// Its name, what it learned, how its person plays
    private var keep = Keepsake()

    override init() {
        super.init()
        if !KeyStore.ephemeral {
            keep = Keepsake(from: .standard)
            puppet.shuffle(UInt64.random(in: 1 ... UInt64.max))
        }
        (puppet.learned, puppet.rival, puppet.memory, name) = (keep.learned, keep.rival, keep.hand, keep.name)
        knowsHand = !puppet.memory.isEmpty
        source.use(puppet.memory)
        learned = puppet.learned.count - 1
        // The first time it asks for a name, once
        if wantsName { bubble = .ask }
        puppet.rightIsTaken = bubble != nil
        Self.current = self
    }

    var playing: Bool { camera == .on || camera == .asking }

    // MARK: Clock

    func attach(_ view: NSView) {
        guard host !== view else { return }
        detach()
        host = view
        let l = view.displayLink(target: self, selector: #selector(tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
        stand = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let now = CACurrentMediaTime(), alone = now - self.lastTick > 0.1
                if alone { self.step(now) }
                try? await Task.sleep(for: .milliseconds(alone ? 12 : 100))
            }
        }
        let desk = NSWorkspace.shared.notificationCenter
        // Asleep, display off, another user, locked: nobody plays then
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            observers.append((desk, desk.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.unseen(name.rawValue) }
            }))
        }
        let all = DistributedNotificationCenter.default()
        observers.append((all, all.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.unseen("锁屏") } // l10n-ignore: log only
        }))
    }

    func detach() {
        reach.hide()
        stage.reaching = false
        stand?.cancel()
        stand = nil
        link?.invalidate()
        link = nil
        host = nil
        observers.forEach { $0.0.removeObserver($0.1) }
        observers = []
    }

    private func unseen(_ why: String) {
        guard camera != .off, !filming else { return }
        AppLog.write("和它玩：\(why)，关摄像头") // l10n-ignore: log only
        stop(why: nil)
    }

    /// The page went away (a form opened, a host was connected)
    func leave() {
        stop(why: nil)
        detach()
    }

    @objc private func tick(_ l: CADisplayLink) {
        lastTick = CACurrentMediaTime()
        step(l.targetTimestamp)
    }

    func step(_ now: Double) {
        puppet.calm = Motion.reduced
        let goal: CGFloat = playing ? 1 : 0
        if abs(zoom - goal) > 0.001 {
            zoom = Motion.reduced ? goal : zoom + (goal - zoom) * 0.11
            place()
        }
        puppet.step(now)
        if puppet.pose != stage.pose {
            stage.pose = puppet.pose
            draws += 1
        }
        let out = max(puppet.pose.left.near, puppet.pose.right.near) > PuppetArt.beyond
        if out != stage.reaching {
            stage.reaching = out && reach.show(over: host, brain: self)
            if !out { reach.hide() }
        }
        if asking != (puppet.asks != nil) { asking = puppet.asks != nil }
        if match != puppet.match {
            match = puppet.match
            save()
        }
        if says != puppet.says { says = puppet.says }
        if lesson != puppet.lesson {
            let over = lesson != nil && puppet.lesson == nil
            lesson = puppet.lesson
            if over { schoolIsOut() }
        }
        for line in puppet.takeDiary() { AppLog.write("和它玩：\(line)") } // l10n-ignore: log only
        if puppet.learned.count - 1 != learned {
            learned = puppet.learned.count - 1
            save()
        }
        // In class it changes with every gesture; the camera gets it once, at the end
        if puppet.lesson == nil, puppet.memory != keep.hand {
            source.use(puppet.memory)
            save()
        }
    }

    private func save() {
        (keep.learned, keep.rival, keep.name) = (puppet.learned, puppet.rival, name)
        if puppet.lesson == nil { keep.hand = puppet.memory }
        knowsHand = !keep.hand.isEmpty
        if !KeyStore.ephemeral { keep.save(to: .standard) }
    }

    // MARK: Where it is

    func resize(_ s: CGSize) {
        guard s != size, s.width > 10 else { return }
        size = s
        place()
    }

    private func place() {
        (stage.unit, stage.ground) = Self.seat(size, zoom)
        puppet.range = Self.clamp(size.width / 2 / stage.unit - 74, 20, 190)
    }

    /// At home (0) it sits above the words; at play (1) it is bigger and lower, with room for raised hands and jumps
    static func seat(_ size: CGSize, _ zoom: CGFloat) -> (unit: CGFloat, ground: CGPoint) {
        let home = clamp(size.height / 330, 1.55, 2.5), play = clamp(min(size.height / 245, size.width / 330), 1.8, 3.6)
        return (home + (play - home) * zoom, CGPoint(x: size.width / 2, y: size.height * (0.50 + 0.215 * zoom)))
    }

    private static func clamp(_ v: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat { min(b, max(a, v)) }

    var walk: CGFloat { puppet.range }

    private func inside(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - stage.ground.x) / stage.unit + 50, y: (p.y - stage.ground.y) / stage.unit + 92)
    }

    // MARK: Mouse

    func pointer(_ p: CGPoint?) { puppet.pointer = p.map(inside) }

    private var pressing = false

    func drag(_ p: CGPoint) {
        if !pressing {
            pressing = true
            puppet.press(at: inside(p))
        } else {
            puppet.drag(to: inside(p))
        }
    }

    func drop() {
        pressing = false
        puppet.release()
    }

    // MARK: Name

    private var wantsName: Bool { name == nil && !keep.asked }

    func askName() { bubble = .ask }

    /// Empty = keeps the one it has. Returns what it is called now
    func call(_ raw: String) {
        guard let n = Keepsake.tidy(raw) else { return skipName() }
        name = n
        save()
        // The bubble is on the right, so it waves with the other hand
        puppet.greet(.left)
        bubble = .thanks
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in
            if self?.bubble == .thanks { self?.bubble = nil }
        }
    }

    func skipName() {
        bubble = nil
        keep.asked = true
        save()
    }

    /// While its name is typed it looks at the letters
    func lookAt(_ p: CGPoint) { pointer(p) }

    // MARK: Rock paper scissors

    /// From the menu or the button: with the camera it counts as soon as a hand is up, without it there are three signs to click
    func offerGame() {
        AppLog.write("和它玩：菜单里点了石头剪刀布（摄像头\(playing ? "开" : "关")）") // l10n-ignore: log only
        if playing { puppet.offer() } else { choosing = true }
    }

    func pick(_ t: Throw) { puppet.play(t) }

    func endGame() {
        puppet.endGame("点了结束") // l10n-ignore: log only
        choosing = false
    }

    // MARK: Teaching it one's own hand

    func teach() {
        AppLog.write("和它玩：点了教它认手（\(knowsHand ? "教过" : "第一次")）") // l10n-ignore: log only
        report = nil
        puppet.teach()
    }

    func skipSign() { puppet.skipSign() }

    func endClass() { puppet.endSchool() }

    private func schoolIsOut() {
        guard puppet.memory != keep.hand else { return }
        let m = puppet.memory
        let text = m.inUse ? L("Learned. It used to read %@ of your gestures right, now %@", "\(m.before)%", "\(m.after)%")
            : L("Done. It already read your hand right (%@), so nothing changes", "\(m.before)%")
        report = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 9) { [weak self] in
            if self?.report == text { self?.report = nil }
        }
    }

    // MARK: Camera

    func play() {
        guard !playing else { return }
        if choosing { endGame() }
        note = nil
        choices = PlayCamera.choices()
        open()
    }

    func pick(_ c: PlayCamera.Choice) {
        guard c.id != (choice ?? defaultCamera?.id) || camera != .on else { return }
        source.stop()
        choice = c.id
        open()
    }

    var defaultCamera: PlayCamera.Choice? { choices.first { !$0.phone } }

    /// Asks first: what it learned took a while, and the menu item is easily hit
    func askForget() {
        let a = NSAlert()
        a.messageText = learned == 1 ? L("Forget the gesture it learned?") : L("Forget the %@ gestures it learned?", learned)
        a.informativeText = L("It will have to work them out again, and it forgets what your hand looks like and how you play rock paper scissors. Its name stays.")
        a.addButton(withTitle: L("Forget"))
        a.addButton(withTitle: L("Cancel"))
        a.buttons[0].hasDestructiveAction = true
        if a.runModal() == .alertFirstButtonReturn { forget() }
    }

    func forget() {
        AppLog.write("和它玩：点了忘掉学过的手势（\(learned) 个）") // l10n-ignore: log only
        puppet.learned = [HandSign.open.lesson]
        puppet.rival = Rival()
        puppet.memory.forget()
        source.use(puppet.memory)
        learned = 0
        save()
    }

    private func open() {
        camera = .asking
        let id = choice
        Task {
            do {
                try await source.start(id, report: receiver())
                guard camera == .asking else { return source.stop() }
                began()
                AppLog.write("和它玩：摄像头打开（\(id == nil ? "本机" : "手选")）")
            } catch {
                guard camera == .asking else { return }
                camera = .failed(error as? PlayCamera.Failure ?? .busy)
                AppLog.write("和它玩：摄像头打不开 \(error)")
            }
        }
    }

    /// Dev: a film instead of the camera
    func play(film path: String, loop: Bool, strict: Bool) {
        source.play(film: URL(fileURLWithPath: path), loop: loop,
                    failed: { AppLog.write("和它玩：视频打不开 \(path)") }, // l10n-ignore: log only
                    report: receiver())
        filming = !strict
        began()
    }

    private func began() {
        camera = .on
        // One thing at a time: it asks again after the game
        if bubble == .ask { bubble = nil }
        lastSeen = CACurrentMediaTime()
        watch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, self.camera == .on, !Task.isCancelled else { return }
                self.checkLimits()
            }
        }
    }

    private func receiver() -> @Sendable (MirrorState, PlayCamera.Timing) -> Void {
        { [weak self] s, t in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.camera == .on else { return }
                    if s.standing != (self.puppet.mirror?.standing ?? false) {
                        AppLog.write("和它玩：\(s.standing ? "站起来" : "坐下")（\(s.why)）") // l10n-ignore: log only
                    }
                    self.puppet.mirror = s
                    self.took(s)
                    self.timing = t
                    if self.seesYou != s.present { self.seesYou = s.present }
                }
            }
        }
    }

    /// Every picture: is someone there? As long as there is, it plays on; there is no time limit
    private func took(_ s: MirrorState) {
        let now = CACurrentMediaTime()
        if s.present { lastSeen = now }
    }

    private func checkLimits() {
        let now = CACurrentMediaTime()
        if host?.window?.occlusionState.contains(.visible) == true {
            hiddenSince = nil
        } else {
            let since = hiddenSince ?? now
            hiddenSince = since
            if now - since > Self.hiddenLimit { unseen("窗口看不见超过 30 秒") } // l10n-ignore: log only
        }
        guard camera == .on else { return }
        if now - lastSeen > Self.awayLimit {
            stop(why: L("Camera off: nobody was there"))
        }
    }

    /// Dev: the window goes away, as when it is hidden or on another desktop
    func hide() { host?.window?.orderOut(nil) }

    /// Dev: one click in the middle of it
    func click() {
        drag(CGPoint(x: stage.ground.x + stage.pose.x * stage.unit, y: stage.ground.y - 40 * stage.unit))
        drop()
    }

    /// Dev: a made-up person holds out a hand, brings it closer and takes it back
    func pretend(_ kind: HandGames.Touch) {
        filming = true
        began()
        seesYou = true
        Task { [weak self] in
            let start = CACurrentMediaTime()
            while let self, self.camera == .on, CACurrentMediaTime() - start < 6 {
                let now = CACurrentMediaTime(), t = now - start
                var s = MirrorState(), h = MirrorState.Hand()
                h.seen = now
                (s.time, s.present, s.hasFace, s.head) = (now, true, true, (CGPoint(x: 0, y: -0.75), 0.65))
                let k = CGFloat(min(1, max(0, (t - 1) / 0.5)) - min(1, max(0, (t - 4) / 0.4)))
                h.at = CGPoint(x: 0.7, y: kind == .five ? -0.1 : 0.4)
                (h.x, h.y, h.size) = (Track(h.at.x), Track(h.at.y), 0.3 + 0.24 * k)
                (h.facing, h.aim, h.thumbUp) = kind == .five ? (1, 0.1, false) : (0.1, 0.8, true)
                h.shape = .open(.right)
                h.sign = .open
                s.right = h
                self.puppet.mirror = s
                try? await Task.sleep(for: .milliseconds(33))
            }
            self?.puppet.mirror?.right = nil
        }
    }

    /// The button, or Esc
    func quit() {
        AppLog.write("和它玩：点了不玩了") // l10n-ignore: log only
        stop(why: nil)
    }

    func stop(why: String?) {
        guard camera != .off else { return }
        source.stop()
        watch?.cancel()
        watch = nil
        filming = false
        hiddenSince = nil
        camera = .off
        choice = nil
        seesYou = false
        if puppet.match != nil { puppet.endGame("关摄像头") } // l10n-ignore: log only
        puppet.endSchool()
        lesson = nil
        report = nil
        puppet.mirror = nil
        note = why
        if wantsName, bubble == nil { bubble = .ask }
        AppLog.write("和它玩：摄像头关了\(why == nil ? "" : "（自动）") 识别 \(String(format: "%.0f", timing.search)) ms，画面到结果 \(String(format: "%.0f", timing.total)) ms，每秒 \(String(format: "%.0f", timing.rate)) 张，镜头 \(timing.width)×\(timing.height)")
        if let why {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
                if self?.note == why { self?.note = nil }
            }
        }
    }

    /// Dev: what it is doing, for the log
    var summary: String {
        let p = stage.pose
        func f(_ v: CGFloat) -> String { String(format: "%.1f", v) }
        return "名字 \(name ?? "无") 气泡 \(bubble.map { "\($0)" } ?? "无") 出题 \(puppet.asks.map(String.init) ?? "无") 答对 \(puppet.matched) 摄像头 \(camera) 看见人 \(seesYou) 位置 \(f(p.x)),\(f(p.lift)) 歪 \(f(p.tilt)) 转 \(f(p.yaw)) 眼 \(f(p.eyeLeft)),\(f(p.eyeRight)) 嘴 \(f(p.mouthOpen)) 手 \(f(p.left.out)),\(f(p.right.out)) 腿 \(f(p.legs)) 表情 \(p.mood) 手势 \(puppet.showing.map { "\($0.key == .left ? "左" : "右")=\($0.value.name)" }.sorted()) 学会 \(learned) 猜拳 \(match.map { "你\($0.yours)它\($0.its)平\($0.draws)" } ?? "无") 近 \(f(max(p.left.near, p.right.near))) 窗外 \(reach.frame.map { "\(Int($0.width))×\(Int($0.height))" } ?? "无") 识别 \(f(timing.search)) ms 总 \(f(timing.total)) ms 每秒 \(f(timing.rate)) 重画 \(draws)"  // l10n-ignore: log only
    }
}

// MARK: - Views

/// The drawing, and the part of it that can be grabbed
struct PuppetView: View {
    let brain: PlayBrain
    @ObservedObject private var stage: PlayBrain.Stage

    init(brain: PlayBrain) {
        self.brain = brain
        stage = brain.stage
    }

    static var colors: PuppetColors {
        var c = PuppetColors.icon
        guard Theme.native else { return c }
        // The icon's own oat, with an edge where the page is white. The cards use a darker one: they are small and grey
        c.body = Color.dynamic(light: 0xE6DDC9, dark: 0xD8D2C4)
        c.shade = Color.dynamic(light: 0xA89B7E, dark: 0x948B78)
        c.rim = Color.dynamic(light: 0xC9BEA6, dark: 0xD8D2C4)
        c.sprout = Theme.sprout
        c.island = Color.dynamic(light: 0xE4E3E0, dark: 0x3A3A3C)
        c.edge = Color(nsColor: .separatorColor)
        c.note = Theme.t3
        return c
    }

    var body: some View {
        let colors = Self.colors, u = stage.unit, p = stage.pose
        Canvas { c, _ in
            PuppetArt.draw(p, colors, in: c, ground: stage.ground, unit: u, walk: brain.walk, reaching: !stage.reaching)
        }
        .overlay(alignment: .topLeading) {
            Color.clear
                .frame(width: 76 * u, height: 92 * u)
                .contentShape(Ellipse())
                .pointerStyle(.grabIdle)
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("play"))
                    .onChanged { brain.drag($0.location) }
                    .onEnded { _ in brain.drop() })
                .offset(x: stage.ground.x + (p.x - 38) * u, y: stage.ground.y - (p.lift + 88) * u)
                .accessibilityElement()
                .accessibilityLabel(brain.name ?? L("The islander"))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { brain.drag(stage.ground); brain.drop() }
        }
        .coordinateSpace(.named("play"))
        .contextMenu {
            Button(brain.name == nil ? L("Give It a Name…") : L("Change Its Name…")) { brain.askName() }
            Button(L("Rock Paper Scissors")) { brain.offerGame() }
            if brain.camera == .on {
                Button(brain.knowsHand ? L("Teach It Your Hand Again") : L("Teach It Your Hand")) { brain.teach() }.disabled(!brain.seesYou || brain.lesson != nil)
            }
            Divider()
            Button(L("Forget What It Learned")) { brain.askForget() }.disabled(brain.learned == 0 && !brain.knowsHand)
        }
        .onContinuousHover(coordinateSpace: .named("play")) { phase in
            switch phase {
            case .active(let at): brain.pointer(at)
            case .ended: brain.pointer(nil)
            }
        }
        .background(PuppetClock(brain: brain))
        .onGeometryChange(for: CGSize.self) { $0.size } action: { brain.resize($0) }
    }
}

/// Gives the brain a view to take its display link from (the link follows that view's screen and its refresh rate)
private struct PuppetClock: NSViewRepresentable {
    let brain: PlayBrain

    final class Anchor: NSView {
        var brain: PlayBrain?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { brain?.attach(self) }
        }
    }

    func makeNSView(context _: Context) -> Anchor {
        let v = Anchor()
        v.brain = brain
        return v
    }

    func updateNSView(_: Anchor, context _: Context) {}
}

/// The bubble beside its head: asks for a name, or thanks for one
struct NameBubble: View {
    @ObservedObject var brain: PlayBrain
    let bubble: PlayBrain.Bubble
    /// Where the bubble's middle is, for its eyes
    let at: CGPoint
    @State private var text = ""
    @FocusState private var typing: Bool

    var body: some View {
        Group {
            switch bubble {
            case .ask:
                VStack(alignment: .leading, spacing: 9) {
                    Text(L("Give me a name?")).font(Theme.ui(14, .semibold)).foregroundStyle(Theme.t1)
                    HStack(spacing: 8) {
                        TextField(L("Its name"), text: $text)
                            .textFieldStyle(.plain)
                            .font(Theme.ui(14))
                            .foregroundStyle(Theme.t1)
                            .focused($typing)
                            .onSubmit { brain.call(text) }
                            .onExitCommand { brain.skipName() }
                            .onChange(of: text) { _, t in
                                if t.count > Keepsake.nameLength { text = String(t.prefix(Keepsake.nameLength)) }
                                // Follows the end of what is typed
                                brain.lookAt(CGPoint(x: at.x - 60 + CGFloat(min(t.count, 12)) * 8, y: at.y + 6))
                            }
                            .padding(.horizontal, 9)
                            .frame(width: Theme.s(128), height: Theme.s(28))
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.ink(0.08)))
                        Button(L("OK")) { brain.call(text) }
                            .buttonStyle(SecondaryButtonStyle(minWidth: 40))
                            .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    Button(L("Later")) { brain.skipName() }.buttonStyle(PlainTextButtonStyle())
                }
                .onAppear {
                    text = brain.name ?? ""
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { typing = true }
                }
            case .thanks:
                Text(L("I'm %@. Nice to meet you!", brain.name ?? ""))
                    .font(Theme.ui(14, .semibold))
                    .foregroundStyle(Theme.t1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(BubbleShape().fill(Theme.ink(0.09)))
        .fixedSize()
    }
}

/// A rounded box with a small tail on its left, towards the islander
private struct BubbleShape: Shape {
    func path(in r: CGRect) -> Path {
        var tail = Path()
        let y = min(r.maxY - 18, r.minY + 30)
        tail.move(to: CGPoint(x: r.minX + 2, y: y - 7))
        tail.addQuadCurve(to: CGPoint(x: r.minX - 9, y: y + 5), control: CGPoint(x: r.minX - 1, y: y + 2))
        tail.addQuadCurve(to: CGPoint(x: r.minX + 2, y: y + 7), control: CGPoint(x: r.minX - 2, y: y + 7))
        tail.closeSubpath()
        return Path(roundedRect: r, cornerRadius: 14, style: .continuous).union(tail)
    }
}

/// Under the character while playing: what to try, which camera, the way out, and what happens to the pictures
struct PlayBar: View {
    @ObservedObject var brain: PlayBrain

    var body: some View {
        VStack(spacing: 10) {
            switch brain.camera {
            case .failed(let why):
                Text(message(why))
                    .font(Theme.ui(13))
                    .foregroundStyle(Theme.t2)
                HStack(spacing: 10) {
                    if why == .denied {
                        Button(L("Open System Settings")) {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!)
                        }
                        .buttonStyle(SecondaryButtonStyle())
                    }
                    Button(L("Stop Playing")) { brain.quit() }.buttonStyle(SecondaryButtonStyle())
                }
            default:
                Text(hint)
                    .font(Theme.ui(14))
                    .foregroundStyle(Theme.t1)
                    .contentTransition(.opacity)
                    .animation(.easeInOut(duration: 0.25), value: hint)
                if brain.lesson != nil { classButtons } else { buttons }
                Text(L("Recognised on this Mac only. No picture is saved or sent."))
                    .font(Theme.ui(11.5))
                    .foregroundStyle(Theme.t3)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            menu
            if !brain.knowsHand {
                Button(L("Teach It Your Hand")) { brain.teach() }
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(brain.camera != .on || !brain.seesYou || brain.says != nil || brain.match != nil)
                    .help(L("It shows 13 gestures and you copy them, about 40 seconds. It keeps numbers about your finger joints, no pictures"))
                    .background(DevMarker(id: "play-teach"))
            }
            Button(L("Rock Paper Scissors")) { brain.offerGame() }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(brain.camera != .on || brain.says != nil || brain.match != nil)
                .background(DevMarker(id: "play-rps"))
            Button(L("Stop Playing")) { brain.quit() }
                .buttonStyle(SecondaryButtonStyle())
                // Esc ends the game first, and the play after it
                .keyboardShortcut(brain.match == nil ? .cancelAction : nil)
                .background(DevMarker(id: "play-done"))
        }
    }

    private var classButtons: some View {
        HStack(spacing: 10) {
            Button(L("Skip This One")) { brain.skipSign() }
                .buttonStyle(SecondaryButtonStyle())
            Button(L("End the Lesson")) { brain.endClass() }
                .buttonStyle(SecondaryButtonStyle())
                .keyboardShortcut(.cancelAction)
                .background(DevMarker(id: "play-class-end"))
        }
    }

    private var hint: String {
        if brain.camera == .asking { return L("Turning the camera on…") }
        if !brain.seesYou { return L("Where are you? Sit in front of the camera") }
        if brain.lesson != nil { return L("Do what it does and hold still until the line is full") }
        if let report = brain.report { return report }
        switch brain.says {
        case .offer: return L("Hold up a fist and it starts counting")
        case .again: return L("Hold your hand a bit further from your face, all of it in the picture")
        case .count: return L("Show your hand on the third word")
        case nil: break
        }
        if brain.match != nil { return L("Make a fist for the next round. Wave to stop") }
        if brain.asking { return L("Can you do this one?") }
        if brain.learned == 0 { return L("Tilt your head, wave, show it a gesture, or stand up and walk") }
        if let name = brain.name {
            return brain.learned == 1 ? L("%@ has learned 1 gesture. Show another", name) : L("%@ has learned %@ gestures. Show another", name, brain.learned)
        }
        return brain.learned == 1 ? L("It has learned 1 gesture. Show it another") : L("It has learned %@ gestures. Show it another", brain.learned)
    }

    private func message(_ f: PlayCamera.Failure) -> String {
        switch f {
        case .denied: L("islet may not use the camera. Allow it in System Settings, under Privacy & Security")
        case .none: L("No camera found on this Mac")
        case .busy: L("The camera couldn't be turned on")
        case .models: L("Files for recognizing you are missing from the app. Download islet again")
        }
    }

    @ViewBuilder
    private var menu: some View {
        if brain.choices.count > 1 || brain.learned > 0 || brain.knowsHand {
            Menu {
                if brain.choices.count > 1 {
                    let now = brain.choice ?? brain.defaultCamera?.id
                    ForEach(brain.choices) { c in
                        Toggle(c.phone ? L("%@ (iPhone: lock it and stand it up)", c.name) : c.name, isOn: Binding(get: { c.id == now }, set: { _ in brain.pick(c) }))
                    }
                    Divider()
                }
                if brain.knowsHand {
                    Button(L("Teach It Your Hand Again")) { brain.teach() }.disabled(brain.camera != .on || !brain.seesYou || brain.match != nil)
                }
                Button(L("Forget What It Learned")) { brain.askForget() }.disabled(brain.learned == 0 && !brain.knowsHand)
            } label: {
                Text(brain.choices.count > 1 ? L("Camera") : L("More"))
            }
            .menuStyle(.button)
            .buttonStyle(SecondaryButtonStyle())
            .fixedSize()
        }
    }
}

// MARK: - Rock paper scissors (DESIGN.md §30)

/// A sign as the islander's hand shows it
struct ThrowIcon: View {
    let sign: Throw
    var size: CGFloat = 24

    var body: some View {
        let colors = PuppetView.colors
        Canvas { c, s in PuppetArt.icon(sign, colors, in: c, s) }
            .frame(width: size, height: size)
            .accessibilityLabel(Self.name(sign))
    }

    static func name(_ t: Throw) -> String {
        switch t {
        case .rock: L("Rock")
        case .scissors: L("Scissors")
        case .paper: L("Paper")
        }
    }
}

/// Above its head: the question, and the three words it counts with
struct GameWords: View {
    let says: Puppet.Say

    var body: some View {
        switch says {
        case .offer: line(L("Rock paper scissors?"))
        case .again: line(L("I didn't see that. Once more!"))
        case let .count(n):
            Text(Self.word(n))
                .font(.system(size: Theme.s(n == 2 ? 58 : 44), weight: .heavy, design: .rounded))
                .foregroundStyle(Theme.t1)
                .id(n)
                .transition(Motion.reduced ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
        }
    }

    private func line(_ s: String) -> some View {
        Text(s).font(Theme.ui(20, .semibold)).foregroundStyle(Theme.t1).transition(.opacity)
    }

    /// In the order people say them, which differs by language
    static func word(_ n: Int) -> String {
        [L("Rock…"), L("paper…"), L("scissors!")][max(0, min(2, n))]
    }
}

/// Above its head in class: what the gesture is called, how many there are, and a line that fills while the hand is held still
struct LessonWords: View {
    let lesson: Puppet.Lesson

    var body: some View {
        VStack(spacing: Theme.s(9)) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(Self.name(lesson.sign)).font(Theme.ui(22, .semibold)).foregroundStyle(Theme.t1)
                Text(verbatim: "\(lesson.at + 1) / \(lesson.count)").font(Theme.ui(13)).monospacedDigit().foregroundStyle(Theme.t3)
            }
            .id(lesson.at)
            .transition(.opacity)
            Capsule().fill(Theme.ink(0.12))
                .frame(width: Theme.s(150), height: 5)
                .overlay(alignment: .leading) {
                    Capsule().fill(Theme.t1).frame(width: max(5, Theme.s(150) * lesson.progress), height: 5).opacity(lesson.progress > 0 ? 1 : 0)
                }
        }
        .accessibilityElement(children: .combine)
    }

    static func name(_ s: HandSign) -> String {
        switch s.own {
        case .seven: return L("Three fingertips together")
        case .nine: return L("Hooked finger")
        case nil: break
        }
        if s.pinch { return L("OK sign") }
        switch s.fingers {
        case 0: return L("Fist")
        case 0b00001: return L("Thumb up")
        case 0b00010: return L("One")
        case 0b00110: return L("Two")
        case 0b01110: return L("Three")
        case 0b11110: return L("Four")
        case 0b11111: return L("Five")
        case 0b10001: return L("Thumb and little finger")
        case 0b00011: return L("Thumb and index finger")
        default: return L("Horns")
        }
    }
}

/// Above its head while a game goes on: who has won how often, and the last round. A click ends the game
struct ScorePill: View {
    @ObservedObject var brain: PlayBrain
    let match: Puppet.Match

    var body: some View {
        Button { brain.endGame() } label: {
            HStack(spacing: 14) {
                side(L("You"), match.you, match.yours)
                Text(verbatim: ":").foregroundStyle(Theme.t3)
                side(brain.name ?? L("Islander"), match.it, match.its, flipped: true)
            }
            .font(Theme.ui(15, .semibold))
            .monospacedDigit()
            .foregroundStyle(Theme.t1)
            .padding(.horizontal, 18)
            .padding(.vertical, 9)
            .background(Capsule().fill(Theme.ink(0.09)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.cancelAction)
        .help(L("End the game"))
        .background(DevMarker(id: "play-score"))
        .accessibilityLabel(L("You %@, islander %@", match.yours, match.its))
        .accessibilityHint(L("End the game"))
    }

    @ViewBuilder
    private func side(_ who: String, _ sign: Throw?, _ n: Int, flipped: Bool = false) -> some View {
        let name = Text(who).font(Theme.ui(13)).foregroundStyle(Theme.t2), count = Text(verbatim: "\(n)").contentTransition(.numericText())
        HStack(spacing: 9) {
            if flipped {
                count
                if let sign { ThrowIcon(sign: sign, size: 30) }
                name
            } else {
                name
                if let sign { ThrowIcon(sign: sign, size: 30) }
                count
            }
        }
    }
}

/// Without the camera: three signs to click
struct ThrowPicker: View {
    @ObservedObject var brain: PlayBrain

    var body: some View {
        VStack(spacing: 18) {
            Text(L("Pick one. It has made up its mind already"))
                .font(Theme.ui(14))
                .foregroundStyle(Theme.t1)
            HStack(spacing: 14) {
                ForEach(Throw.allCases, id: \.self) { t in
                    Button { brain.pick(t) } label: {
                        VStack(spacing: 6) {
                            ThrowIcon(sign: t, size: Theme.s(44))
                            Text(ThrowIcon.name(t)).font(Theme.ui(12.5)).foregroundStyle(Theme.t2)
                        }
                        .frame(width: Theme.s(92), height: Theme.s(88))
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.ink(0.07)))
                        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .background(DevMarker(id: "throw-\(t)"))
                }
            }
            Button(L("Stop Playing")) { brain.endGame() }
                .buttonStyle(PlainTextButtonStyle())
                .keyboardShortcut(brain.match == nil ? .cancelAction : nil)
        }
    }
}

/// A clear window over the app that takes no clicks: a hand that comes out of the screen isn't cut off at the window's edge
@MainActor
final class ReachWindow {
    private var panel: NSPanel?
    private static let margin: CGFloat = 260

    var frame: CGRect? { panel?.isVisible == true ? panel?.frame : nil }

    /// False = there is no window to go with; the page draws the hand itself then
    func show(over view: NSView?, brain: PlayBrain) -> Bool {
        guard let view, let window = view.window, window.isVisible, let screen = window.screen else { return false }
        let frame = window.frame.insetBy(dx: -Self.margin, dy: -Self.margin).intersection(screen.frame).integral
        let corner = window.convertPoint(toScreen: view.convert(NSPoint(x: 0, y: view.isFlipped ? 0 : view.bounds.height), to: nil))
        let p = panel ?? make()
        panel = p
        p.contentView = NSHostingView(rootView: ReachView(stage: brain.stage, shift: CGPoint(x: corner.x - frame.minX, y: frame.maxY - corner.y)))
        p.setFrame(frame, display: true)
        if p.parent != window { window.addChildWindow(p, ordered: .above) }
        p.orderFront(nil)
        return true
    }

    func hide() {
        guard let p = panel else { return }
        p.parent?.removeChildWindow(p)
        p.orderOut(nil)
        p.contentView = nil
    }

    private func make() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.animationBehavior = .none
        p.setAccessibilityElement(false)
        // Only for the dev script's snapshots; nobody sees it
        p.title = "islet reach" // l10n-ignore: never shown
        return p
    }
}

private struct ReachView: View {
    @ObservedObject var stage: PlayBrain.Stage
    /// Where the page's corner is in this window
    let shift: CGPoint

    var body: some View {
        let colors = PuppetView.colors, p = stage.pose
        Canvas { c, _ in
            PuppetArt.drawReaching(p, colors, in: c, ground: CGPoint(x: stage.ground.x + shift.x, y: stage.ground.y + shift.y), unit: stage.unit)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}
