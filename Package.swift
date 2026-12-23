// swift-tools-version:6.0
import PackageDescription

// Six targets:
// - IsletKit: connections, protocol, state (only Foundation / NIO / CryptoKit; shared by the Mac app and a later iPhone version)
// - IsletWire: islet-hostd's wire format and which addresses it may listen on (only Foundation); shared by the app and the host service
// - IsletPlay: the islander as a puppet and what the camera sees (SwiftUI drawing, Vision); shared by the Mac app and a later iPhone version (DESIGN.md §28)
// - Islet: the Mac app (SwiftUI + libghostty-spm terminal)
// - islet-probe: test program without a UI, connects to a host with IsletKit for automated checks
// - islet-hostd: small service on the host for direct connections over Tailscale (second half of step 5, DESIGN.md §22).
//   No NIO, only Foundation and the system CryptoKit (swift-crypto re-exports it on Apple platforms): a small binary, easy to copy to the host
let package = Package(
    name: "Islet",
    // English is the development language; the UI also ships Simplified Chinese (DESIGN.md §23). Translations live in Resources/<lang>.lproj of the IsletKit and Islet targets
    defaultLocalization: "en",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    products: [
        // The iPhone app (ios/) takes these two
        .library(name: "IsletPlay", targets: ["IsletPlay"]),
        .library(name: "IsletKit", targets: ["IsletKit"]),
        .executable(name: "islet-hostd", targets: ["islet-hostd"]),
    ],
    dependencies: [
        // Chosen in E14 (DESIGN.md §13.1). A 0.x version, pinned; upgrading is a separate task
        .package(url: "https://github.com/apple/swift-nio-ssh.git", exact: "0.15.5"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.80.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0"..<"6.0.0"),
        // Chosen in E12 (DESIGN.md §13.1): a terminal fed with data by its host app, version pinned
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
        .target(
            name: "IsletPlay",
            path: "Sources/IsletPlay",
            // The hand and face models, already compiled for Core ML
            resources: [.copy("Resources/HandJoints.mlmodelc"), .copy("Resources/FacePoints.mlmodelc"), .copy("Resources/FaceLooks.mlmodelc"), .copy("Resources/Fingers.bin")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "Islet",
            dependencies: [
                "IsletKit",
                "IsletPlay",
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
                "IsletPlay",
                // Only for a local relay in the test program (simulates a network cut)
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                // Step 5: local SSH test server (tests password sign-in and key installation, listens only on 127.0.0.1)
                .product(name: "NIOSSH", package: "swift-nio-ssh"),
            ],
            path: "Sources/IsletProbe",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
