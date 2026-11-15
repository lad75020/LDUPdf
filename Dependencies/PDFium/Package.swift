// swift-tools-version: 6.4
// Reviewed local binary manifest. Version mismatch is retained in dependency-lock.json.
// Build-time acquisition only: LDUPdf never downloads a dependency at runtime.
import PackageDescription

let package = Package(
    name: "LDUPdfPDFium",
    platforms: [.macOS("27.0")],
    products: [.library(name: "PDFium", targets: ["PDFium"])],
    targets: [
        .binaryTarget(
            name: "PDFium",
            url: "https://github.com/espresso3389/pdfium-xcframework/releases/download/v158.0.8125.0-20261029-150241-20261029-151327/PDFium-chromium-8125-20261029-151327.xcframework.zip",
            checksum: "b7d5dd0f025f523fb8f770414e0345a16f977fc5916dc554e5c6334647a3ff9d"
        )
    ]
)
