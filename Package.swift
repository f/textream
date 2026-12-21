// swift-tools-version: 6.2
import PackageDescription

// The Xcode app target compiles the same folders as one module.
let sources = "Textream/Textream/VoiceReplacement"
let settings: [SwiftSetting] = [
    .swiftLanguageMode(.v5),
    .defaultIsolation(MainActor.self),
    .enableUpcomingFeature("MemberImportVisibility"),
]

let package = Package(
    name: "TextreamVoice",
    platforms: [.macOS(.v15)],
    products: [
        // Every feature and option, without an interface.
        .library(name: "TextreamVoice", targets: ["TextreamVoice"]),
        // Optional settings window and island.
        .library(name: "TextreamVoiceUI", targets: ["TextreamVoiceUI"]),
        // Runs the library. Add -UI for the interface.
        .executable(name: "textream-voice", targets: ["textream-voice"]),
    ],
    targets: [
        .target(name: "TextreamVoice", path: sources, exclude: ["ui", "app"],
                sources: ["core", "audio", "recognition", "integration", "session"], swiftSettings: settings),
        .target(name: "TextreamVoiceUI", dependencies: ["TextreamVoice"], path: sources + "/ui", swiftSettings: settings),
        .executableTarget(name: "textream-voice", dependencies: ["TextreamVoice", "TextreamVoiceUI"],
                          path: sources + "/app", swiftSettings: settings),
    ]
)
