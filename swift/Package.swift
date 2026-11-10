// swift-tools-version: 6.2
import PackageDescription

// TOM's logic, separated from its views. Everything the macOS app knows about
// people, meetings, items, feeds and backups lives here, so it can be tested
// without launching a window — the same reason `app/lib/feed_refresh.dart` and
// `commands.dart` had their own tests apart from the widget tree.
//
// Swift 6 language mode is the default for targets built under tools-version
// 6.2 (which is also the first manifest API to know the `.macOS(.v26)` case);
// the strict-concurrency discipline it enforces is exactly what keeps the
// dlopen'd Rust handle honest (one thread at a time, documented at each escape
// hatch). The macOS floor is 26 because that is the Liquid Glass generation the
// app is styled for.
let package = Package(
    name: "TomKit",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        .library(name: "TomKit", targets: ["TomKit"])
    ],
    targets: [
        .target(
            name: "TomKit"
        ),
        .testTarget(
            name: "TomKitTests",
            dependencies: ["TomKit"]
        ),
    ]
)
