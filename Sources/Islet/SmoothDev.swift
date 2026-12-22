import AppKit
import SwiftUI

// Dev script helpers for the smooth UI (DESIGN.md §25): demo states for the screenshots, and offscreen renders of
// things a window snapshot cannot show (every islander pose at once, the menu bar glyph).
// l10n-ignore-begin: dev script; text goes to the log or into test images only
enum SmoothDev {
    /// Demo usage rows for one of the dock's states; nil = back to the usual demo rows
    static func quota(_ name: String) -> [QuotaWindow]? {
        switch name {
        case "normal":
            return [QuotaWindow(label: "5H", used: 0.30, elapsed: 0.55, windowMinutes: 300, reset: "2H15M"),
                    QuotaWindow(label: "7D", used: 0.42, elapsed: 0.71, windowMinutes: 10_080, reset: "THU 09:00")]
        case "ahead":
            // 5H ahead of the clock but under 50%, so no warning; 7D ahead and on course to run out: "34H37M LEFT",
            // the longest right-column reading (checks the 76 pt column)
            return [QuotaWindow(label: "5H", used: 0.45, elapsed: 0.30, windowMinutes: 300, reset: "3H30M"),
                    QuotaWindow(label: "7D", used: 0.66, elapsed: 0.40, windowMinutes: 10_080, reset: "THU 09:00")]
        case "critical":
            return [QuotaWindow(label: "5H", used: 0.96, elapsed: 0.80, windowMinutes: 300, reset: "1H00M"),
                    QuotaWindow(label: "7D", used: 0.58, elapsed: 0.71, windowMinutes: 10_080, reset: "THU 09:00")]
        case "out":
            return [QuotaWindow(label: "5H", used: 1.0, elapsed: 0.76, windowMinutes: 300, reset: "1H12M"),
                    QuotaWindow(label: "7D", used: 0.97, elapsed: 0.90, windowMinutes: 10_080, reset: "THU 09:00")]
        case "stale":
            let age = L("%@m ago", 12)
            return [QuotaWindow(label: "5H", used: 0.62, elapsed: 0.38, windowMinutes: 300, reset: "3H06M", age: age, stale: true),
                    QuotaWindow(label: "7D", used: 0.58, elapsed: 0.71, windowMinutes: 10_080, reset: "THU 09:00", age: age, stale: true)]
        default:
            return nil
        }
    }

    /// `demo-set ID read|edit|bash|think|needs|done|stopped`
    static func setDemo(_ arg: String, model: AppModel) {
        let p = arg.split(separator: " ").map(String.init)
        guard p.count == 2 else {
            AppLog.write("开发脚本：demo-set 要两个参数（会话 状态）")
            return
        }
        model.update(p[0]) { s in
            s.permission = nil
            s.question = nil
            switch p[1] {
            case "read": s.status = .working; s.activity = Activity(verb: "Read", target: "src/middleware/index.ts")
            case "edit": s.status = .working; s.activity = Activity(verb: "Edit", target: "src/app.ts")
            case "bash": s.status = .working; s.activity = Activity(verb: "Bash", target: "npm test")
            case "think": s.status = .working; s.activity = nil
            case "needs": s.status = .needsYou; s.permission = MockData.apiPermission
            case "done": s.status = .done; s.unread = true
            case "stopped": s.status = .stopped
            default: AppLog.write("开发脚本：demo-set 认不得 \(p[1])")
            }
        }
    }

    // MARK: Islander sheet

    private static let poses: [(name: String, status: SessionStatus, verb: String?)] = [
        ("read", .working, "Read"), ("edit", .working, "Edit"), ("bash", .working, "Bash"), ("think", .working, nil),
        ("needs you", .needsYou, nil), ("done", .done, nil), ("stopped", .stopped, nil),
    ]

    private static func sample(_ i: Int, colour: Int, sprout: Sprout, status: SessionStatus, verb: String?) -> Session {
        var s = Session(id: "sheet-\(i)", name: "", branch: "", status: status, elapsed: "", prompt: "",
                        activity: verb.map { Activity(verb: $0, target: "") })
        s.colorIndex = colour
        s.sprout = sprout
        return s
    }

