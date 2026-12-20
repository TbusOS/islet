import AppKit
import CoreText
import SwiftUI

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: alpha)
    }
}

/// 设计规格 v4。三条纪律：
/// 1. 身体用颜料，状态用灯光；2. 每样东西只出现一次；3. 琥珀只给"等你"（和额度将用完）。
/// 表面只有三种：纯黑、玻璃、黑上抬一层墨色 α0.07。暖意放在亮处（象牙白墨色），不用暖黑。
enum Theme {
    // MARK: 墨色（文字、描边、抬升块的基色）
    static let inkHex: UInt32 = 0xF4F0E7
    static func ink(_ alpha: Double) -> Color { Color(hex: inkHex, alpha: alpha) }

    /// 黑底上的亮度依次为 0.898 / 0.748 / 0.590 / 0.402，级差均匀
    static let t1 = ink(0.92)
    static let t2 = ink(0.72)
    static let t3 = ink(0.52)
    static let t4 = ink(0.30)
    static let lift = ink(0.07)

    // MARK: 表面
    static let scrim = Color.black.opacity(0.30)
    static let smoke = Color.black.opacity(0.46)
    static let smokeHover = Color.black.opacity(0.62)
    static let solid = Color.black
    static let glassTint = Color.black.opacity(0.20)
    static let reducedTransparencyBase = Color(hex: 0x161618)

    // MARK: 状态色（OKLCH 推导，按紧急程度排响度）
    static let amber = Color(hex: 0xFFB334)      // oklch(0.82 0.158 75)：只给 NEEDS YOU 和额度将用完
    static let working = Color(hex: 0x6EDEA2)    // oklch(0.82 0.135 158)
    static let doneUnread = Color(hex: 0x80BDFB) // oklch(0.78 0.11 250)
    static let danger = Color(hex: 0xFF645F)     // oklch(0.70 0.19 25)：STOPPED、临界
    static let coral = Color(hex: 0xD97757)      // 品牌：发送、光标、✻

    /// 吉祥物体色：统一 L 0.78、C 0.085；按"取第一个没人用的"分配
    /// 陶土、鼠尾草、潟湖、鸢尾、贝壳、燕麦
    static let mascotPalette: [Color] = [0xE7A58E, 0xA3C69C, 0x71C7D1, 0xB9A5E0, 0xE2A1BF, 0xD8D2C4]
        .map { Color(hex: $0) }
    static let oatIndex = 5

    // MARK: 描边：一律上亮下暗（洞口那圈玻璃切边）
    static func edge(_ top: Double, _ bottom: Double, _ base: Color? = nil) -> LinearGradient {
        let c = base ?? Color(hex: inkHex)
        return LinearGradient(colors: [c.opacity(top), c.opacity(bottom)], startPoint: .top, endPoint: .bottom)
    }
    static let edgeSolid = edge(0.14, 0.04)
    static let edgeSmoke = edge(0.10, 0.03)
    static let edgeHover = edge(0.20, 0.06)
    /// 等你的岛：琥珀描边，上 0.90 下 0.55
    static let edgeAmber = edge(0.90, 0.55, amber)

    // MARK: 几何
    static let gap: CGFloat = 8
    static let channel: CGFloat = 20            // 卡片与终端之间的水道
    static let islandRadius: CGFloat = 18
    static let blockRadius: CGFloat = 8
    static let sidebarWidth: CGFloat = 320
    static let cardHeight: CGFloat = 82
    static let composerHeight: CGFloat = 52
    static let dockHeight: CGFloat = 88
    static let titleStripHeight: CGFloat = 36
    static let filletRadius: CGFloat = 10

    // MARK: 字体
    // 四种字体，分工固定：
    // - Commit Mono（可变字体）：名字、路径、命令、工具动词。界面用 400 / 600，开 cv03 方点、ss03、ss04、ss05 智能字距
    // - Commit Mono 静态 400 / 700 + 斜体：终端。只开 cv03，关连字和 ss01 / ss02 / ss05
    // - Departure Mono：所有拉丁读数（只用 11pt，字距 0）
    // - Ark Pixel 12px：读数里的中文状态词和快捷键符号（只用 12pt）
    // - SF Pro + 苹方：正文和句子；中文不低于 12pt
    static func code(_ size: CGFloat, _ weight: CGFloat = 400) -> Font {
        FontKit.commit(size: size, weight: weight)
    }

    static func term(_ size: CGFloat, bold: Bool = false) -> Font {
        FontKit.terminal(size: size, bold: bold)
    }

    static func pixel(_ size: CGFloat = 11) -> Font {
        .custom("DepartureMono-Regular", size: size)
    }

    /// 像素中文：只给白名单里的状态词（用完 / 恢复 / 将压缩 / 断线 / 连接）和 ↩ ⇧ ⌘ ⏵
    static func pixelCJK() -> Font {
        .custom("Ark-Pixel-12px-Mono-zh-Hans-Regular", size: 12)
    }

    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }

    /// 上下文仪表：<60% 墨色 α0.52，60–84% 墨色 α0.92，≥85% 红。琥珀不进上下文仪表
    static func contextColor(_ v: Double) -> Color {
        v < 0.60 ? ink(0.52) : (v < 0.85 ? ink(0.92) : danger)
    }

    /// 卡片上的上下文小条：不用红（一张卡只许一处状态色，红留给 STOPPED 的灯和标题条），
    /// 越满越亮：<60% α0.45，60–84% α0.72，≥85% 最亮的墨色
    static func contextColorCard(_ v: Double) -> Color {
        v < 0.60 ? ink(0.45) : (v < 0.85 ? ink(0.72) : ink(1.0))
    }
}

