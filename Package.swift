// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ClipySync",
    platforms: [.macOS(.v13)],
    targets: [
        // 同期の中身（Clipyのデータベースの読み書き、統合、同期フォルダとのやり取り）
        .target(
            name: "ClipySyncCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        // メニューバーアプリ本体
        .executableTarget(
            name: "ClipySync",
            dependencies: ["ClipySyncCore"]
        ),
        .testTarget(
            name: "ClipySyncCoreTests",
            dependencies: ["ClipySyncCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
