// swift-tools-version: 6.2
// よみりんの Mac アプリ(#67・#74)。コードは Swift Package で書き、.app の組み立て(Info.plist・核の JS・
// サンドボックスの署名)は scripts/build-app.sh が行う。
import PackageDescription

let package = Package(
  name: "Yomirin",
  platforms: [.macOS(.v26)],
  products: [
    .executable(name: "Yomirin", targets: ["Yomirin"]),
  ],
  targets: [
    // 殻の部品(SQLite の口・前の窓の見分け・JS の口)。アプリの外でもテストできるように分ける
    .target(name: "YomirinKit", linkerSettings: [.linkedLibrary("sqlite3")]),
    .executableTarget(name: "Yomirin", dependencies: ["YomirinKit"]),
    .testTarget(name: "YomirinKitTests", dependencies: ["YomirinKit"]),
  ]
)
