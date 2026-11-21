import Foundation
@testable import LDUPdf

/// Genuine command9 public Line capture, not a headed Arrow or cumulative edit.
/// Raw bcc3ab01ab08680fa190d8016a937d399ea70262e89ae1a9011ff3a747a539b9 (9330).
/// Same-group original 405a3adab428e5e5810a7ec105cb7a47148ce35b830d9103a85e0bbc098a92e7 (3116).
nonisolated enum SharedStartLine21Fixture {
    static let identity = "4DECEEBF-66C1-4CFC-8914-3FCBFFA37BFC"
    static var program: Data { Data("q Q q 0 0 104 44 re W n 2 w 1 J 1 j /CS1 CS 1 0 0 SC q 1 0 0 1 -38 -38 cm\n40 40 m 140 80 l S Q Q".utf8) }
    static func token(_ raw: Data, _ index: Int) throws -> Data {
        try TextBoxSquareProfileFixture.token(raw,index)
    }
    static func slot(_ raw: Data, _ index: Int, _ value: Data) throws -> Data {
        try TextBoxSquareProfileFixture.slot(raw,index,token:value)
    }
    static func ascii(_ value: String) throws -> Data { try CircleProfileFixture.ascii(value) }
    /// Test-owned inert physical table builder, no private class decoding.
    static func rebuilding(_ raw: Data, _ edit: (inout [Data]) throws -> Void) throws -> Data {
        var tokens=try (0..<130).map {try token(raw,$0)}
        try edit(&tokens)
        var result=Data("bplist00".utf8),offsets=[Int]()
        for value in tokens {offsets.append(result.count);result.append(value)}
        let table=result.count
        for offset in offsets {result.append(UInt8(offset>>8));result.append(UInt8(truncatingIfNeeded:offset))}
        var trailer=Data(repeating:0,count:32);trailer[6]=2;trailer[7]=1
        for (value,at) in [(tokens.count,8),(table,24)] {
            for i in 0..<8 {trailer[at+i]=UInt8(truncatingIfNeeded:value >> ((7-i)*8))}
        }
        result.append(trailer)
        return try Native40GateFixture.replacingArchive(raw,with:result)
    }
    static func rootKey(_ raw: Data, _ key: String, valueSlot: UInt8) throws -> Data {
        try rebuilding(raw) {tokens in
            let r=tokens[12]
            guard r.count==59,r[2]==28 else {throw OperationError(code:.verificationFailed)}
            tokens[12]=Data([0xdf,0x10,29])+r.subdata(in:3..<31)+Data([130])+r.subdata(in:31..<59)+Data([valueSlot])
            tokens.append(try ascii(key))
        }
    }
    /// Equal numerical pixels cannot substitute a measured semantic alias.
    /// Row21 is a REAL64 clone of row8; slot77 is now UID21 and start Y uses it.
    /// Every semantic row is reachable, so this specifically challenges the
    /// legacy22 fallback, rather than relying on a dangling semantic object.
    static func splitSemanticStart(_ raw: Data) throws -> Data {
        try rebuilding(raw) {tokens in
            tokens[10][2]=22;tokens[10].append(130)
            tokens[75]=Data([0xa2,76,77]);tokens[77]=Data([0x80,21])
            tokens.append(tokens[81])
        }
    }
    /// Same semantic UID8, different physical UID token: values alone agree.
    static func splitPhysicalStart(_ raw: Data) throws -> Data {
        try slot(raw,75,Data([0xa2,76,77]))
    }
    static func physicalFault(_ raw: Data, _ mode: String) throws -> Data {
        if mode=="extra-slot" || mode=="over-budget" || mode=="missing-slot" {
            return try rebuilding(raw) {tokens in
                if mode=="missing-slot" {tokens.removeLast()}
                else {tokens.append(contentsOf:Array(repeating:Data([8]),count:mode=="over-budget" ? 2:1))}
            }
        }
        var bytes=try Native40GateFixture.archive(raw)
        let table=bytes[(bytes.count-8)...].reduce(0){($0<<8)|Int($1)}
        switch mode {
        case "header":bytes[0]=0
        case "offset-width":bytes[bytes.count-26]=1
        case "ref-width":bytes[bytes.count-25]=2
        case "root":bytes[bytes.count-9]=1
        case "overlap":bytes[table+2]=bytes[table];bytes[table+3]=bytes[table+1]
        case "gap":bytes[table+1]=9
        case "extent":bytes[636]=8
        case "physical-cycle":bytes[16]=0
        case "declared-table":bytes[bytes.count-1] ^= 1
        default:throw OperationError(code:.verificationFailed)
        }
        return try Native40GateFixture.replacingArchive(raw,with:bytes)
    }
    /// Same measured dictionaries/resources/encoded extents; these controls
    /// target full payload/program pins rather than an unfiltered AP gate.
    static func replacingPayload(_ raw:Data,icc:Bool,encoded:Data)throws->Data {
        try ReviewFixture.mutate(raw){s,objects,_ in
            func k(_ text:String)->Data {Data(text.utf8)}
            let p=try s.pageReferences(),items=try s.annotations(page:p[1]),a=try s.dictionary(items[5]),ap=try s.dictionary(a[k("AP")]!)
            guard case .reference(let normal)?=ap[k("N")],case .stream(let form,_)=try s.object(normal) else {throw OperationError(code:.verificationFailed)}
            if icc {
                let resources=try s.dictionary(form[k("Resources")]!),spaces=try s.dictionary(resources[k("ColorSpace")]!),cs=try s.array(spaces[k("CS1")]!)
                guard case .reference(let ref)=cs[1],case .stream(let profile,_)=try s.object(ref),encoded.count==2612 else {throw OperationError(code:.verificationFailed)}
                objects[ref] = .stream(profile,encoded)
            } else {
                guard encoded.count==84 else {throw OperationError(code:.verificationFailed)}
                objects[normal] = .stream(form,encoded)
            }
        }
    }
    static var literalProgramFaults: [(String,Data)] { [
        ("wrong-width",Data(base64Encoded:"eAEtyjEKgDAQBdE+p5gLiPtxi/Tp7MIWHkBsxAix8fqiWAy8Ynqq9GQYMseda2PhZOJGzIidsYQogXi/KPSfYpjy19qSG2405EY2DoJKfQDOJhPk")!),
        ("blue",Data(base64Encoded:"eAEtyjEKgDAQBdE+p5gLiPt1i/Tp7MIWHkBsxAix8foiWEzxYHqqdAxLMsede2flYuJBLIiDsYQo8V2IKHT0Y5gzX1tLbrjRkBvZOAkq9QXOMhPj")!),
        ("shifted-shaft",Data(base64Encoded:"eAEtyjEKgDAMQNG9p/gXEBON0L2bW8ngAcRFrBAXry8Uhw9v+JFqCgRBxTDjOdi4mXhRVpSTsbhSHO2fF+KnMsy5t7e0CCY01IQsXDiV+gHNyBPk")!)
    ] }
    static var sameExtentICCLoss: Data { Data(base64Encoded: """
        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
        mJUxl2O1YkWxrXHEuKi4urixeT7zdswbineIz43vnW86f8n8iwu0FqQtOLFQeSFv4ZEEfEJ0woGED7xQXg1vbFHAospFo3wufyf/
        qcBDUCwYEboJi4TDiW6JRYmPk9yStieNJLsnlyQ/E3FF5aIXKf4pVSlvUkNT96V+TotOa0onpSekHxOriVPFHRm6GUsyeiSWklxJ
        /2KXxTsWj0qDpHWZSOb8zFYZUyaRdcnN5BvkA1mzsiqy3mZHZR9ZorpEvKRrqcXSzUuHl/ku+345bjl/efsK/RVrVwys9FxZvQpZ
        tWhV+2rD1Tmrh9b4rdm/lrI2de0v62zXFa17tT56fVuOTs6anMENfhsacpVypbl9G103Vm3CbRJt6t48fXPZ5k95grxL+bb5Jfkf
        CvgFl76z+670u89bErd0FzoW7t5K2Cre2rvNfdv+ItWiZUWD20O2Nxezi/OKX+1YuONiyYySqp2UnfKd/aXBpa1lRmVbyz6UJ5ff
        rPCqaKrUrtxc+WaXYNe13R67G6t0qvKr3u8R7blV7VfdXGNSU7KXsDdr76PaqNrO7znf19dp1eXXfdwn3te/P2J/R71Tff0B7QOF
        DWiDvGHkYPzBqz94/9DaaNVY3cRqyj8Eh+SHnvyY8GPv4aDD7Uc4Rxp/Mv6p8ijjaF4z0ry0ebQluaW/Nba151jgsfY217ajP1v/
        vO+4/vGKE+onCk9STuac/Hxq2amx05LTz84knRlsX9h+92zM2Rsd4R3d54LOXTjve/5sp2fnqQtuF45fdLl47BLnUstlx8vNXQ5d
        R39x+OVot2N38xWnK61Xna+29czsOXnN/dqZ697Xz98IuHH55uybPb1ze2/1xff13xLcenw77faLO1l3xu+uuYe/l3df5X7JA+0H
        Nb+a/9rU79h/YsB7oOvhnId3B/mDT3/L/O3DUM4j+qOSYb3h+sf2j4+P+I5cfTLvydBTydPxZ7m/q/5e+dzs+U9/ePzRNRozOvRC
        +uLznwUvNV/uezXjVftY2NiD1+mvx9/kvdV8u/8d513n++j3w+PZH4gfSj+af2z7FPTp3uf0z5//A+tU8/o=
        """,options:.ignoreUnknownCharacters)! }
    static var source: Data { Data(base64Encoded: """
        JVBERi0xLjQKMSAwIG9iago8PCAvVHlwZSAvQ2F0YWxvZyAvUGFnZXMgMiAwIFIgPj4KZW5kb2JqCjIgMCBvYmoKPDwgL1R5cGUg
        L1BhZ2VzIC9Db3VudCAyIC9LaWRzIFszIDAgUiA0IDAgUl0gPj4KZW5kb2JqCjMgMCBvYmoKPDwgL1R5cGUgL1BhZ2UgL1BhcmVu
        dCAyIDAgUiAvTWVkaWFCb3ggWzAgMCAzMDAgNDAwXSAvUmVzb3VyY2VzIDw8IC9Gb250IDw8IC9GMSA1IDAgUiA+PiA+PiAvQ29u
        dGVudHMgNiAwIFIgPj4KZW5kb2JqCjQgMCBvYmoKPDwgL1R5cGUgL1BhZ2UgL1BhcmVudCAyIDAgUiAvTWVkaWFCb3ggWzAgMCAz
        MDAgNDAwXSAvQ3JvcEJveCBbMTAgMjAgMjkwIDM4MF0gL1JvdGF0ZSA5MCAvUmVzb3VyY2VzIDw8IC9Gb250IDw8IC9GMSA1IDAg
        UiA+PiA+PiAvQ29udGVudHMgNyAwIFIgL0Fubm90cyBbOCAwIFIgOSAwIFIgMTAgMCBSIDExIDAgUiAxNiAwIFJdID4+CmVuZG9i
        ago1IDAgb2JqCjw8IC9UeXBlIC9Gb250IC9TdWJ0eXBlIC9UeXBlMSAvQmFzZUZvbnQgL0hlbHZldGljYSA+PgplbmRvYmoKNiAw
        IG9iago8PCAvTGVuZ3RoIDUxICA+PgpzdHJlYW0KQlQgL0YxIDE0IFRmIDMwIDMzMCBUZCAoVDAzOSB1bnRvdWNoZWQgcGFnZSkg
        VGogRVQKZW5kc3RyZWFtCmVuZG9iago3IDAgb2JqCjw8IC9MZW5ndGggNzUgID4+CnN0cmVhbQpCVCAvRjEgMTQgVGYgNDAgMTkw
        IFRkIChUMDM5IGFuY2hvciB0ZXh0KSBUaiBFVAowIDAgMCByZyAyMjAgNjAgMjAgMjAgcmUgZgplbmRzdHJlYW0KZW5kb2JqCjgg
        MCBvYmoKPDwgL1R5cGUgL0Fubm90IC9TdWJ0eXBlIC9IaWdobGlnaHQgL1AgNCAwIFIgL05NIChtYXJrdXApIC9SZWN0IFs0MCAx
        ODAgMTQwIDIwMF0gL1F1YWRQb2ludHMgWzQwIDIwMCAxNDAgMjAwIDQwIDE4MCAxNDAgMTgwXSAvQyBbMSAxIDBdIC9Db250ZW50
        cyAocmV0YWluZWQgaGlnaGxpZ2h0KSAvVCAoU3ludGhldGljIHJldmlld2VyKSAvTSAoRDoyMDI2MTExNTA5MDAwMFopIC9DcmVh
        dGlvbkRhdGUgKEQ6MjAyNjExMTUwODAwMDBaKSAvRiA0IC9BUCA8PCAvTiAxMiAwIFIgPj4gPj4KZW5kb2JqCjkgMCBvYmoKPDwg
        L1R5cGUgL0Fubm90IC9TdWJ0eXBlIC9JbmsgL1AgNCAwIFIgL05NIChpbmspIC9SZWN0IFs0MCAxMDAgMTQwIDE0MF0gL0lua0xp
        c3QgW1s0MCAxMDAgODAgMTIwIDE0MCAxMDBdIFs0MCAxMjAgMTQwIDE0MF1dIC9DIFswIDAgMV0gL0JTIDw8IC9XIDIgL1MgL1Mg
        Pj4gL1QgKFN5bnRoZXRpYyByZXZpZXdlcikgL00gKEQ6MjAyNjExMTUwOTAwMDBaKSAvQ3JlYXRpb25EYXRlIChEOjIwMjYxMTE1
        MDgwMDAwWikgL0YgNCAvQVAgPDwgL04gMTMgMCBSID4+ID4+CmVuZG9iagoxMCAwIG9iago8PCAvVHlwZSAvQW5ub3QgL1N1YnR5
        cGUgL1RleHQgL1AgNCAwIFIgL05NICh0aHJlYWQtcm9vdCkgL1JlY3QgWzE2MCAyNDAgMTgwIDI2MF0gL0NvbnRlbnRzIChyZXRh
        aW5lZCByb290KSAvVCAoU3ludGhldGljIHJldmlld2VyKSAvTSAoRDoyMDI2MTExNTA5MDAwMFopIC9DcmVhdGlvbkRhdGUgKEQ6
        MjAyNjExMTUwODAwMDBaKSAvRiA0IC9BUCA8PCAvTiAxNCAwIFIgPj4gPj4KZW5kb2JqCjExIDAgb2JqCjw8IC9UeXBlIC9Bbm5v
        dCAvU3VidHlwZSAvVGV4dCAvUCA0IDAgUiAvTk0gKHRocmVhZC1yZXBseSkgL1JlY3QgWzE5MCAyNDAgMjEwIDI2MF0gL0lSVCAx
        MCAwIFIgL1JUIC9SIC9Db250ZW50cyAocmV0YWluZWQgcmVwbHkpIC9UIChTeW50aGV0aWMgcmV2aWV3ZXIpIC9NIChEOjIwMjYx
        MTE1MDkwMDAwWikgL0NyZWF0aW9uRGF0ZSAoRDoyMDI2MTExNTA4MDAwMFopIC9GIDQgL0FQIDw8IC9OIDE1IDAgUiA+PiA+Pgpl
        bmRvYmoKMTIgMCBvYmoKPDwgL0xlbmd0aCAyOSAvVHlwZSAvWE9iamVjdCAvU3VidHlwZSAvRm9ybSAvRm9ybVR5cGUgMSAvQkJv
        eCBbMCAwIDEwMCAyMF0gL01hdHJpeCBbMSAwIDAgMSAwIDBdIC9SZXNvdXJjZXMgPDwgPj4gPj4Kc3RyZWFtCnEKMSAxIDAgcmcK
        MCAwIDEwMCAyMCByZSBmClEKZW5kc3RyZWFtCmVuZG9iagoxMyAwIG9iago8PCAvTGVuZ3RoIDU5IC9UeXBlIC9YT2JqZWN0IC9T
        dWJ0eXBlIC9Gb3JtIC9Gb3JtVHlwZSAxIC9CQm94IFswIDAgMTAwIDQwXSAvTWF0cml4IFsxIDAgMCAxIDAgMF0gL1Jlc291cmNl
        cyA8PCA+PiA+PgpzdHJlYW0KcQowIDAgMSBSRwoyIHcKMCAwIG0gNDAgMjAgbCAxMDAgMCBsIFMKMCAyMCBtIDEwMCA0MCBsIFMK
        UQplbmRzdHJlYW0KZW5kb2JqCjE0IDAgb2JqCjw8IC9MZW5ndGggMjggL1R5cGUgL1hPYmplY3QgL1N1YnR5cGUgL0Zvcm0gL0Zv
        cm1UeXBlIDEgL0JCb3ggWzAgMCAyMCAyMF0gL01hdHJpeCBbMSAwIDAgMSAwIDBdIC9SZXNvdXJjZXMgPDwgPj4gPj4Kc3RyZWFt
        CnEKMCAxIDEgcmcKMCAwIDIwIDIwIHJlIGYKUQplbmRzdHJlYW0KZW5kb2JqCjE1IDAgb2JqCjw8IC9MZW5ndGggMjggL1R5cGUg
        L1hPYmplY3QgL1N1YnR5cGUgL0Zvcm0gL0Zvcm1UeXBlIDEgL0JCb3ggWzAgMCAyMCAyMF0gL01hdHJpeCBbMSAwIDAgMSAwIDBd
        IC9SZXNvdXJjZXMgPDwgPj4gPj4Kc3RyZWFtCnEKMCAxIDEgcmcKMCAwIDIwIDIwIHJlIGYKUQplbmRzdHJlYW0KZW5kb2JqCjE2
        IDAgb2JqCjw8IC9UeXBlIC9Bbm5vdCAvU3VidHlwZSAvVDAzOVVua25vd24gL1AgNCAwIFIgL05NIChpbXBvcnRlZCkgL1JlY3Qg
        WzIyMCAyODAgMjQwIDMwMF0gL0YgMSAvQ29udGVudHMgKHVuc3VwcG9ydGVkIGNhbmFyeSkgL1QgKEltcG9ydGVkIGF1dGhvcikg
        Pj4KZW5kb2JqCnhyZWYKMCAxNwowMDAwMDAwMDAwIDY1NTM1IGYgCjAwMDAwMDAwMDkgMDAwMDAgbiAKMDAwMDAwMDA1OCAwMDAw
        MCBuIAowMDAwMDAwMTIxIDAwMDAwIG4gCjAwMDAwMDAyNDcgMDAwMDAgbiAKMDAwMDAwMDQ1MiAwMDAwMCBuIAowMDAwMDAwNTIy
        IDAwMDAwIG4gCjAwMDAwMDA2MjMgMDAwMDAgbiAKMDAwMDAwMDc0OCAwMDAwMCBuIAowMDAwMDAxMDM5IDAwMDAwIG4gCjAwMDAw
        MDEzMTkgMDAwMDAgbiAKMDAwMDAwMTU1MiAwMDAwMCBuIAowMDAwMDAxODA2IDAwMDAwIG4gCjAwMDAwMDE5ODUgMDAwMDAgbiAK
        MDAwMDAwMjE5NCAwMDAwMCBuIAowMDAwMDAyMzcxIDAwMDAwIG4gCjAwMDAwMDI1NDggMDAwMDAgbiAKdHJhaWxlcgo8PCAvU2l6
        ZSAxNyAvUm9vdCAxIDAgUiA+PgpzdGFydHhyZWYKMjcxMAolJUVPRgo=
        """, options: .ignoreUnknownCharacters)! }
    static var raw: Data { Data(base64Encoded: """
        JVBERi0xLjQKJcTl8uXrp/Og0MTGCjEgMCBvYmoKPDwgL1BhZ2VzIDIgMCBSIC9UeXBlIC9DYXRhbG9nID4+CmVuZG9iagoyIDAg
        b2JqCjw8IC9LaWRzIFsgMyAwIFIgNCAwIFIgXSAvQ291bnQgMiAvVHlwZSAvUGFnZXMgPj4KZW5kb2JqCjMgMCBvYmoKPDwgL0Nv
        bnRlbnRzIDUgMCBSIC9SZXNvdXJjZXMgPDwgL0ZvbnQgPDwgL0YxIDYgMCBSID4+ID4+IC9NZWRpYUJveCBbIDAgMAozMDAgNDAw
        IF0gL1BhcmVudCAyIDAgUiAvVHlwZSAvUGFnZSA+PgplbmRvYmoKNCAwIG9iago8PCAvQ29udGVudHMgNyAwIFIgL1Jlc291cmNl
        cyA8PCAvRm9udCA8PCAvRjEgNiAwIFIgPj4gPj4gL1JvdGF0ZSA5MCAvTWVkaWFCb3gKWyAwIDAgMzAwIDQwMCBdIC9Bbm5vdHMg
        WyA4IDAgUiA5IDAgUiAxMCAwIFIgMTEgMCBSIDEyIDAgUiAxMyAwIFIgXSAvQ3JvcEJveApbIDEwIDIwIDI5MCAzODAgXSAvUGFy
        ZW50IDIgMCBSIC9UeXBlIC9QYWdlID4+CmVuZG9iago2IDAgb2JqCjw8IC9CYXNlRm9udCAvSGVsdmV0aWNhIC9TdWJ0eXBlIC9U
        eXBlMSAvVHlwZSAvRm9udCA+PgplbmRvYmoKNSAwIG9iago8PCAvTGVuZ3RoIDUxID4+IApzdHJlYW0KQlQgL0YxIDE0IFRmIDMw
        IDMzMCBUZCAoVDAzOSB1bnRvdWNoZWQgcGFnZSkgVGogRVQKCmVuZHN0cmVhbQplbmRvYmoKNyAwIG9iago8PCAvTGVuZ3RoIDc1
        ID4+IApzdHJlYW0KQlQgL0YxIDE0IFRmIDQwIDE5MCBUZCAoVDAzOSBhbmNob3IgdGV4dCkgVGogRVQKMCAwIDAgcmcgMjIwIDYw
        IDIwIDIwIHJlIGYKCmVuZHN0cmVhbQplbmRvYmoKOCAwIG9iago8PCAvQVAgPDwgL04gMTQgMCBSID4+IC9GIDQgL0NyZWF0aW9u
        RGF0ZSAoRDoyMDI2MTExNTA4MDAwMFopIC9NIChEOjIwMjYxMTE1MDkwMDAwWikKL0NvbnRlbnRzIChyZXRhaW5lZCBoaWdobGln
        aHQpIC9DIFsgMSAxIDAgXSAvUXVhZFBvaW50cyBbIDQwIDIwMCAxNDAgMjAwIDQwCjE4MCAxNDAgMTgwIF0gL1QgKFN5bnRoZXRp
        YyByZXZpZXdlcikgL1AgNCAwIFIgL1JlY3QgWyA0MCAxODAgMTQwIDIwMCBdIC9OTQoobWFya3VwKSAvU3VidHlwZSAvSGlnaGxp
        Z2h0IC9UeXBlIC9Bbm5vdCA+PgplbmRvYmoKOSAwIG9iago8PCAvQVAgPDwgL04gMTUgMCBSID4+IC9GIDQgL00gKEQ6MjAyNjEx
        MTUwOTAwMDBaKSAvQ3JlYXRpb25EYXRlIChEOjIwMjYxMTE1MDgwMDAwWikKL0JTIDw8IC9TIC9TIC9XIDIgPj4gL0MgWyAwIDAg
        MSBdIC9QIDQgMCBSIC9JbmtMaXN0IFsgWyA0MCAxMDAgODAgMTIwIDE0MAoxMDAgXSBbIDQwIDEyMCAxNDAgMTQwIF0gXSAvVCAo
        U3ludGhldGljIHJldmlld2VyKSAvUmVjdCBbIDQwIDEwMCAxNDAgMTQwCl0gL05NIChpbmspIC9TdWJ0eXBlIC9JbmsgL1R5cGUg
        L0Fubm90ID4+CmVuZG9iagoxMCAwIG9iago8PCAvQVAgPDwgL04gMTYgMCBSID4+IC9GIDQgL0NyZWF0aW9uRGF0ZSAoRDoyMDI2
        MTExNTA4MDAwMFopIC9NIChEOjIwMjYxMTE1MDkwMDAwWikKL0NvbnRlbnRzIChyZXRhaW5lZCByb290KSAvVCAoU3ludGhldGlj
        IHJldmlld2VyKSAvUCA0IDAgUiAvUmVjdCBbIDE2MCAyNDAKMTgwIDI2MCBdIC9OTSAodGhyZWFkLXJvb3QpIC9TdWJ0eXBlIC9U
        ZXh0IC9UeXBlIC9Bbm5vdCA+PgplbmRvYmoKMTEgMCBvYmoKPDwgL0FQIDw8IC9OIDE3IDAgUiA+PiAvRiA0IC9SVCAvUiAvQ3Jl
        YXRpb25EYXRlIChEOjIwMjYxMTE1MDgwMDAwWikgL00gKEQ6MjAyNjExMTUwOTAwMDBaKQovQ29udGVudHMgKHJldGFpbmVkIHJl
        cGx5KSAvVCAoU3ludGhldGljIHJldmlld2VyKSAvUCA0IDAgUiAvUmVjdCBbIDE5MCAyNDAKMjEwIDI2MCBdIC9OTSAodGhyZWFk
        LXJlcGx5KSAvSVJUIDEwIDAgUiAvU3VidHlwZSAvVGV4dCAvVHlwZSAvQW5ub3QgPj4KZW5kb2JqCjE0IDAgb2JqCjw8IC9SZXNv
        dXJjZXMgPDwgPj4gL01hdHJpeCBbIDEgMCAwIDEgMCAwIF0gL0JCb3ggWyAwIDAgMTAwIDIwIF0gL0Zvcm1UeXBlCjEgL1N1YnR5
        cGUgL0Zvcm0gL1R5cGUgL1hPYmplY3QgL0xlbmd0aCAyOSA+PiAKc3RyZWFtCnEKMSAxIDAgcmcKMCAwIDEwMCAyMCByZSBmClEK
        CmVuZHN0cmVhbQplbmRvYmoKMTUgMCBvYmoKPDwgL1Jlc291cmNlcyA8PCA+PiAvTWF0cml4IFsgMSAwIDAgMSAwIDAgXSAvQkJv
        eCBbIDAgMCAxMDAgNDAgXSAvRm9ybVR5cGUKMSAvU3VidHlwZSAvRm9ybSAvVHlwZSAvWE9iamVjdCAvTGVuZ3RoIDU5ID4+IApz
        dHJlYW0KcQowIDAgMSBSRwoyIHcKMCAwIG0gNDAgMjAgbCAxMDAgMCBsIFMKMCAyMCBtIDEwMCA0MCBsIFMKUQoKZW5kc3RyZWFt
        CmVuZG9iagoxNiAwIG9iago8PCAvUmVzb3VyY2VzIDw8ID4+IC9NYXRyaXggWyAxIDAgMCAxIDAgMCBdIC9CQm94IFsgMCAwIDIw
        IDIwIF0gL0Zvcm1UeXBlCjEgL1N1YnR5cGUgL0Zvcm0gL1R5cGUgL1hPYmplY3QgL0xlbmd0aCAyOCA+PiAKc3RyZWFtCnEKMCAx
        IDEgcmcKMCAwIDIwIDIwIHJlIGYKUQoKZW5kc3RyZWFtCmVuZG9iagoxNyAwIG9iago8PCAvUmVzb3VyY2VzIDw8ID4+IC9NYXRy
        aXggWyAxIDAgMCAxIDAgMCBdIC9CQm94IFsgMCAwIDIwIDIwIF0gL0Zvcm1UeXBlCjEgL1N1YnR5cGUgL0Zvcm0gL1R5cGUgL1hP
        YmplY3QgL0xlbmd0aCAyOCA+PiAKc3RyZWFtCnEKMCAxIDEgcmcKMCAwIDIwIDIwIHJlIGYKUQoKZW5kc3RyZWFtCmVuZG9iagox
        MiAwIG9iago8PCAvQ29udGVudHMgKHVuc3VwcG9ydGVkIGNhbmFyeSkgL0YgMSAvVCAoSW1wb3J0ZWQgYXV0aG9yKSAvUCA0IDAg
        UiAvUmVjdApbIDIyMCAyODAgMjQwIDMwMCBdIC9OTSAoaW1wb3J0ZWQpIC9TdWJ0eXBlIC9UMDM5VW5rbm93biAvVHlwZSAvQW5u
        b3QgPj4KZW5kb2JqCjEzIDAgb2JqCjw8IC9OTSAoNERFQ0VFQkYtNjZDMS00Q0ZDLTg5MTQtM0ZDQkZGQTM3QkZDKSAvQVAgPDwg
        L04gMTggMCBSID4+IC9DIFsgMSAwCjAgXSAvQlMgPDwgL1cgMiA+PiAvTEUgWyAvTm9uZSAvTm9uZSBdIC9MIFsgNDAgNDAgMTQw
        IDgwIF0gL1JlY3QgWyAzOCAzOCAxNDIKODIgXSAvVCAoTGF1cmVudCBEdWJlcnRyYW5kKSAvQUFQTDpBS0V4dHJhcyA8PCAvQUFQ
        TDpBS1BERkFubm90YXRpb25EaWN0aW9uYXJ5Cjw8IC9GIDQgL1N1YnR5cGUgL0xpbmUgL1QgKExhdXJlbnQgRHViZXJ0cmFuZCkg
        L1JlY3QgWyAzOCAzOCAxNDIgODIgXSAvTCBbCjQwIDQwIDE0MCA4MCBdIC9MRSBbIC9Ob25lIC9Ob25lIF0gL0JTIDw8IC9XIDIg
        Pj4gL0MgWyAxIDAgMCBdIC9OTSAoNERFQ0VFQkYtNjZDMS00Q0ZDLTg5MTQtM0ZDQkZGQTM3QkZDKQo+PiAvQUFQTDpBS0Fubm90
        YXRpb25PYmplY3QgKFluQnNhWE4wTUREVUFRSURCQVVHQndwWUpIWmxjbk5wYjI1WkpHRnlZMmhwZG1WeVZDUjBiM0JZSkc5aWFt
        VmpkSE1TQUFHR29GOFFEMDVUUzJWNVpXUkJjbU5vYVhabGN0RUlDVlJ5YjI5MGdBR3ZFQlVMREVKRFJFVlBVRkZTV1dGaVkydHNi
        WEYxZVh0VkpHNTFiR3pmRUJ3TkRnOFFFUklURkJVV0Z4Z1pHaHNjSFI0ZklDRWlJeVFsSmljb0tTb3JLaTB1THpBeEtqTXROQzh0
        TmlvNExUa3FLU292UGo5QVFWOFFHSE5vYjNWc1pGVnpaVkJzWVdObGFHOXNaR1Z5VkdWNGRGOFFFWFJsZUhSSmMwWnBlR1ZrU0dW
        cFoyaDBXR1Z1WkZCdmFXNTBYeEFRZEdWNGRFbHpSbWw0WldSWGFXUjBhRjhRRjI5eWFXZHBibUZzUlhocFprOXlhV1Z1ZEdGMGFX
        OXVYeEFjYjNKcFoybHVZV3hOYjJSbGJFSmhjMlZUWTJGc1pVWmhZM1J2Y2w4UUVtWnZjbVZuY205MWJtUkRiMnh2Y2xORVVsOFFF
        M1I1Y0dsdVowRjBkSEpwWW5WMFpYTlNWRVpXWVd0V1pYSnpYeEFRUVV0SmMwWnZjbTFHYVdWc1pFdGxlVllrWTJ4aGMzTmVZWEp5
        YjNkSVpXRmtVM1I1YkdWYmMzUnliMnRsVjJsa2RHaGZFQTltYVd4c1EyOXNiM0pUZEhKcGJtZGFZbkoxYzJoVGRIbHNaVlpoYTFC
        c1lYUmRkR1Y0ZEVselEyeHBjSEJsWkY4UUVYTjBjbTlyWlVOdmJHOXlVM1J5YVc1blh4QVBabTl5YlVOdmJuUmxiblJVZVhCbFZG
        VlZTVVJaYUdGelUyaGhaRzkzWHhBZVpXUnBkSE5FYVhOaFlteGxRWEJ3WldGeVlXNWpaVTkyWlhKeWFXUmxWbVJoYzJobFpGOFFG
        V04xYzNSdmJWQnNZV05sYUc5c1pHVnlWR1Y0ZEY4UUVIUjVjR2x1WjBGMGRISnBZblYwWlhOYWMzUmhjblJRYjJsdWRGaHRhV1JR
        YjJsdWRGWmhkWFJvYjNJSkNJQUtDQkFBSXdBQUFBQUFBQUFBZ0FDQUVCQUNDSUFVSTBBQUFBQUFBQUFBZ0FBUUFRaUFCSUFDQ0Fr
        SWdBQ0FFb0FGZ0EyQUExOFFKRGMzTUVVd1JqUTBMVVpHTUVNdE5EaEdPQzFCTkRZMExVVkJNa1F5UTBFNFF6Z3lOMThRRWt4aGRY
        SmxiblFnUkhWaVpYSjBjbUZ1WkY4UVBqRXVNREF3TURBd0lEQXVNREF3TURBd0lEQXVNREF3TURBd0lERXVNREF3TURBd0lHdERS
        ME52Ykc5eVUzQmhZMlZUVWtkQ0lERXVNREF3TURBdzAwWkhGMGhMVGxkT1V5NXJaWGx6V2s1VExtOWlhbVZqZEhPaVNVcUFCb0FI
        b2t4TWdBaUFDSUFKVVZoUldTTkFSQUFBQUFBQUFOSlRWRlZXV2lSamJHRnpjMjVoYldWWUpHTnNZWE56WlhOZkVCTk9VMDExZEdG
        aWJHVkVhV04wYVc5dVlYSjVvMVZYV0Z4T1UwUnBZM1JwYjI1aGNubFlUbE5QWW1wbFkzVFRSa2NYV2wxT29rbEtnQWFBQjZKZVg0
        QUxnQXlBQ1NOQVlZQUFBQUFBQUNOQVZBQUFBQUFBQU5OR1J4ZGtaMDZpU1VxQUJvQUhvbWhwZ0E2QUQ0QUpJMEJXZ0FBQUFBQUFJ
        MEJPQUFBQUFBQUEwbTRYYjNCWFRsTXVaR0YwWVU4UkFUaDdYSEowWmpGY1lXNXphVnhoYm5OcFkzQm5NVEkxTWx4amIyTnZZWEow
        WmpJNU1EZ0tYR052WTI5aGRHVjRkSE5qWVd4cGJtY3dYR052WTI5aGNHeGhkR1p2Y20wd2UxeG1iMjUwZEdKc1hHWXdYR1p6ZDJs
        emMxeG1ZMmhoY25ObGREQWdTR1ZzZG1WMGFXTmhPMzBLZTF4amIyeHZjblJpYkR0Y2NtVmtNalUxWEdkeVpXVnVNalUxWEdKc2RX
        VXlOVFU3ZlFwN1hDcGNaWGh3WVc1a1pXUmpiMnh2Y25SaWJEczdmUXBjY0dGeVpGeDBlRFUyTUZ4MGVERXhNakJjZEhneE5qZ3dY
        SFI0TWpJME1GeDBlREk0TURCY2RIZ3pNell3WEhSNE16a3lNRngwZURRME9EQmNkSGcxTURRd1hIUjROVFl3TUZ4MGVEWXhOakJj
        ZEhnMk56SXdYSEJoY21ScGNtNWhkSFZ5WVd4Y2NHRnlkR2xuYUhSbGJtWmhZM1J2Y2pBS0NseG1NRnhtY3pJMElGeGpaakFnWVgy
        QUVkSlRWSEp6WFU1VFRYVjBZV0pzWlVSaGRHR2pjblJZVms1VFJHRjBZZE5HUnhkMmQzaWdvSUFUMGxOVVYzcWlWMWpTVTFSOGZW
        OFFFVUZMUVhKeWIzZEJibTV2ZEdGMGFXOXVwWDUvZ0lGWVh4QVJRVXRCY25KdmQwRnVibTkwWVhScGIyNWZFQkZCUzFOb1lYQmxR
        VzV1YjNSaGRHbHZibDhRRTBGTFUzUnliMnRsWkVGdWJtOTBZWFJwYjI1Y1FVdEJibTV2ZEdGMGFXOXVBQWdBRVFBYUFDUUFLUUF5
        QURjQVNRQk1BRkVBVXdCckFIRUFyQURIQU5zQTVBRDNBUkVCTUFGRkFWc0JZZ0YxQVh3Qml3R1hBYWtCdEFHN0Fja0IzUUh2QWZR
        Qi9nSWZBaVlDUGdKUkFsd0NaUUpzQW0wQ2JnSndBbkVDY3dKOEFuNENnQUtDQW9NQ2hRS09BcEFDa2dLVEFwVUNsd0tZQXBrQ21n
        S2NBcDRDb0FLaUFxUUN5d0xnQXlFREtBTXdBenNEUGdOQUEwSURSUU5IQTBrRFN3Tk5BMDhEV0FOZEEyZ0RjUU9IQTRzRG1BT2hB
        NmdEcXdPdEE2OERzZ08wQTdZRHVBUEJBOG9EMFFQVUE5WUQyQVBiQTkwRDN3UGhBK29EOHdQNEJBQUZQQVUrQlVNRlVRVlZCVndG
        WXdWa0JXVUZad1ZzQlc4RmRBV0lCWTRGb2dXMkJjd0FBQUFBQUFBQ0FRQUFBQUFBQUFDQ0FBQUFBQUFBQUFBQUFBQUFBQUFGMlE9
        PSkKPj4gL1N1YnR5cGUgL0xpbmUgL0YgNCA+PgplbmRvYmoKMTggMCBvYmoKPDwgL0ZpbHRlciAvRmxhdGVEZWNvZGUgL1Jlc291
        cmNlcyA8PCAvQ29sb3JTcGFjZSA8PCAvQ1MxIFsgL0lDQ0Jhc2VkIDE5IDAgUgpdID4+ID4+IC9CQm94IFsgMCAwIDEwNCA0NCBd
        IC9UeXBlIC9YT2JqZWN0IC9TdWJ0eXBlIC9Gb3JtIC9MZW5ndGggODQgPj4gCnN0cmVhbQp4ASWMOw6AMAxDd07xLoBIIEP3bmxV
        Bg6AWBBFKgvXJ4D8kQfbjUJDAiqGGdfGwsnIjTKHdobsSvbIb89zDP6o9FP6tNbOhGBFw5Nw4HFdHt3aFA8KZW5kc3RyZWFtCmVu
        ZG9iagoxOSAwIG9iago8PCAvTGVuZ3RoIDI2MTIgL0FsdGVybmF0ZSAvRGV2aWNlUkdCIC9GaWx0ZXIgL0ZsYXRlRGVjb2RlIC9O
        IDMgPj4gCnN0cmVhbQp4AZ2Wd1RT2RaHz703vdASIiAl9Bp6CSDSO0gVBFGJSYBQAoaEJnZEBUYUESlWZFTAAUeHImNFFAuDgmLX
        CfIQUMbBUURF5d2MawnvrTXz3pr9x1nf2ee319ln733XugBQ/IIEwnRYAYA0oVgU7uvBXBITy8T3AhgQAQ5YAcDhZmYER/hEAtT8
        vT2ZmahIxrP27i6AZLvbLL9QJnPW/3+RIjdDJAYACkXVNjx+JhflApRTs8UZMv8EyvSVKTKGMTIWoQmirCLjxK9s9qfmK7vJmJcm
        5KEaWc4ZvDSejLtQ3pol4aOMBKFcmCXgZ6N8B2W9VEmaAOX3KNPT+JxMADAUmV/M5yahbIkyRRQZ7onyAgAIlMQ5vHIOi/k5aJ4A
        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
        ZrOtatuXIl7R9WLL4oriTyXckuvfWX1X+d3M9oTtvaX2pft34HYId9zd6brzWJliWV7Z0K7gXa3lzPKi8re7V+y+VmFbcWAPaY9k
        j7QyqLK9Sq9qR9Wn6qTqgRqPmua96nu37Z3ax9vXv99tf9MBjQPFBz4eFBy8f8j3UGutQW3FYdzhrMPP66Lqur9nf19/RO1I8ZHP
        R4VHpcfCj3XVO9TXN6g3lDbCjZLGseNxx2/94PVDexOr6VAzo7n4BDghOfHix/gf754MPNl5in2q6Sf9n/a20FqKWqHW3NaJtqQ2
        aXtMe9/pgNOdHc4dLT+b/3z0jPaZmrPKZ0vPkc4VnJs5n3d+8kLGhfGLiReHOld0Prq05NKdrrCu3suBl69e8blyqdu9+/xVl6tn
        rjldO32dfb3thv2N1h67npZf7H5p6bXvbb3pcLP9luOtjr4Ffef6Xfsv3va6feWO/50bA4sG+u4uvnv/Xtw96X3e/dEHqQ9eP8x6
        OP1o/WPs46InCk8qnqo/rf3V+Ndmqb307KDXYM+ziGePhrhDL/+V+a9PwwXPqc8rRrRG6ketR8+M+YzderH0xfDLjJfT44W/Kf62
        95XRq59+d/u9Z2LJxPBr0euZP0reqL45+tb2bedk6OTTd2nvpqeK3qu+P/aB/aH7Y/THkensT/hPlZ+NP3d8CfzyeCZtZubf94Tz
        +wplbmRzdHJlYW0KZW5kb2JqCjIwIDAgb2JqCjw8IC9Qcm9kdWNlciAobWFjT1MgVmVyc2lvbiAyNy4yLjEgXChCdWlsZCAyNkIx
        MzFcKSBRdWFydHogUERGRG9jdW1lbnQsIFNlcmlhbGl6ZXIgMS4wKQo+PgplbmRvYmoKeHJlZgowIDIxCjAwMDAwMDAwMDAgNjU1
        MzUgZiAKMDAwMDAwMDAyMiAwMDAwMCBuIAowMDAwMDAwMDcxIDAwMDAwIG4gCjAwMDAwMDAxMzYgMDAwMDAgbiAKMDAwMDAwMDI2
        NCAwMDAwMCBuIAowMDAwMDAwNTUyIDAwMDAwIG4gCjAwMDAwMDA0ODIgMDAwMDAgbiAKMDAwMDAwMDY1NCAwMDAwMCBuIAowMDAw
        MDAwNzgwIDAwMDAwIG4gCjAwMDAwMDEwNzcgMDAwMDAgbiAKMDAwMDAwMTM2NyAwMDAwMCBuIAowMDAwMDAxNjAyIDAwMDAwIG4g
        CjAwMDAwMDI2MjQgMDAwMDAgbiAKMDAwMDAwMjc4OCAwMDAwMCBuIAowMDAwMDAxODU4IDAwMDAwIG4gCjAwMDAwMDIwNDMgMDAw
        MDAgbiAKMDAwMDAwMjI1OCAwMDAwMCBuIAowMDAwMDAyNDQxIDAwMDAwIG4gCjAwMDAwMDU2NjEgMDAwMDAgbiAKMDAwMDAwNTkz
        MCAwMDAwMCBuIAowMDAwMDA4NjQ0IDAwMDAwIG4gCgp0cmFpbGVyCjw8IC9JbmZvIDIwIDAgUiAvSUQgWyA8N2U4YjI4YzdmMDkz
        ZDU0Njg0ODFmZmM0MGY1MDRmZjE+IDw3ZThiMjhjN2YwOTNkNTQ2ODQ4MWZmYzQwZjUwNGZmMT4KXSAvUm9vdCAxIDAgUiAvU2l6
        ZSAyMSA+PiAKc3RhcnR4cmVmCjg3NTEKJSVFT0YK
        """, options: .ignoreUnknownCharacters)! }
}
