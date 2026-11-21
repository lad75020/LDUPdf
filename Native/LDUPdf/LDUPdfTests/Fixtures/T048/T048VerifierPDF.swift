import Foundation

/// Independent classic-xref calibration recipe. Synthetic values only. This
/// writer is TEST-ONLY and is never part of the production page mechanism.
nonisolated enum T048VerifierPDF {
    static func pdf(_ pages: [T048SyntheticPDF.Page], info: String? = nil, ids: String? = nil,
                    cloneFont: Bool = false, compressed: Bool = false) -> Data {
        let font = "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"
        let kids = pages.indices.map { "\(4 + $0 * 2) 0 R" }.joined(separator: " ")
        var objects = [Data("<< /Type /Catalog /Pages 2 0 R >>".utf8),
            Data("<< /Type /Pages /Kids [\(kids)] /Count \(pages.count) >>".utf8), Data(font.utf8)]
        let cloned = 4 + pages.count * 2
        let raw = Data("q 0 0 1 rg 1 2 3 4 re f Q\n".utf8)
        let flate = Data([120, 156, 43, 84, 48, 0, 66, 67, 133, 162, 116, 32, 97, 164, 96, 172, 96, 162, 80, 148, 170, 144, 166, 16, 200, 5, 0, 75, 145, 5, 158])
        for (i, page) in pages.enumerated() {
            let media = page.media.map(String.init).joined(separator: " "), crop = page.crop.map(String.init).joined(separator: " ")
            let f = cloneFont && i == 1 ? cloned : 3
            objects.append(Data("<< /Type /Page /Parent 2 0 R /MediaBox [\(media)] /CropBox [\(crop)] /Rotate \(page.rotation) /Resources << /Font << /F1 \(f) 0 R >> >> /Contents \(5 + 2 * i) 0 R >>".utf8))
            let bytes = compressed ? flate : raw
            var stream = Data("<< /Length \(bytes.count)\(compressed ? " /Filter /FlateDecode" : "") >>\nstream\n".utf8)
            stream.append(bytes); stream.append(Data("\nendstream".utf8)); objects.append(stream)
        }
        if cloneFont { objects.append(Data(font.utf8)) }
        let infoNumber = objects.count + 1
        if let info { objects.append(Data(info.utf8)) }
        var data = Data("%PDF-1.7\n".utf8), offsets: [Int] = []
        for (i, object) in objects.enumerated() {
            offsets.append(data.count); data.append(Data("\(i + 1) 0 obj\n".utf8)); data.append(object); data.append(Data("\nendobj\n".utf8))
        }
        let xref = data.count
        data.append(Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8))
        for offset in offsets { data.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        let metadata = info == nil ? "" : " /Info \(infoNumber) 0 R"
        data.append(Data("trailer\n<< /Size \(objects.count + 1) /Root 1 0 R\(metadata)\(ids.map { " /ID " + $0 } ?? "") >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return data
    }
}
