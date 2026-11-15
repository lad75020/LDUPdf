import Foundation
import XCTest
@testable import LDUPdf

@MainActor
final class ContentElementTests: XCTestCase {
    private let session = SessionID(rawValue: UUID())
    private let revision = RevisionID(rawValue: UUID())
    private let first = PageID(rawValue: UUID())
    private let second = PageID(rawValue: UUID())

    func testUnicodeTextAndExistingStyleRoundTripWithoutRenderingClaim() throws {
        let unicode = "العربية עברית 日本語 中文 👩🏽‍💻 e\u{301}"
        let descriptor = try text(unicode)
        let value = try element(.text(descriptor: descriptor))
        XCTAssertEqual(try roundTrip(value), value)
        XCTAssertEqual(descriptor.text.utf8.map { $0 }, unicode.utf8.map { $0 })
        XCTAssertEqual(descriptor.style, style)
        XCTAssertNoThrow(try value.validate(in: context))
    }

    func testTextLimitsCountUTF8BytesAndValidateDirectStyleAdmission() throws {
        XCTAssertNoThrow(try text(String(repeating: "界", count: 1365) + "a"))
        XCTAssertThrowsError(try text(String(repeating: "界", count: 1366)))
        XCTAssertThrowsError(try text(" \n"))
        XCTAssertThrowsError(try text("a", style: TextStyleValue(fontName: "Font", fontSize: .nan,
            color: nil, alignment: nil)))
        XCTAssertThrowsError(try text("a", style: TextStyleValue(fontName: String(repeating: "界", count: 86),
            fontSize: 12, color: nil, alignment: nil)))
    }

    func testFontReferencesAreOpaqueAndSubstitutionRequirementsAreExplicit() throws {
        let id = UUID()
        let full = try FontSupportValue(referenceID: id, embedding: .embedded,
            glyphSupport: .supported, substitution: .none)
        XCTAssertEqual(try roundTrip(full), full)
        for embedding in [FontEmbeddingValue.subset, .missing] {
            XCTAssertThrowsError(try FontSupportValue(referenceID: id, embedding: embedding,
                glyphSupport: .unknown, substitution: .none))
            XCTAssertNoThrow(try FontSupportValue(referenceID: id, embedding: embedding,
                glyphSupport: .unknown, substitution: .previewRequired))
        }
        for support in [FontGlyphSupportValue.unknown, .missingGlyphs] {
            XCTAssertThrowsError(try FontSupportValue(referenceID: id, embedding: .embedded,
                glyphSupport: support, substitution: .none))
        }
        try rejects(full, changing: ["referenceID": "/Library/Fonts/private.ttf"])
        try rejects(full, changing: ["embedding": "remote"])
        try rejects(full, changing: ["filePath": "/tmp/font"])
    }

    func testSelectorRequiresNonemptyBoundedLocatorFingerprintAndValidQuads() throws {
        XCTAssertNoThrow(try ContentSelector(token: token()))
        XCTAssertThrowsError(try ContentSelector(token: token(locator: "")))
        XCTAssertThrowsError(try ContentSelector(token: token(fingerprint: "")))
        XCTAssertThrowsError(try ContentSelector(token: token(quads: [])))
        XCTAssertThrowsError(try ContentSelector(token: token(locator: String(repeating: "界", count: 21_846))))
        XCTAssertThrowsError(try ContentSelector(token: token(quads: [quad(width: 0)])))
        let selector = try ContentSelector(token: token())
        var wire = try object(selector)
        var nested = try XCTUnwrap(wire["token"] as? [String: Any])
        nested["pointer"] = 123
        wire["token"] = nested
        try rejectsObject(ContentSelector.self, wire)
    }

    func testLiveContextRejectsStaleSessionRevisionFingerprintAndMissingPages() throws {
        let value = try element(.text(descriptor: text()))
        let contexts = [
            SelectionContext(sessionID: SessionID(rawValue: UUID()), revisionID: revision, pages: context.pages),
            SelectionContext(sessionID: session, revisionID: RevisionID(rawValue: UUID()), pages: context.pages),
            SelectionContext(sessionID: session, revisionID: revision,
                pages: [PageContentIdentity(pageID: first, contentFingerprint: "changed")]),
            SelectionContext(sessionID: session, revisionID: revision, pages: []),
            SelectionContext(sessionID: session, revisionID: revision, pages: context.pages + context.pages)
        ]
        for stale in contexts {
            XCTAssertThrowsError(try value.validate(in: stale)) { error in
                XCTAssertEqual((error as? OperationError)?.code, .revisionConflict)
            }
        }
    }