    /// Rows: the seven poses at 40 pt, each across the six colours (sprouts cycling); then the four sprouts at 88 pt.
    /// Needs `--dev-review` (or Reduce Motion), otherwise the needs-you glow is still at its pre-animation zero
    static func islanderSheet(to path: String) {
        if !(ReviewMode.isOn || Motion.reduced) { AppLog.write("开发脚本：islander-sheet 不在审查模式，等你的光点画不出来") }
        MainActor.assumeIsolated {
            var n = 0
            let rows = poses.map { pose -> (String, [Session]) in
                (pose.name, (0 ..< Theme.mascotPalette.count).map { c in
                    n += 1
                    return sample(n, colour: c, sprout: Sprout.allCases[c % Sprout.allCases.count], status: pose.status, verb: pose.verb)
                })
            }
            let big = Sprout.allCases.enumerated().map { i, sp in
                sample(100 + i, colour: i, sprout: sp, status: .working, verb: nil)
            }
            // islet: black islands. Native: the card colour of the current appearance
            let dark = !Theme.native || NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let sheetBackground = Theme.native ? (dark ? Color(hex: 0x333336) : Color(hex: 0xDDDDDF)) : Color.black
            let sheet = VStack(alignment: .leading, spacing: 8) {
                ForEach(rows, id: \.0) { name, sessions in
                    HStack(spacing: 10) {
                        Text(name).font(.system(size: 11)).foregroundStyle(Theme.t3).frame(width: 64, alignment: .leading)
                        ForEach(sessions) { s in
                            VStack(spacing: 2) {
                                Islander(session: s, size: 40)
                                Meter(value: 0.55, width: 40, height: 3, color: Theme.contextColorCard(0.55))
                            }
                            .frame(width: 45)
                        }
                    }
                }
                HStack(spacing: 18) {
                    Text("88 pt").font(.system(size: 11)).foregroundStyle(Theme.t3).frame(width: 64, alignment: .leading)
                    ForEach(big) { s in Islander(session: s, size: 88) }
                }
            }
            .padding(16)
            .background(sheetBackground)
            .environmentObject(Ticker())
            .environment(\.colorScheme, dark ? .dark : .light)
            let r = ImageRenderer(content: sheet)
            r.scale = 2
            writePNG(r.nsImage, to: path)
        }
    }

    // MARK: Menu bar glyph

    /// Idle and "3 waiting" side by side, on a light bar (top row) and a dark bar (bottom row), at 1x and 2x.
    /// The bar colours are flat stand-ins for the real translucent menu bar
    static func menuBarSnapshot(to path: String) {
        let cellW: CGFloat = 44, barH: CGFloat = 24
        let bars: [(NSColor, NSColor)] = [(NSColor(white: 0.93, alpha: 1), .black), (NSColor(white: 0.16, alpha: 1), .white)]
        let size = NSSize(width: cellW * 2, height: barH * CGFloat(bars.count))
        for scale in [1, 2] {
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0) else { continue }
            rep.size = size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            for (row, (bg, fg)) in bars.enumerated() {
                let y = size.height - barH * CGFloat(row + 1)
                bg.setFill()
                NSRect(x: 0, y: y, width: size.width, height: barH).fill()
                for (col, waiting) in [false, true].enumerated() {
                    let x = CGFloat(col) * cellW + 6
                    tinted(IslandGlyph.image(waiting: waiting), fg).draw(in: NSRect(x: x, y: y + 3, width: 18, height: 18))
                    if waiting {
                        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.menuBarFont(ofSize: 0), .foregroundColor: fg]
                        let t = NSAttributedString(string: "3", attributes: attrs)
                        t.draw(at: NSPoint(x: x + 18 + 3, y: y + (barH - t.size().height) / 2))
                    }
                }
            }
            NSGraphicsContext.restoreGraphicsState()
            let out = path.replacingOccurrences(of: ".png", with: "") + "-\(scale)x.png"
            writePNG(rep, to: out)
        }
    }

    private static func tinted(_ img: NSImage, _ colour: NSColor) -> NSImage {
        NSImage(size: img.size, flipped: false) { r in
            img.draw(in: r)
            colour.set()
            r.fill(using: .sourceAtop)
            return true
        }
    }

    private static func writePNG(_ img: NSImage?, to path: String) {
        guard let img, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else {
            AppLog.write("开发脚本：没画出图 \(path)")
            return
        }
        writePNG(rep, to: path)
    }

    private static func writePNG(_ rep: NSBitmapImageRep, to path: String) {
        do {
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            AppLog.write("开发脚本：写了 \(path)（\(rep.pixelsWide)x\(rep.pixelsHigh)）")
        } catch {
            AppLog.write("开发脚本：写不了 \(path)：\(error)")
        }
    }
}
// l10n-ignore-end
