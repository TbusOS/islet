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
    private static let learnedKey = "play.learnedGestures.2", nameKey = "play.name", askedKey = "play.nameAsked"
    static let nameLength = 12

    override init() {
        super.init()
        if !KeyStore.ephemeral, let saved = UserDefaults.standard.array(forKey: Self.learnedKey) as? [Int] { puppet.learned.formUnion(saved) }
        learned = puppet.learned.count - 1
        name = KeyStore.ephemeral ? nil : UserDefaults.standard.string(forKey: Self.nameKey)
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
        if asking != (puppet.asks != nil) { asking = puppet.asks != nil }
        if puppet.learned.count - 1 != learned {
            learned = puppet.learned.count - 1
            if !KeyStore.ephemeral { UserDefaults.standard.set(puppet.learned.sorted(), forKey: Self.learnedKey) }
        }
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

    private var wantsName: Bool { name == nil && !later && (KeyStore.ephemeral || !UserDefaults.standard.bool(forKey: Self.askedKey)) }
    private var later = false

    func askName() { bubble = .ask }

    /// Empty = keeps the one it has. Returns what it is called now
    func call(_ raw: String) {
        let n = String(raw.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces).prefix(Self.nameLength))
        guard !n.isEmpty else { return skipName() }
        name = n
        if !KeyStore.ephemeral { UserDefaults.standard.set(n, forKey: Self.nameKey) }
        // The bubble is on the right, so it waves with the other hand
        puppet.greet(.left)
        bubble = .thanks
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { [weak self] in
            if self?.bubble == .thanks { self?.bubble = nil }
        }
    }

    func skipName() {
        bubble = nil
        later = true
        if !KeyStore.ephemeral { UserDefaults.standard.set(true, forKey: Self.askedKey) }
    }

    /// While its name is typed it looks at the letters
    func lookAt(_ p: CGPoint) { pointer(p) }

    // MARK: Camera

    func play() {
        guard !playing else { return }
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
        a.informativeText = L("It will have to work them out again. Its name stays.")
        a.addButton(withTitle: L("Forget"))
        a.addButton(withTitle: L("Cancel"))
        a.buttons[0].hasDestructiveAction = true
        if a.runModal() == .alertFirstButtonReturn { forget() }
    }

    func forget() {
        AppLog.write("和它玩：点了忘掉学过的手势（\(learned) 个）") // l10n-ignore: log only
        puppet.learned = [HandSign.open.lesson]
        if !KeyStore.ephemeral { UserDefaults.standard.removeObject(forKey: Self.learnedKey) }
        learned = 0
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
        return "名字 \(name ?? "无") 气泡 \(bubble.map { "\($0)" } ?? "无") 出题 \(puppet.asks.map(String.init) ?? "无") 答对 \(puppet.matched) 摄像头 \(camera) 看见人 \(seesYou) 位置 \(f(p.x)),\(f(p.lift)) 歪 \(f(p.tilt)) 转 \(f(p.yaw)) 眼 \(f(p.eyeLeft)),\(f(p.eyeRight)) 嘴 \(f(p.mouthOpen)) 手 \(f(p.left.out)),\(f(p.right.out)) 腿 \(f(p.legs)) 表情 \(p.mood) 手势 \(puppet.showing.map { "\($0.key == .left ? "左" : "右")=\($0.value.name)" }.sorted()) 学会 \(learned) 识别 \(f(timing.search)) ms 总 \(f(timing.total)) ms 每秒 \(f(timing.rate)) 重画 \(draws)"  // l10n-ignore: log only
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

    private static var colors: PuppetColors {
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
            PuppetArt.draw(p, colors, in: c, ground: stage.ground, unit: u, walk: brain.walk)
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
            Button(L("Forget What It Learned")) { brain.askForget() }.disabled(brain.learned == 0)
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
                                if t.count > PlayBrain.nameLength { text = String(t.prefix(PlayBrain.nameLength)) }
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
                HStack(spacing: 10) {
                    menu
                    Button(L("Stop Playing")) { brain.quit() }
                        .buttonStyle(SecondaryButtonStyle())
                        .keyboardShortcut(.cancelAction)
                        .background(DevMarker(id: "play-done"))
                }
                Text(L("Recognised on this Mac only. No picture is saved or sent."))
                    .font(Theme.ui(11.5))
                    .foregroundStyle(Theme.t3)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var hint: String {
        if brain.camera == .asking { return L("Turning the camera on…") }
        if !brain.seesYou { return L("Where are you? Sit in front of the camera") }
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
        if brain.choices.count > 1 || brain.learned > 0 {
            Menu {
                if brain.choices.count > 1 {
                    let now = brain.choice ?? brain.defaultCamera?.id
                    ForEach(brain.choices) { c in
                        Toggle(c.phone ? L("%@ (iPhone: lock it and stand it up)", c.name) : c.name, isOn: Binding(get: { c.id == now }, set: { _ in brain.pick(c) }))
                    }
                    Divider()
                }
                Button(L("Forget What It Learned")) { brain.askForget() }.disabled(brain.learned == 0)
            } label: {
                Text(L("Camera"))
            }
            .menuStyle(.button)
            .buttonStyle(SecondaryButtonStyle())
            .fixedSize()
        }
    }
}