    func testBoundsRejectCollapsedCrossedNonfiniteAndOverflowGeometry() throws {
        let payload = ContentPayload.text(descriptor: try text())
        let crossed = PDFQuad(lowerLeft: PDFPoint(x: 0, y: 0), lowerRight: PDFPoint(x: 1, y: 1),
            upperRight: PDFPoint(x: 0, y: 1), upperLeft: PDFPoint(x: 1, y: 0))
        let invalid = [quad(width: 0), quad(width: .infinity), crossed,
            quad(x: -.greatestFiniteMagnitude, width: .greatestFiniteMagnitude),
            quad(x: .greatestFiniteMagnitude, width: 1)]
        for bounds in invalid { XCTAssertThrowsError(try element(payload, bounds: bounds)) }
    }

    func testTransformsRequireFiniteRepresentableInverseAndTransformedBounds() throws {
        for coefficients in [[1.0, 0, 0, 0, 0, 0], [1, 2, 2, 4, 0, 0],
                             [.nan, 0, 0, 1, 0, 0], [.infinity, 0, 0, 1, 0, 0],
                             [1e308, 0, 0, 1e308, 0, 0], [1e-320, 0, 0, 1, 0, 0]] {
            XCTAssertThrowsError(try ContentTransformValue(a: coefficients[0], b: coefficients[1],
                c: coefficients[2], d: coefficients[3], tx: coefficients[4], ty: coefficients[5]))
        }
        let rotated = try ContentTransformValue(a: 0, b: 1, c: -1, d: 0, tx: 20, ty: 0)
        XCTAssertEqual(try roundTrip(rotated), rotated)
        XCTAssertNoThrow(try element(.text(descriptor: text()), transform: rotated))
        let huge = try ContentTransformValue(a: 1e200, b: 0, c: 0, d: 1, tx: 0, ty: 0)
        XCTAssertThrowsError(try element(.text(descriptor: text()), bounds: quad(width: 1e200), transform: huge))
    }

    func testImageOccurrencesKeepSeparateIdentityForSharedResource() throws {
        let shared = UUID(), chosen = UUID(), other = UUID()
        let a = try image(occurrenceID: chosen, resourceID: shared)
        let b = try image(occurrenceID: other, resourceID: shared)
        XCTAssertNotEqual(a.occurrenceID, b.occurrenceID)
        XCTAssertEqual(a.resourceID, b.resourceID)
        XCTAssertEqual(try roundTrip(try element(.image(descriptor: a))), try element(.image(descriptor: a)))
        XCTAssertThrowsError(try image(occurrenceID: shared, resourceID: shared))
    }

