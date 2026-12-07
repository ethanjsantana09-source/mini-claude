// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MiniClaude",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "MiniClaudeCore", path: "Sources/MiniClaudeCore"),
        .executableTarget(
            name: "mini-claude", dependencies: ["MiniClaudeCore"], path: "Sources/MiniClaude",
            exclude: [],
            // embeds Info.plist so macOS can show why the widget asks to control Terminal/iTerm2
            linkerSettings: [.unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist",
                                           "-Xlinker", Context.packageDirectory + "/Info.plist"])]),
        .testTarget(name: "MiniClaudeTests", dependencies: ["MiniClaudeCore"], path: "Tests/MiniClaudeTests"),
    ]
)
