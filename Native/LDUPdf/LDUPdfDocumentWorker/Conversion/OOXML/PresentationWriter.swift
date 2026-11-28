import CoreGraphics
import Foundation

extension PresentationSlides {
    static nonisolated func write(_ slides: [PresentationAdapter.Slide], check: () throws -> Void) throws -> Data {
        guard let size = slides.first?.size else { throw PresentationAdapter.Failure.invalidSelection }
        let main = "ppt/presentation.xml"
        let master = "ppt/slideMasters/slideMaster1.xml"
        let layout = "ppt/slideLayouts/slideLayout1.xml"
        let theme = "ppt/theme/theme1.xml"
        var parts: [String: Data] = [
            "_rels/.rels": relationships(link("main", "officeDocument", "ppt/presentation.xml")),
            "ppt/slideMasters/_rels/slideMaster1.xml.rels": relationships(
                link("layout", "slideLayout", "../slideLayouts/slideLayout1.xml") + link("theme", "theme", "../theme/theme1.xml")),
            "ppt/slideLayouts/_rels/slideLayout1.xml.rels": relationships(
                link("master", "slideMaster", "../slideMasters/slideMaster1.xml")),
            master: Data(masterXML.utf8),
            layout: Data(layoutXML.utf8),
            theme: Data(themeXML.utf8)
        ]
        var types = contentOverride(main, "presentationml.presentation.main") + contentOverride(master, "presentationml.slideMaster")
            + contentOverride(layout, "presentationml.slideLayout") + contentOverride(theme, "theme")
        var ids = ""
        var mainLinks = link("master", "slideMaster", "slideMasters/slideMaster1.xml")
        for (index, slide) in slides.enumerated() {
            try check()
            let number = index + 1
            let leaf = "slide\(number).xml"
            let path = "ppt/slides/" + leaf
            ids += "<p:sldId id=\"\(256 + index)\" r:id=\"s\(number)\"/>"
            mainLinks += link("s\(number)", "slide", "slides/" + leaf)
            types += contentOverride(path, "presentationml.slide")
            var slideLinks = link("layout", "slideLayout", "../slideLayouts/slideLayout1.xml")
            var objects = ""
            for (position, object) in slide.objects.enumerated() {
                try check()
                let id = position + 2
                switch object {
                case .shape(let frame, let preset, let color, let opacity, let stroke):
                    guard stroke == nil else { throw PresentationAdapter.Failure.outputFailed }
                    objects += "<p:sp>\(nonVisual(id, name: "Shape"))\(properties(frame, preset: preset, fill: solid(color.hex, opacity: opacity)))</p:sp>"
                case .picture(let frame, let bytes):
                    let media = "s\(number)-image\(id).png"
                    let ref = "image\(id)"
                    parts["ppt/media/" + media] = bytes
                    slideLinks += link(ref, "image", "../media/" + media)
                    objects += """
                    <p:pic><p:nvPicPr><p:cNvPr id="\(id)" name="Picture \(id)"/><p:cNvPicPr/><p:nvPr/></p:nvPicPr><p:blipFill><a:blip r:embed="\(ref)"/><a:stretch><a:fillRect/></a:stretch></p:blipFill>\(properties(frame, fill: ""))</p:pic>
                    """
                case .text(let frame, let label, let size, let color):
                    objects += """
                    <p:sp>\(nonVisual(id, name: "Text", textBox: true))\(properties(frame, fill: "<a:noFill/>"))<p:txBody><a:bodyPr wrap="none" lIns="0" rIns="0" tIns="0" bIns="0"><a:noAutofit/></a:bodyPr><a:lstStyle/><a:p><a:pPr algn="l"/><a:r><a:rPr sz="\(Int((size * 100).rounded()))" b="0" i="0" spc="0" kern="0">\(solid(color.hex))<a:latin typeface="Helvetica"/></a:rPr><a:t>\(escape(label))</a:t></a:r></a:p></p:txBody></p:sp>
                    """
                }
            }
            let slideXML = """
            <p:sld \(namespaces)><p:cSld><p:bg><p:bgPr>\(solid("FFFFFF"))<a:effectLst/></p:bgPr></p:bg><p:spTree>\(group)\(objects)</p:spTree></p:cSld>\(colorOverrideXML)</p:sld>
            """
            parts[path] = Data(slideXML.utf8)
            parts["ppt/slides/_rels/\(leaf).rels"] = relationships(slideLinks)
        }
        let mainXML = """
        <p:presentation \(namespaces)><p:sldMasterIdLst><p:sldMasterId id="2147483648" r:id="master"/></p:sldMasterIdLst><p:sldIdLst>\(ids)</p:sldIdLst><p:sldSz cx="\(emu(size.width))" cy="\(emu(size.height))"/><p:notesSz cx="6858000" cy="9144000"/></p:presentation>
        """
        parts[main] = Data(mainXML.utf8)
        parts["ppt/_rels/presentation.xml.rels"] = relationships(mainLinks)
        let manifest = """
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="png" ContentType="image/png"/>\(types)</Types>
        """
        parts["[Content_Types].xml"] = Data(manifest.utf8)
        return try ConversionOOXMLPackage.write(parts, safePoint: check)
    }