    func testImageDimensionsPixelBudgetAndNormalizedCropAreBounded() throws {
        for size in [(0, 1), (-1, 1), (Int.max, 2), (32_769, 1), (32_768, 32_768)] {
            XCTAssertThrowsError(try image(width: size.0, height: size.1))
        }
        XCTAssertNoThrow(try image(width: 10_000, height: 10_000))
        for crop in [PDFRect(x: -0.1, y: 0, width: 1, height: 1),
                     PDFRect(x: 0, y: 0, width: 0, height: 1),
                     PDFRect(x: 0.5, y: 0, width: 0.6, height: 1),
                     PDFRect(x: 0, y: .nan, width: 1, height: 1),
                     PDFRect(x: .greatestFiniteMagnitude, y: 0, width: .greatestFiniteMagnitude, height: 1)] {
            XCTAssertThrowsError(try image(crop: crop))
        }
        XCTAssertNoThrow(try image(crop: PDFRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)))
        try rejects(try image(), changing: ["pixelFormat": "nativePointer"])
        var wire = try object(image())
        var crop = try XCTUnwrap(wire["crop"] as? [String: Any])
        crop["clipPath"] = "ignored"
        wire["crop"] = crop
        try rejectsObject(ImageOccurrenceDescriptor.self, wire)
    }

    func testContentKindMustMatchClosedPayload() throws {
        XCTAssertThrowsError(try ContentElement(selector: ContentSelector(token: token()), kind: .image,
            bounds: quad(), transform: .identity, payload: .text(descriptor: text()), editability: editable()))
        let value = try element(.text(descriptor: text()))
        try rejects(value, changing: ["kind": "attachment"])
        var wire = try object(value)
        wire["payload"] = ["text": ["descriptor": try object(text())],
                           "image": ["descriptor": try object(image())]]
        try rejectsObject(ContentElement.self, wire)
        wire["payload"] = ["script": [:]]
        try rejectsObject(ContentElement.self, wire)
        wire["payload"] = ["text": ["descriptor": try object(text()), "extra": 1]]
        try rejectsObject(ContentElement.self, wire)
    }

    func testAttachmentsAreBoundedOpaqueResourcesWithSafeUnicodeNames() throws {
        let value = try AttachmentDescriptor(resourceID: UUID(), fileName: "資料 résumé.pdf", declaredBytes: 1024)
        XCTAssertEqual(try roundTrip(try element(.attachment(descriptor: value))), try element(.attachment(descriptor: value)))
        for name in ["", "..", "../a.pdf", "/tmp/a", "a\\b", "C:a.pdf", ".hidden", "a\0b", "a\nb", "%2e%2e%2fa", "a. "] {
            XCTAssertThrowsError(try AttachmentDescriptor(resourceID: UUID(), fileName: name, declaredBytes: 1))
        }
        XCTAssertNoThrow(try AttachmentDescriptor(resourceID: UUID(), fileName: String(repeating: "界", count: 85), declaredBytes: 1))
        XCTAssertThrowsError(try AttachmentDescriptor(resourceID: UUID(), fileName: String(repeating: "界", count: 86), declaredBytes: 1))
        for bytes in [Int64(-1), 0, AttachmentDescriptor.maximumDeclaredBytes + 1, .max] {
            XCTAssertThrowsError(try AttachmentDescriptor(resourceID: UUID(), fileName: "a.pdf", declaredBytes: bytes))
        }
        XCTAssertNoThrow(try AttachmentDescriptor(resourceID: UUID(), fileName: "a.pdf",
            declaredBytes: AttachmentDescriptor.maximumDeclaredBytes))
        try rejects(value, changing: ["resourceID": "file:///private/a.pdf"])
        try rejects(value, changing: ["bytes": [1, 2, 3]])
    }

    func testLinksReuseTargetsAndRequireLiveInternalPageMembership() throws {
        for url in ["https://example.com/資料?q=1", "http://example.com"] {
            let link = try LinkContentDescriptor(target: .web(url: url))
            XCTAssertEqual(try roundTrip(link), link)
        }
        for url in ["javascript:alert(1)", "file:///tmp/a", "../a", "https://", "https://user:pass@example.com",
                    "https://example.com/\n", "https://example.com/%00", "https://example.com/\\x"] {
            XCTAssertThrowsError(try LinkContentDescriptor(target: .web(url: url)))
        }
        let target = LinkTargetValue.internal(anchor: ReaderAnchor(fitPageID: second))
        let value = try element(.link(descriptor: LinkContentDescriptor(target: target)))
        XCTAssertNoThrow(try value.validate(in: context))
        XCTAssertThrowsError(try value.validate(in: SelectionContext(sessionID: session, revisionID: revision,
            pages: [context.pages[0]])))
    }

    func testEditabilityAndPermissionsAreEnforcedWithoutGrantingExecution() throws {
        XCTAssertThrowsError(try ContentEditability(editable: false, reason: nil, requiredPermissions: [.edit]))
        XCTAssertThrowsError(try ContentEditability(editable: true, reason: "blocked", requiredPermissions: [.edit]))
        XCTAssertThrowsError(try ContentEditability(editable: true, requiredPermissions: []))
        XCTAssertThrowsError(try ContentEditability(editable: true, requiredPermissions: [.edit, .edit]))
        let value = try element(.text(descriptor: text()))
        XCTAssertNoThrow(try value.authorizeEditing(in: context, permissions: permissions(canEdit: true)))
        XCTAssertThrowsError(try value.authorizeEditing(in: context, permissions: permissions(canEdit: false))) { error in
            XCTAssertEqual((error as? OperationError)?.code, .permissionDenied)
        }
        let blocked = try element(.text(descriptor: text()), editability:
            ContentEditability(editable: false, reason: "Unsupported source encoding", requiredPermissions: [.edit]))
        XCTAssertThrowsError(try blocked.authorizeEditing(in: context, permissions: permissions(canEdit: true)))
        let review = try element(.text(descriptor: TextContentDescriptor(text: "replacement", style: style,
            font: FontSupportValue(referenceID: UUID(), embedding: .subset, glyphSupport: .unknown,
                substitution: .previewRequired))))
        XCTAssertThrowsError(try review.authorizeEditing(in: context, permissions: permissions(canEdit: true))) { error in
            XCTAssertEqual((error as? OperationError)?.code, .fidelityRequiresReview)
        }
        let unsupported = try element(.text(descriptor: TextContentDescriptor(text: "replacement", style: style,
            font: FontSupportValue(referenceID: UUID(), embedding: .missing, glyphSupport: .missingGlyphs,
                substitution: .unsupported))))
        XCTAssertThrowsError(try unsupported.authorizeEditing(in: context, permissions: permissions(canEdit: true))) { error in
            XCTAssertEqual((error as? OperationError)?.code, .unsupportedContent)
        }
    }

    func testStrictDecodingRejectsUnknownFieldsNullOptionalsAndMalformedNestedValues() throws {
        let descriptor = try text(), value = try element(.text(descriptor: descriptor))
        try rejects(value, changing: ["unknown": true])
        try rejects(value, changing: ["editability": NSNull()])
        try rejects(try editable(), changing: ["reason": NSNull()])
        try rejects(try editable(), changing: ["reason": 42])
        try rejects(try editable(), changing: ["requiredPermissions": ["bypass"]])
        try rejects(descriptor, changing: ["style": ["fontName": "A", "fontSize": 12, "color": NSNull()]])
        try rejects(descriptor, changing: ["font": ["referenceID": UUID().uuidString, "embedding": "embedded",
            "glyphSupport": "supported", "substitution": "none", "path": "private"]])
        var wire = try object(value)
        var bounds = try XCTUnwrap(wire["bounds"] as? [String: Any])
        bounds["z"] = 1
        wire["bounds"] = bounds
        try rejectsObject(ContentElement.self, wire)
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "Infinity",
            negativeInfinity: "-Infinity", nan: "NaN")
        var transform = try object(ContentTransformValue.identity)
        transform["tx"] = "NaN"
        XCTAssertThrowsError(try decoder.decode(ContentTransformValue.self,
            from: JSONSerialization.data(withJSONObject: transform)))
    }

    func testEveryNewDescriptorClosesItsDecoderAndPreservesRequiredFields() throws {
        try rejects(try ContentSelector(token: token()), changing: ["extra": true])
        try rejects(ContentTransformValue.identity, changing: ["extra": true])
        try rejects(try text(), changing: ["extra": true])
        try rejects(try image(), changing: ["extra": true])
        let link = try LinkContentDescriptor(target: .web(url: "https://example.com"))
        try rejects(link, changing: ["extra": true])
        try rejects(link, changing: ["target": ["web": ["url": "https://example.com", "launch": true]]])
        try rejects(link, changing: ["target": ["web": ["url": "https://example.com"], "internal": [:]]])
        try rejects(try editable(), changing: ["extra": true])
        var transform = try object(ContentTransformValue.identity)
        transform.removeValue(forKey: "a")
        try rejectsObject(ContentTransformValue.self, transform)
        transform["a"] = NSNull()
        try rejectsObject(ContentTransformValue.self, transform)
        var selector = try object(ContentSelector(token: token()))
        var nested = try XCTUnwrap(selector["token"] as? [String: Any])
        var page = try XCTUnwrap(nested["pageID"] as? [String: Any])
        page["path"] = "unauthorized"
        nested["pageID"] = page
        selector["token"] = nested
        try rejectsObject(ContentSelector.self, selector)
    }

    func testPresentationTagsParseCanonicallyAndRejectForeignMalformedTags() throws {
        for kind in PresentationKindValue.allCases {
            let tag = PresentationTagValue(elementID: UUID(), kind: kind)
            XCTAssertEqual(try PresentationTagValue(rawValue: tag.rawValue), tag)
            XCTAssertEqual(try roundTrip(tag), tag)
            XCTAssertTrue(tag.rawValue.hasPrefix("org.ldupdf.presentation/v1/"))
        }
        let tag = PresentationTagValue(elementID: UUID(), kind: .watermark)
        for raw in ["watermark", "other.presentation/v1/watermark/\(tag.elementID.uuidString.lowercased())",
                    tag.rawValue + "/extra", tag.rawValue.replacingOccurrences(of: "/v1/", with: "/v2/"),
                    tag.rawValue.replacingOccurrences(of: "/watermark/", with: "/script/"), tag.rawValue.uppercased(),
                    "org.ldupdf.presentation/v1/watermark/not-a-uuid", " " + tag.rawValue] {
            XCTAssertThrowsError(try PresentationTagValue(rawValue: raw))
        }
        try rejects(tag, changing: ["authority": true])
    }

    func testAppCreatedPresentationBindsTagIdentityKindAndOrderedCurrentPages() throws {
        let spec = self.spec(pages: [second, first])
        let value = try PresentationElement(spec: spec, binding: binding,
            origin: .appCreated(tag: PresentationTagValue(elementID: spec.elementID, kind: spec.kind)))
        XCTAssertEqual(try roundTrip(value), value)
        XCTAssertEqual(value.spec.pageIDs, [second, first])
        XCTAssertNoThrow(try value.validate(in: context))
        XCTAssertTrue(try value.applies(to: first, in: context))
        XCTAssertFalse(try value.applies(to: PageID(rawValue: UUID()), in: context))
        XCTAssertThrowsError(try PresentationElement(spec: spec, binding: binding,
            origin: .appCreated(tag: PresentationTagValue(elementID: UUID(), kind: spec.kind))))
        XCTAssertThrowsError(try PresentationElement(spec: spec, binding: binding,
            origin: .appCreated(tag: PresentationTagValue(elementID: spec.elementID, kind: .header))))
        XCTAssertThrowsError(try value.validate(in: SelectionContext(sessionID: session,
            revisionID: RevisionID(rawValue: UUID()), pages: context.pages)))
        XCTAssertThrowsError(try value.validate(in: SelectionContext(sessionID: SessionID(rawValue: UUID()),
            revisionID: revision, pages: context.pages)))
        XCTAssertThrowsError(try value.validate(in: SelectionContext(sessionID: session, revisionID: revision, pages: [])))
    }

    func testImportedPresentationRequiresExactExplicitRevisionBoundSelections() throws {
        let spec = self.spec(pages: [second, first])
        let selected = [try ContentSelector(token: token(page: second)), try ContentSelector(token: token())]
        let value = try PresentationElement(spec: spec, binding: binding, origin: .imported(selectors: selected))
        XCTAssertNoThrow(try value.validate(in: context))
        XCTAssertEqual(try roundTrip(value), value)
        for selectors in [[], Array(selected.reversed()), [selected[0]], [selected[0], selected[0]]] {
            XCTAssertThrowsError(try PresentationElement(spec: spec, binding: binding, origin: .imported(selectors: selectors)))
        }
        let stale = try ContentSelector(token: token(revision: RevisionID(rawValue: UUID())))
        XCTAssertThrowsError(try PresentationElement(spec: self.spec(pages: [first]), binding: binding,
            origin: .imported(selectors: [stale])))
        let wrongFingerprint = try ContentSelector(token: token(fingerprint: "changed"))
        let changed = try PresentationElement(spec: self.spec(pages: [first]), binding: binding,
            origin: .imported(selectors: [wrongFingerprint]))
        XCTAssertThrowsError(try changed.validate(in: context))
    }

    func testPresentationRangesBatesOverflowAndStrictAdmission() throws {
        for pages in [[], [first, first], Array(repeating: first, count: 1001)] {
            let s = spec(pages: pages)
            XCTAssertThrowsError(try PresentationElement(spec: s, binding: binding,
                origin: .appCreated(tag: PresentationTagValue(elementID: s.elementID, kind: s.kind))))
        }
        let outside = spec(pages: [PageID(rawValue: UUID())])
        let value = try PresentationElement(spec: outside, binding: binding,
            origin: .appCreated(tag: PresentationTagValue(elementID: outside.elementID, kind: outside.kind)))
        XCTAssertThrowsError(try value.validate(in: context))
        let bates = spec(pages: [first, second], kind: .bates, start: .max)
        XCTAssertThrowsError(try PresentationElement(spec: bates, binding: binding,
            origin: .appCreated(tag: PresentationTagValue(elementID: bates.elementID, kind: .bates))))
        let s = spec(pages: [first], kind: .bates, start: 1)
        let valid = try PresentationElement(spec: s, binding: binding,
            origin: .appCreated(tag: PresentationTagValue(elementID: s.elementID, kind: s.kind)))
        try rejects(valid, changing: ["origin": NSNull()])
        try rejects(valid, changing: ["origin": ["appCreated": ["tag": try object(PresentationTagValue(elementID: s.elementID, kind: s.kind))],
            "imported": ["selectors": []]]])
        var wire = try object(valid)
        var nested = try XCTUnwrap(wire["spec"] as? [String: Any])
        nested["position"] = NSNull()
        wire["spec"] = nested
        try rejectsObject(PresentationElement.self, wire)
        nested.removeValue(forKey: "position")
        nested["opacity"] = 0
        wire["spec"] = nested
        try rejectsObject(PresentationElement.self, wire)
    }

    private var context: SelectionContext {
        SelectionContext(sessionID: session, revisionID: revision, pages: [
            PageContentIdentity(pageID: first, contentFingerprint: "current"),
            PageContentIdentity(pageID: second, contentFingerprint: "current")])
    }
    private var binding: OperationSourceBinding { OperationSourceBinding(sessionID: session, revisionID: revision) }
    private var style: TextStyleValue {
        TextStyleValue(fontName: "Example Font", fontSize: 12,
            color: PDFColorValue(red: 0, green: 0, blue: 0, alpha: 1), alignment: .right)
    }
    private func token(page: PageID? = nil, revision: RevisionID? = nil, locator: String = "object:1",
                       fingerprint: String = "current", quads: [PDFQuad]? = nil) -> SelectionToken {
        SelectionToken(sessionID: session, revisionID: revision ?? self.revision, pageID: page ?? first,
            engineObjectLocator: locator, boundingQuads: quads ?? [quad()], contentFingerprint: fingerprint)
    }
    private func quad(x: Double = 0, width: Double = 10) -> PDFQuad {
        PDFQuad(lowerLeft: PDFPoint(x: x, y: 0), lowerRight: PDFPoint(x: x + width, y: 0),
            upperRight: PDFPoint(x: x + width, y: 10), upperLeft: PDFPoint(x: x, y: 10))
    }
    private func text(_ value: String = "text", style: TextStyleValue? = nil) throws -> TextContentDescriptor {
        try TextContentDescriptor(text: value, style: style ?? self.style,
            font: FontSupportValue(referenceID: UUID(), embedding: .embedded, glyphSupport: .supported, substitution: .none))
    }
    private func editable() throws -> ContentEditability { try ContentEditability(editable: true, requiredPermissions: [.edit]) }
    private func element(_ payload: ContentPayload, bounds: PDFQuad? = nil,
                         transform: ContentTransformValue = .identity, editability: ContentEditability? = nil) throws -> ContentElement {
        try ContentElement(selector: ContentSelector(token: token()), kind: payload.kind, bounds: bounds ?? quad(),
            transform: transform, payload: payload, editability: editability ?? editable())
    }
    private func image(occurrenceID: UUID = UUID(), resourceID: UUID = UUID(), width: Int = 64, height: Int = 32,
                       crop: PDFRect = PDFRect(x: 0, y: 0, width: 1, height: 1)) throws -> ImageOccurrenceDescriptor {
        try ImageOccurrenceDescriptor(occurrenceID: occurrenceID, resourceID: resourceID, pixelWidth: width,
            pixelHeight: height, pixelFormat: .rgba8, crop: crop)
    }
    private func spec(pages: [PageID], kind: PresentationKindValue = .watermark, start: Int = 0) -> PresentationSpecValue {
        PresentationSpecValue(elementID: UUID(), kind: kind, pageIDs: pages, value: "SAMPLE", style: style,
            color: nil, opacity: 0.5, position: PDFPoint(x: 10, y: 20), batesPrefix: kind == .bates ? "DOC-" : nil,
            batesSuffix: kind == .bates ? "" : nil, batesStart: kind == .bates ? start : nil, batesPadding: kind == .bates ? 6 : nil)
    }
    private func permissions(canEdit: Bool) -> PermissionSnapshot {
        PermissionSnapshot(encrypted: false, locked: false, authenticatedRole: .none, canCopy: true,
            canEdit: canEdit, canAnnotate: true, canFill: true, canSign: true, canPrint: true)
    }
    private func roundTrip<T: Codable>(_ value: T) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value))
    }
    private func object<T: Encodable>(_ value: T) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
    }
    private func rejects<T: Codable>(_ value: T, changing fields: [String: Any],
                                     file: StaticString = #filePath, line: UInt = #line) throws {
        var wire = try object(value)
        for (key, replacement) in fields { wire[key] = replacement }
        try rejectsObject(T.self, wire, file: file, line: line)
    }
    private func rejectsObject<T: Decodable>(_ type: T.Type, _ object: [String: Any],
                                             file: StaticString = #filePath, line: UInt = #line) throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        XCTAssertThrowsError(try JSONDecoder().decode(type, from: data), file: file, line: line)
    }
}