/// 终端配色（接 libghostty 时写进它的配置）。背景、前景、光标与 islet 一致；
/// 16 色的色相取自 islet 状态色（红 25、蓝 250）和 Claude 的绿（150），黄比琥珀更黄更淡，免得测试警告冒充"等你"。
enum TerminalPalette {
    static let background: UInt32 = 0x000000
    static let foreground: UInt32 = 0xE0DDD5
    static let cursor: UInt32 = 0xD97757
    static let cursorText: UInt32 = 0x000000
    static let selection: UInt32 = 0x4A2F24
    static let ansi: [UInt32] = [
        0x181817, 0xED756E, 0x6FC884, 0xE8BE62, 0x6DA9E7, 0xC18DD8, 0x6AC9CE, 0xB0ADA6,
        0x7F7D78, 0xFF9189, 0x8CE6A0, 0xF7D883, 0x8FC6FF, 0xDCABF2, 0x93E5E9, 0xF4F0E7,
    ]
    /// 只放英文等宽字体；中文走 font-codepoint-map 映射到 cjkFont（见 GhosttyLook 的说明）
    static let fontFamilies = ["CommitMono"]
    static let cjkFont = "PingFang SC"
    /// 格宽收窄 10%：汉字占两格时字间空隙从约 8px 降到约 4px（2x 屏），英文跟着紧 10%。开发时用 --dev-cell-adjust 试别的值
    static let cellWidthAdjust = "-10%"
    /// 设置 › 外观里改，下次启动生效（AppearancePrefs）
    static let fontSize = CGFloat(AppearancePrefs.terminalFontSize)
    static let cellHeight: CGFloat = 18
}

/// 用 CoreText 构造带可变轴和 OpenType 特性的字体，按 (字号, 字重) 缓存
enum FontKit {
    private static let wght = 0x7767_6874 as NSNumber // 'wght'
    private static let ital = 0x6974_616C as NSNumber // 'ital'
    private static var commitBase: CTFontDescriptor?
    private static var cache: [String: Font] = [:]

    /// App 启动时调用：注册包里所有字体，并记下可变字体的基础描述
    static func registerBundledFonts() {
        let urls = (Bundle.main.urls(forResourcesWithExtension: "otf", subdirectory: nil) ?? [])
            + (Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? [])
        for url in urls {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            if url.lastPathComponent.hasPrefix("CommitMonoV143-VF"),
               let descs = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor] {
                commitBase = descs.first
            }
        }
    }

    private static func feature(_ tag: String, _ on: Bool) -> [CFString: Any] {
        [kCTFontOpenTypeFeatureTag: tag, kCTFontOpenTypeFeatureValue: on ? 1 : 0]
    }

    static func commit(size: CGFloat, weight: CGFloat) -> Font {
        let key = "ui-\(size)-\(weight)"
        if let f = cache[key] { return f }
        guard let base = commitBase else {
            return .custom(weight >= 600 ? "CommitMono-Bold" : "CommitMono-Regular", size: size)
        }
        let attrs: [CFString: Any] = [
            kCTFontVariationAttribute: [wght: weight, ital: 0],
            kCTFontFeatureSettingsAttribute: [
                feature("cv03", true), feature("ss03", true), feature("ss04", true), feature("ss05", true),
            ],
        ]
        let desc = CTFontDescriptorCreateCopyWithAttributes(base, attrs as CFDictionary)
        let f = Font(CTFontCreateWithFontDescriptor(desc, size, nil))
        cache[key] = f
        return f
    }

    /// 量 Commit Mono 界面字的宽度（判断命令在卡片里会不会被截断）
    static func commitWidth(_ text: String, size: CGFloat, weight: CGFloat) -> CGFloat {
        let font: CTFont
        if let base = commitBase {
            let attrs: [CFString: Any] = [kCTFontVariationAttribute: [wght: weight, ital: 0]]
            font = CTFontCreateWithFontDescriptor(
                CTFontDescriptorCreateCopyWithAttributes(base, attrs as CFDictionary), size, nil)
        } else {
            font = CTFontCreateWithName((weight >= 600 ? "CommitMono-Bold" : "CommitMono-Regular") as CFString, size, nil)
        }
        let str = NSAttributedString(string: text, attributes: [.font: font])
        return CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(str), nil, nil, nil))
    }

    static func terminal(size: CGFloat, bold: Bool) -> Font {
        let key = "term-\(size)-\(bold)"
        if let f = cache[key] { return f }
        let attrs: [CFString: Any] = [
            kCTFontNameAttribute: bold ? "CommitMono-Bold" : "CommitMono-Regular",
            kCTFontFeatureSettingsAttribute: [
                feature("cv03", true), feature("calt", false),
                feature("ss01", false), feature("ss02", false), feature("ss05", false),
            ],
        ]
        let desc = CTFontDescriptorCreateWithAttributes(attrs as CFDictionary)
        let f = Font(CTFontCreateWithFontDescriptor(desc, size, nil))
        cache[key] = f
        return f
    }
}