    private static nonisolated var group: String {
        """
        <p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/>
        """
    }

    private static nonisolated var colorOverrideXML: String {
        "<p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr>"
    }

    private static nonisolated var masterXML: String {
        let mapping = colorMap.sorted { $0.key < $1.key }.map { "\($0.key)=\"\($0.value)\"" }.joined(separator: " ")
        return """
        <p:sldMaster \(namespaces)><p:cSld><p:spTree>\(group)</p:spTree></p:cSld><p:clrMap \(mapping)/><p:sldLayoutIdLst><p:sldLayoutId id="2147483649" r:id="layout"/></p:sldLayoutIdLst><p:txStyles><p:titleStyle/><p:bodyStyle/><p:otherStyle/></p:txStyles></p:sldMaster>
        """
    }

    private static nonisolated var layoutXML: String {
        """
        <p:sldLayout \(namespaces) type="blank" preserve="1"><p:cSld name="Blank"><p:spTree>\(group)</p:spTree></p:cSld>\(colorOverrideXML)</p:sldLayout>
        """
    }

    private static nonisolated var themeXML: String {
        let palette = [
            ("dk1", "000000"), ("lt1", "FFFFFF"), ("dk2", "222222"), ("lt2", "EEEEEE"),
            ("accent1", "4472C4"), ("accent2", "ED7D31"), ("accent3", "A5A5A5"), ("accent4", "FFC000"),
            ("accent5", "5B9BD5"), ("accent6", "70AD47"), ("hlink", "0563C1"), ("folHlink", "954F72")
        ].map { "<a:\($0.0)><a:srgbClr val=\"\($0.1)\"/></a:\($0.0)>" }.joined()
        let font = "<a:latin typeface=\"Helvetica\"/><a:ea typeface=\"\"/><a:cs typeface=\"\"/>"
        let paint = "<a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill>"
        let fills = String(repeating: paint, count: 3)
        let lines = String(repeating: "<a:ln w=\"12700\">\(paint)<a:prstDash val=\"solid\"/></a:ln>", count: 3)
        let effects = String(repeating: "<a:effectStyle><a:effectLst/></a:effectStyle>", count: 3)
        return """
        <a:theme xmlns:a="\(a)" name="Explicit presentation"><a:themeElements><a:clrScheme name="Local">\(palette)</a:clrScheme><a:fontScheme name="Helvetica"><a:majorFont>\(font)</a:majorFont><a:minorFont>\(font)</a:minorFont></a:fontScheme><a:fmtScheme name="Local"><a:fillStyleLst>\(fills)</a:fillStyleLst><a:lnStyleLst>\(lines)</a:lnStyleLst><a:effectStyleLst>\(effects)</a:effectStyleLst><a:bgFillStyleLst>\(fills)</a:bgFillStyleLst></a:fmtScheme></a:themeElements></a:theme>
        """
    }

    private static nonisolated func nonVisual(_ id: Int, name: String, textBox: Bool = false) -> String {
        "<p:nvSpPr><p:cNvPr id=\"\(id)\" name=\"\(name) \(id)\"/><p:cNvSpPr\(textBox ? " txBox=\"1\"" : "")/><p:nvPr/></p:nvSpPr>"
    }

    private static nonisolated func properties(_ frame: CGRect, preset: String = "rect", fill: String) -> String {
        """
        <p:spPr><a:xfrm><a:off x="\(emu(frame.minX))" y="\(emu(frame.minY))"/><a:ext cx="\(emu(frame.maxX) - emu(frame.minX))" cy="\(emu(frame.maxY) - emu(frame.minY))"/></a:xfrm><a:prstGeom prst="\(preset)"><a:avLst/></a:prstGeom>\(fill)<a:ln><a:noFill/></a:ln></p:spPr>
        """
    }

    private static nonisolated func emu(_ points: CGFloat) -> Int { Int((points * 12_700).rounded()) }

    private static nonisolated func solid(_ hex: String, opacity: Int = 100_000) -> String {
        if opacity != 100_000 {
            return "<a:solidFill><a:srgbClr val=\"\(hex)\"><a:alpha val=\"\(opacity)\"/></a:srgbClr></a:solidFill>"
        }
        return "<a:solidFill><a:srgbClr val=\"\(hex)\"/></a:solidFill>"
    }

    private static nonisolated func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static nonisolated func contentOverride(_ path: String, _ type: String) -> String {
        "<Override PartName=\"/\(path)\" ContentType=\"application/vnd.openxmlformats-officedocument.\(type)+xml\"/>"
    }

    private static nonisolated func link(_ id: String, _ kind: String, _ target: String) -> String {
        "<Relationship Id=\"\(id)\" Type=\"\(r)/\(kind)\" Target=\"\(target)\"/>"
    }

    private static nonisolated func relationships(_ links: String) -> Data {
        Data("<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\(links)</Relationships>".utf8)
    }
}
