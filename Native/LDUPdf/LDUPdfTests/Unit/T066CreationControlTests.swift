import Foundation
import XCTest
@testable import LDUPdf

/// Host-only checks for the T066 Create controls: input-format availability,
/// one-based order/range parsing and sheet selections. Worker creation and
/// publication are covered by the T063 coordinator and native UI scenarios.
@MainActor
final class T066CreationControlTests: XCTestCase {
    func testOnlyRegistryInputFormatsAreOffered() {
        let names = ["a.pdf", "a.DOCX", "a.xlsx", "a.pptx", "a.png", "a.jpg", "a.jpeg", "a.tif", "a.tiff", "a.gif",
                     "a.rtf", "a.txt", "a.html", "a.htm"]
        for name in names {
            let format = PDFCreationViewModel.format(for: URL(fileURLWithPath: "/tmp/" + name))
            XCTAssertNotNil(format, name)
            XCTAssertTrue(ConversionRegistry.inputs.contains(format!), name)
        }
        for name in ["a.csv", "a.xml", "a.doc", "a.pdf.zip", "a"] {
            XCTAssertNil(PDFCreationViewModel.format(for: URL(fileURLWithPath: "/tmp/" + name)), name)
        }
        XCTAssertFalse(PDFCreationViewModel.inputTypes.isEmpty)
    }

    func testPageListKeepsOrderRepeatsAndRanges() throws {
        XCTAssertEqual(try PDFCreationViewModel.numbers("3,1", label: "Pages", count: 3), [2, 0])
        XCTAssertEqual(try PDFCreationViewModel.numbers(" 3, 1 ,3 ", label: "Pages", count: 3), [2, 0, 2])
        XCTAssertEqual(try PDFCreationViewModel.numbers("2-3,1", label: "Pages", count: 3), [1, 2, 0])
        XCTAssertNil(try PDFCreationViewModel.numbers("  ", label: "Pages", count: 3))
    }

    func testPageListRefusesOutOfRangeMalformedAndOversizedSelections() {
        for text in ["0", "4", "3-2", "1,", ",1", "a", "1--2", "1-2-3", "-1"] {
            XCTAssertThrowsError(try PDFCreationViewModel.numbers(text, label: "Pages", count: 3), text)
        }
        XCTAssertThrowsError(try PDFCreationViewModel.numbers("1-65", label: "Frames", count: nil))
        XCTAssertEqual(try PDFCreationViewModel.numbers("1-64", label: "Frames", count: nil)?.count, 64)
    }

    func testSheetSelectionsAreOneBasedAndValidated() throws {
        let sheets = try XCTUnwrap(PDFCreationViewModel.sheets("1:A1:C10; 2:b2:b4", name: "book.xlsx"))
        XCTAssertEqual(sheets, [.init(ordinal: 0, range: "A1:C10"), .init(ordinal: 1, range: "B2:B4")])
        XCTAssertNil(try PDFCreationViewModel.sheets("", name: "book.xlsx"))
        for text in ["0:A1:A2", "1:A1", "1:C3:A1", "x:A1:A2", "1"] {
            XCTAssertThrowsError(try PDFCreationViewModel.sheets(text, name: "book.xlsx"), text)
        }
    }
}
