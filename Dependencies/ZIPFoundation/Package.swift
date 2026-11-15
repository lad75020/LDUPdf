// swift-tools-version: 6.4
// Integration recipe: exact source revision, not a floating tag requirement.
import PackageDescription
let package = Package(
    name: "LDUPdfZIPFoundation",
    platforms: [.macOS("27.0")],
    dependencies: [
        .package(url: "https://github.com/weichsel/ZIPFoundation.git",
                 revision: "22787ffb59de99e5dc1fbfe80b19c97a904ad48d")
    ],
    targets: []
)
