import Foundation

/// Test-owned classic-xref inputs and literal reference pages. No SDK writer,
/// production transform, mapper, file authority or success receipt lives here.
nonisolated enum T048SyntheticPDF {
    struct Page: Sendable {
        let label: String
        let media: [Int]
        let crop: [Int]
        let rotation: Int
        let markerWidth: Int

        func changed(media: [Int]? = nil, crop: [Int]? = nil, rotation: Int? = nil) -> Self {
            Self(label: label, media: media ?? self.media, crop: crop ?? self.crop,
                 rotation: rotation ?? self.rotation, markerWidth: markerWidth)
        }
    }
    static let a1 = Page(label: "T048 A1", media: [0, 0, 300, 400], crop: [0, 0, 300, 400], rotation: 0, markerWidth: 11)
    static let a2 = Page(label: "T048 A2", media: [0, 0, 320, 420], crop: [10, 20, 300, 390], rotation: 90, markerWidth: 22)
    static let a3 = Page(label: "T048 A3", media: [0, 0, 360, 460], crop: [15, 25, 340, 430], rotation: 180, markerWidth: 33)
    static let a4 = Page(label: "T048 A4", media: [0, 0, 400, 500], crop: [20, 30, 370, 460], rotation: 270, markerWidth: 44)
    static let b1 = Page(label: "T048 B1", media: [0, 0, 340, 440], crop: [0, 0, 340, 440], rotation: 0, markerWidth: 55)
    static let b2 = Page(label: "T048 B2", media: [0, 0, 380, 480], crop: [12, 18, 360, 450], rotation: 90, markerWidth: 66)
    static let a = [a1, a2, a3, a4], b = [b1, b2]

    /// Rich input is deliberately only the four-page A recipe. Its local Fit
    /// outline/Link point to A2; a registered Widget and saved-AP note live on A2.
    /// Optional registered signature establishes presence, not cryptographic validity.
    static func pdf(_ pages: [Page], rich: Bool = false, signed: Bool = false) -> Data {
        precondition(!rich || pages.count == 4)
        precondition(!signed || (pages.count == 4 && !rich))
        let extra = 4 + pages.count * 2
        let kids = pages.indices.map { "\(4 + 2 * $0) 0 R" }.joined(separator: " ")
        var catalog = "<< /Type /Catalog /Pages 2 0 R"
        if rich { catalog += " /Outlines \(extra) 0 R /AcroForm << /Fields [\(extra + 4) 0 R] /DR << /Font << /F1 3 0 R >> >> /DA (/F1 12 Tf 0 g) >>" }
        if signed { catalog += " /AcroForm << /Fields [\(extra + 1) 0 R] >>" }
        catalog += " >>"
        var objects = [catalog, "<< /Type /Pages /Count \(pages.count) /Kids [\(kids)] >>",
                       "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"]
        for (index, page) in pages.enumerated() {
            let media = page.media.map(String.init).joined(separator: " ")
            let crop = page.crop.map(String.init).joined(separator: " ")
            let annots: String
            if rich && index == 0 { annots = " /Annots [\(extra + 2) 0 R]" }
            else if rich && index == 1 { annots = " /Annots [\(extra + 3) 0 R \(extra + 4) 0 R]" }
            else if signed && index == 1 { annots = " /Annots [\(extra + 1) 0 R]" }
            else { annots = "" }
            objects.append("<< /Type /Page /Parent 2 0 R /MediaBox [\(media)] /CropBox [\(crop)] /Rotate \(page.rotation) /Resources << /Font << /F1 3 0 R >> >> /Contents \(5 + 2 * index) 0 R\(annots) >>")
            let content = "BT /F1 14 Tf 40 190 Td (\(page.label)) Tj ET\nq 0 0 0 rg 50 60 \(page.markerWidth) 17 re f Q\n"
            objects.append(stream(content))
        }
        if rich {
            objects += [
                "<< /Type /Outlines /First \(extra + 1) 0 R /Last \(extra + 1) 0 R /Count 1 >>",
                "<< /Title (T048 A2 OUTLINE) /Parent \(extra) 0 R /Dest [6 0 R /Fit] >>",
                "<< /Type /Annot /Subtype /Link /P 4 0 R /Rect [40 140 150 160] /Border [0 0 0] /Dest [6 0 R /Fit] >>",
                "<< /Type /Annot /Subtype /Text /P 6 0 R /NM (T048-NOTE) /Contents (T048 retained note) /Rect [40 240 60 260] /AP << /N \(extra + 5) 0 R >> >>",
                "<< /Type /Annot /Subtype /Widget /FT /Tx /T (T048.field) /V (kept) /DA (/F1 12 Tf 0 g) /P 6 0 R /Rect [40 270 130 290] /AP << /N \(extra + 6) 0 R >> >>",
                stream("q 1 1 0 rg 0 0 20 20 re f Q\n", form: "/BBox [0 0 20 20] /Resources << >>"),
                stream("BT /F1 12 Tf 2 4 Td (kept) Tj ET\n", form: "/BBox [0 0 90 20] /Resources << /Font << /F1 3 0 R >> >>")
            ]
        }
        if signed {
            objects.append("<< /Type /Sig /Filter /Adobe.PPKLite /SubFilter /adbe.pkcs7.detached /ByteRange [0 1 2 1] /Contents <3000> >>")
            objects.append("<< /Type /Annot /Subtype /Widget /FT /Sig /T (T048.signature) /V \(extra) 0 R /P 6 0 R /Rect [40 300 140 320] >>")
        }
        var bytes = Data("%PDF-1.7\n".utf8), offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(bytes.count)
            bytes.append(Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8))
        }
        let xref = bytes.count
        bytes.append(Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8))
        for offset in offsets { bytes.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        bytes.append(Data("trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return bytes
    }
    private static func stream(_ text: String, form: String? = nil) -> String {
        let prefix = form.map { "/Type /XObject /Subtype /Form \($0) " } ?? ""
        return "<< \(prefix)/Length \(text.utf8.count) >>\nstream\n\(text)endstream"
    }
}
