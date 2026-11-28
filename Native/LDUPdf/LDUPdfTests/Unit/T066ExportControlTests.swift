import XCTest
@testable import LDUPdf

final class T066ExportControlTests: XCTestCase {
    @MainActor func testRangeKeepsOneBasedOrderRepeatsAndBounds() throws {
        XCTAssertEqual(try ExportControls.pages("3, 1, 3, 2-3", count: 3), [2, 0, 2, 1, 2])
        XCTAssertEqual(try ExportControls.pages("", count: 3), [0, 1, 2])
        for invalid in ["0", "4", "3-1", "1,,2", "1-", "1.0"] {
            XCTAssertThrowsError(try ExportControls.pages(invalid, count: 3), invalid)
        }
    }

    @MainActor func testOptionsRetainRasterAndTextChoices() throws {
        var controls = ExportControls()
        controls.format = .png
        controls.dpi = "96"
        controls.transparent = true
        XCTAssertEqual(try controls.options(), .png(.init(dpi: 96, colorProfile: "sRGB", alpha: true, background: "transparent")))
        controls.format = .jpeg
        controls.quality = 0.75
        XCTAssertEqual(try controls.options(), .jpeg(.init(dpi: 96, colorProfile: "sRGB", quality: 0.75, background: "white")))
        controls.format = .tiff
        controls.multipage = true
        XCTAssertEqual(try controls.options(), .tiff(.init(dpi: 96, colorProfile: "sRGB", frames: "multipage", bitDepth: 8)))
        controls.format = .txt
        XCTAssertEqual(try controls.options(), .txt(.init(encoding: "UTF-8", pageSeparator: "\u{000C}", ocr: false)))
        for format in ConversionFormat.allCases where format != .pdf {
            controls.format = format
            XCTAssertEqual(try controls.options().format, format)
        }
        controls.format = .png
        controls.dpi = "nan"
        XCTAssertThrowsError(try controls.options())
    }
}
