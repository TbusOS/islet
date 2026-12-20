// swift-tools-version:6.0
import PackageDescription

// 五个目标：
// - IsletKit：连接、协议、状态（只用 Foundation / NIO / CryptoKit，Mac 和以后的 iPhone 版共用）
// - IsletWire：islet-hostd 的线上格式和「能听哪些地址」（只用 Foundation），App 和主机上的服务共用
// - Islet：Mac App（SwiftUI + libghostty-spm 终端）
// - islet-probe：不开界面的测试程序，用 IsletKit 连主机做自动化验证
// - islet-hostd：跑在主机上的 Tailscale 直连小服务（第 5 步后一半，DESIGN.md 第 22 节）。
//   不用 NIO，只用 Foundation 和系统的 CryptoKit（swift-crypto 在 Apple 平台上直接转用它），二进制小，拷到主机上方便
let package = Package(
    name: "Islet",
    // English is the development language; the UI also ships Simplified Chinese (DESIGN.md §23). Translations live in Resources/<lang>.lproj of the IsletKit and Islet targets
    defaultLocalization: "en",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    products: [
        .library(name: "IsletKit", targets: ["IsletKit"]),
        .executable(name: "islet-hostd", targets: ["islet-hostd"]),
    ],
    dependencies: [
        // E14 选定（DESIGN.md 13.1）。0.x 版本，锁死，升级当成单独一件事做
        .package(url: "https://github.com/apple/swift-nio-ssh.git", exact: "0.15.5"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.80.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0"..<"6.0.0"),
        // E12 选定（DESIGN.md 13.1）：宿主喂数据的终端，锁版本
        .package(url: "https://github.com/Lakr233/libghostty-spm", exact: "2.2.2026121401"),
    ],
    targets: [
        .target(
            name: "IsletWire",
            path: "Sources/IsletWire",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "islet-hostd",
            dependencies: [
                "IsletWire",
                .product(name: "Crypto", package: "swift-crypto"),
            ],
            path: "Sources/IsletHost",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "IsletKit",
            dependencies: [
                "IsletWire",
                .product(name: "NIOSSH", package: "swift-nio-ssh"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "Crypto", package: "swift-crypto"),
            ],
            path: "Sources/IsletKit",
            // User-facing text such as connection-problem explanations (to be reused by an iPhone version), built into Islet_IsletKit.bundle
            resources: [.process("Resources")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "Islet",
            dependencies: [
                "IsletKit",
                .product(name: "GhosttyTerminal", package: "libghostty-spm"),
                .product(name: "GhosttyKit", package: "libghostty-spm"),
            ],
            path: "Sources/Islet",
            // App UI text, built into Islet_Islet.bundle (scripts/bundle.sh copies it into Contents/Resources)
            resources: [.process("Resources")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "islet-probe",
            dependencies: [
                "IsletKit",
                "IsletWire",
                // 只用来在测试程序里起一个本地转发器（模拟网断）
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                // 第 5 步：本机的 SSH 测试服务器（测密码登录、装密钥，只听 127.0.0.1）
                .product(name: "NIOSSH", package: "swift-nio-ssh"),
            ],
            path: "Sources/IsletProbe",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
