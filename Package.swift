// swift-tools-version:5.9
import PackageDescription

// 核心逻辑（VoiceInputCore）只依赖 Foundation，可以单独测试；
// 菜单栏程序（VoiceInput）只能在 macOS 上编译。
var targets: [Target] = [
    .target(name: "VoiceInputCore"),
    .testTarget(name: "VoiceInputCoreTests", dependencies: ["VoiceInputCore"]),
]
var products: [Product] = []

#if os(macOS)
targets.append(.executableTarget(name: "VoiceInput", dependencies: ["VoiceInputCore"]))
products.append(.executable(name: "VoiceInput", targets: ["VoiceInput"]))
#endif

let package = Package(
    name: "VoiceInput",
    platforms: [.macOS(.v14)],
    products: products,
    targets: targets
)
