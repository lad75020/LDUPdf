import CoreGraphics
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

#if DEBUG && T035_TEST_HOST
/// Literal test recipes for the public typed bridge, not a service or policy
/// implementation. Native objects are created and consumed only on the lane.
nonisolated enum T048RawTransform {
    private typealias F = T048SyntheticPDF

    struct Occurrence: Sendable {
        let source: Int
        let ordinal: Int
        let expected: T048SyntheticPDF.Page
        let change: LDUPdfPageGeometryChange
        let retained: Bool

        static func a(_ ordinal: Int, expected: T048SyntheticPDF.Page? = nil,
            change: LDUPdfPageGeometryChange = .unchanged) -> Self {
            .init(source: 0, ordinal: ordinal, expected: expected ?? T048SyntheticPDF.a[ordinal], change: change, retained: true)
        }
        static func copyA(_ ordinal: Int) -> Self {
            .init(source: 0, ordinal: ordinal, expected: T048SyntheticPDF.a[ordinal], change: .unchanged, retained: false)
        }
        static func copyB(_ ordinal: Int) -> Self {
            .init(source: 1, ordinal: ordinal, expected: T048SyntheticPDF.b[ordinal], change: .unchanged, retained: false)
        }
    }

    struct Recipe: Sendable {
        let name: String
        let command: PageCommand
        let groups: [[Occurrence]]
        let retainPrimaryOrder: Bool
        // Explicit fixture inputs, not inferred permission policy. The bridge
        // receives each real inspector's authored flags and real page count.
        let requiredPermissions: [UInt32]

        var bytes: [Data] {
            requiredPermissions.count == 2 ? [F.pdf(F.a), F.pdf(F.b)] : [F.pdf(F.a)]
        }
        func inspectedInputs() throws -> [LDUPdfPageInput] {
            dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
            return try bytes.enumerated().map { index, data in
                let facts = try LDUPdfNativeStage.inspect(data, password: nil)
                let count = try XCTUnwrap(facts["pageCount"] as? NSNumber).intValue
                let flags = try XCTUnwrap(facts["authoredPermissions"] as? NSNumber).uint32Value
                XCTAssertEqual(count, index == 0 ? F.a.count : F.b.count)
                return LDUPdfPageInput(bytes: data, pageCount: count, authoredPermissions: flags,
                    requiredPermissions: requiredPermissions[index])
            }
        }
        func plans() -> [LDUPdfPagePlan] {
            dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
            return groups.map { group in
                LDUPdfPagePlan(pages: group.map { occurrence in
                    let p = occurrence.expected
                    return LDUPdfPageOccurrence(source: occurrence.source, ordinal: occurrence.ordinal,
                        media: T048RawTransform.rect(p.media), crop: T048RawTransform.rect(p.crop),
                        rotation: p.rotation, change: occurrence.change, retained: occurrence.retained)
                }, retainPrimaryOrder: retainPrimaryOrder)
            }
        }
        func assertLiteralOutput(_ data: Data, outputIndex: Int) throws {
            dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
            let expected = groups[outputIndex].map(\.expected)
            let document = try XCTUnwrap(PDFDocument(data: data))
            XCTAssertEqual(document.pageCount, expected.count)
            for (index, literal) in expected.enumerated() {
                let page = try XCTUnwrap(document.page(at: index))
                XCTAssertEqual(page.string?.trimmingCharacters(in: .whitespacesAndNewlines), literal.label)
                XCTAssertEqual(page.bounds(for: .mediaBox), T048RawTransform.rect(literal.media))
                XCTAssertEqual(page.bounds(for: .cropBox), T048RawTransform.rect(literal.crop))
                XCTAssertEqual((page.rotation % 360 + 360) % 360, literal.rotation)
            }
        }
    }

    static let recipes: [Recipe] = [
        .init(name: "reorder", command: T048Wire.reorder,
            groups: [[.a(2), .a(0), .a(3), .a(1)]], retainPrimaryOrder: false, requiredPermissions: [8]),
        .init(name: "insert", command: .insert(sources: [T048Wire.b([1, 0, 1])], at: 1),
            groups: [[.a(0), .copyB(1), .copyB(0), .copyB(1), .a(1), .a(2), .a(3)]],
            retainPrimaryOrder: true, requiredPermissions: [8, 16]),
        .init(name: "replace", command: .replace(selection: T048Wire.a([1, 2]), sources: [T048Wire.b([1, 1])]),
            groups: [[.a(0), .copyB(1), .copyB(1), .a(3)]], retainPrimaryOrder: true, requiredPermissions: [8, 16]),
        .init(name: "extract", command: .extract(selection: T048Wire.a([3, 1, 3])),
            groups: [[.copyA(3), .copyA(1), .copyA(3)]], retainPrimaryOrder: false, requiredPermissions: [16]),
        .init(name: "split", command: .split(groups: [T048Wire.a([2, 0]), T048Wire.a([3, 1, 3])]),
            groups: [[.copyA(2), .copyA(0)], [.copyA(3), .copyA(1), .copyA(3)]],
            retainPrimaryOrder: false, requiredPermissions: [16]),
        .init(name: "rotate", command: .rotate(selection: T048Wire.a([1, 3]), degrees: 90),
            groups: [[.a(0), .a(1, expected: F.a2.changed(rotation: 180), change: .rotation), .a(2),
                .a(3, expected: F.a4.changed(rotation: 0), change: .rotation)]],
            retainPrimaryOrder: true, requiredPermissions: [8]),
        .init(name: "crop", command: .crop(selection: T048Wire.a([1]), cropBox: .init(x: 20, y: 30, width: 260, height: 330)),
            groups: [[.a(0), .a(1, expected: F.a2.changed(crop: [20, 30, 280, 360]), change: .crop), .a(2), .a(3)]],
            retainPrimaryOrder: true, requiredPermissions: [8]),
        .init(name: "delete", command: .delete(selection: T048Wire.a([1, 3])),
            groups: [[.a(0), .a(2)]], retainPrimaryOrder: true, requiredPermissions: [8]),
        .init(name: "resize", command: .resize(selection: T048Wire.a([1]), mediaBox: .init(x: 0, y: 0, width: 600, height: 780)),
            groups: [[.a(0), .a(1, expected: F.a2.changed(media: [0, 0, 600, 780]), change: .media), .a(2), .a(3)]],
            retainPrimaryOrder: true, requiredPermissions: [8]),
        .init(name: "merge", command: .merge(sources: [T048Wire.b([1, 0]), T048Wire.a([3, 1, 3])]),
            groups: [[.copyB(1), .copyB(0), .copyA(3), .copyA(1), .copyA(3)]],
            retainPrimaryOrder: false, requiredPermissions: [16, 16])
    ]

    private static func rect(_ p: [Int]) -> CGRect {
        CGRect(x: Double(p[0]), y: Double(p[1]), width: Double(p[2] - p[0]), height: Double(p[3] - p[1]))
    }
}
#endif
