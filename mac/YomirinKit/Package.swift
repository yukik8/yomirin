// swift-tools-version: 6.2
// よみりんの Mac アプリの殻の部品(#67・#74)。SQLite の口・前の窓の見分け・核を動かす JSContext・画面の WebView・
// サーバへの通信。アプリ(mac/Yomirin.xcodeproj・mac/project.yml から作る)がこれを読み込む。
// 部品だけをアプリの外でテストできるように、Swift Package に分けている(swift test)。
import PackageDescription

let package = Package(
  name: "YomirinKit",
  platforms: [.macOS(.v26)],
  products: [
    .library(name: "YomirinKit", targets: ["YomirinKit"]),
  ],
  targets: [
    .target(name: "YomirinKit", linkerSettings: [.linkedLibrary("sqlite3")]),
    .testTarget(name: "YomirinKitTests", dependencies: ["YomirinKit"]),
    // 開発用: 録ったコマを流して、めくり・本文の枠・列・読みを確かめる(アプリには入らない)
    .executableTarget(name: "yomirin-frames", dependencies: ["YomirinKit"]),
  ]
)
