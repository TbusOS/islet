import SwiftUI

/// islet 的像素小人：15×12 的格子。上两行放配饰，第 2–10 行是 12×9 的身体，
/// 第 11 行留给下沉，右侧三列放状态符号（! / z）和扬起的灰。
///
/// - 身体用颜料：每个会话一个固定体色 + 一个配饰，靠它们认出是谁
/// - 状态用动作：WORKING 时演出正在用的工具（读：眼睛左右扫；改：踩脚下沉；跑命令：下沉扬灰；思考：抬眼）
/// - 醒着的小人隔 6–9 秒眨一次眼；DONE 那一刻跳一下
struct Mascot: View {
    let session: Session
    var pixel: CGFloat = 3

    @EnvironmentObject private var ticker: Ticker
    @State private var jump = false

    static let cols = 15
    static let rows = 12

    private var status: SessionStatus { session.status }

    var body: some View {
        let frame = status.isAwake ? ticker.frame % 2 : 0
        let blink = status.isAwake && ticker.blinking.contains(session.id)
        Canvas { gc, _ in
            draw(in: gc, frame: frame, blink: blink)
        }
        .frame(width: CGFloat(Self.cols) * pixel, height: CGFloat(Self.rows) * pixel)
        .offset(y: jump ? -2 * pixel : 0)
        .onAppear {
            if status.isAwake { ticker.register(awake: [(session.id, session.seed)]) }
        }
        .onChange(of: status) { old, new in
            if new.isAwake { ticker.register(awake: [(session.id, session.seed)]) }
            guard new == .done, old != .done, !Motion.reduced else { return }
            jump = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { jump = false }
        }
    }

    // MARK: 绘制

    private func draw(in gc: GraphicsContext, frame: Int, blink: Bool) {
        let tool = session.tool
        var sink = 0
        if status == .working && frame == 1 && (tool == .edit || tool == .bash) { sink = 1 }

        let sprite = self.sprite(frame: frame, blink: blink)
        for (r, line) in sprite.enumerated() {
            for (c, ch) in line.enumerated() {
                guard let color = palette(ch) else { continue }
                fill(gc, c, r + 2 + sink, color)
            }
        }

        let accent = status == .stopped ? Theme.ink(0.35) : session.accessoryColor
        for (c, r) in accessoryPixels(session.accessory) {
            fill(gc, c, r + sink, accent)
        }

        switch status {
        case .needsYou:
            let bang = frame == 0 ? Theme.amber : Theme.amber.opacity(0.3)
            for r in [2, 3, 4, 6] { fill(gc, 13, r, bang) }
        case .done:
            // 3×5 的 Z：上横、斜下、下横
            let z = Theme.t3
            for (c, r) in [(12, 0), (13, 0), (14, 0), (14, 1), (13, 2), (12, 3), (12, 4), (13, 4), (14, 4)] {
                fill(gc, c, r, z)
            }
        case .working where tool == .bash && frame == 1:
            fill(gc, 13, 10, Theme.ink(0.5))
        default:
            break
        }
    }

    /// 12×9 身体。B 体色，D 瞳孔，W 高光，M 嘴
    private func sprite(frame: Int, blink: Bool) -> [String] {
        var eyesTop = "BBWDBBBBWDBB"
        var eyesBottom = "BBDDBBBBDDBB"
        var eyesExtra = "BBBBBBBBBBBB"
        var feet = ".BB......BB."

        switch status {
        case .working:
            switch session.tool {
            case .read:
                if frame == 0 {
                    eyesTop = "BWDBBBBWDBBB"; eyesBottom = "BDDBBBBDDBBB"
                } else {
                    eyesTop = "BBBWDBBBBWDB"; eyesBottom = "BBBDDBBBBDDB"
                }
            case .edit:
                feet = frame == 0 ? ".BB.......BB" : "BB.......BB."
            case .bash:
                if frame == 1 { feet = "..BB....BB.." }
            case .thinking:
                eyesTop = frame == 0 ? "BBDDBBBBDDBB" : "BBBDDBBBBDDB"
                eyesBottom = "BBBBBBBBBBBB"
            }
        case .needsYou:
            if frame == 1 { feet = "BB........BB" }
        case .done:
            eyesTop = "BBBBBBBBBBBB"
            eyesBottom = "BDDDBBBBDDDB"
        case .stopped:
            eyesTop = "BBDBDBBDBDBB"
            eyesBottom = "BBBDBBBBDBBB"
            eyesExtra = "BBDBDBBDBDBB"
        }

        if blink {
            eyesTop = "BBBBBBBBBBBB"
            eyesBottom = "BBDDBBBBDDBB"
        }

        return [
            "...BBBBBB...",
            ".BBBBBBBBBB.",
            "BBBBBBBBBBBB",
            eyesTop,
            eyesBottom,
            eyesExtra,
            "BBBBBMMBBBBB",
            ".BBBBBBBBBB.",
            feet,
        ]
    }

    /// 配饰像素（整格坐标）；头顶在第 2 行，占第 3–8 列
    private func accessoryPixels(_ a: Accessory) -> [(Int, Int)] {
        switch a {
        case .antenna:
            return [(6, 1), (6, 0), (7, 0)]
        case .sprout:
            return [(6, 1), (5, 0), (7, 0)]
        case .cap:
            return [(4, 0), (5, 0), (6, 0), (7, 0)] + (3...9).map { ($0, 1) }
        case .headphones:
            return (3...8).map { ($0, 0) } + [(2, 1), (9, 1), (1, 2), (10, 2),
                                             (0, 3), (0, 4), (0, 5), (11, 3), (11, 4), (11, 5)]
        case .bow:
            return [(7, 0), (8, 0), (10, 0), (11, 0), (8, 1), (9, 1), (10, 1)]
        case .none:
            return []
        }
    }

    private func palette(_ ch: Character) -> Color? {
        let body = status == .stopped ? Color(white: 0.42) : session.mascotColor
        switch ch {
        case "B": return body
        case "D": return Color(white: 0.06)
        case "W": return Theme.ink(1)
        case "M": return Color.black.opacity(0.45)
        default: return nil
        }
    }

    private func fill(_ gc: GraphicsContext, _ c: Int, _ r: Int, _ color: Color) {
        let rect = CGRect(x: CGFloat(c) * pixel, y: CGFloat(r) * pixel, width: pixel, height: pixel)
        gc.fill(Path(rect), with: .color(color))
    }
}
