// T028: the former @MainActor PDFView subclass is retired. PDFKit calls its
// Objective-C draw(page:to:) override from PDFTilePool background threads, which
// traps Swift actor isolation. The value-only AppKit canvas is defined alongside
// PDFSnapshotView; no PDFView callback or mutable SDK document remains in UI.
