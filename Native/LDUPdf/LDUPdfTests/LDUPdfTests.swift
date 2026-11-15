import Foundation
import Testing

struct LDUPdfTests {
    @Test func buildHostMatchesDeclaredPlatform() {
        #if os(macOS) && arch(arm64)
        #expect(ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27)
        #else
        Issue.record("LDUPdf bootstrap requires native arm64 macOS 27 or later")
        #endif
    }
}
