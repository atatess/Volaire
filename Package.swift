// swift-tools-version: 6.0
import PackageDescription

let modules = ["VolaireCore", "VolaireAX", "VolaireAuth", "VolaireTransport", "VolaireLive", "VolaireVoice"]
let package = Package(
    name: "Volaire",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Volaire", targets: ["Volaire"])],
    targets: modules.map { .target(name: $0, dependencies: $0 == "VolaireLive" ? ["VolaireTransport"] : $0 == "VolaireVoice" ? ["TinyASR"] : []) }
      // Reads English speech. Its source is beside it, and Scripts/build-tinyasr.sh makes the same bytes from it.
      + [.binaryTarget(name: "TinyASR", path: "Vendor/TinyASR/TinyASR.xcframework")]
      + modules.map { .testTarget(name: $0 + "Tests", dependencies: [.byName(name: $0)]) }
      + [.executableTarget(name: "Volaire", dependencies: modules.map { .byName(name: $0) })]
      + [.testTarget(name: "VolaireTests", dependencies: ["Volaire", "VolaireCore"])]
)
