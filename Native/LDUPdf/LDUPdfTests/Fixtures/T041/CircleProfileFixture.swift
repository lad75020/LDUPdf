import Foundation
@testable import LDUPdf

/// Exact owned public Ellipse SDK capture; no generated producer substitutes.
/// Raw SHA256 36b9594a42344cb990883cfecf0a9d5d73bde7871552b46f56460da0e66fa563.
/// Original same-test bytes SHA256 43ee7c57963ac2a117549ffdd71f648c2be76e88716081da60cc9993fe80d3c1.
/// The existing squareSource happens to be that identical ORIGINAL PDF; only
/// its bytes are reused. Circle's archive/AP/ICC profile is independent.
nonisolated enum CircleProfileFixture {
    static var source: Data { TextBoxSquareProfileFixture.squareSource }
    static let identity = "48E7F53B-6548-45D8-BAF4-F2F0A1C7BD6B"
    static var program: Data { Data("q Q q 0 0 124 64 re W n 2 w /CS1 CS 1 0 0 SC q 1 0 0 1 -38 -78 cm 160 110\nm 160 126.5685 133.1371 140 100 140 c 66.86292 140 40 126.5685 40 110 c 40\n93.43146 66.86292 80 100 80 c 133.1371 80 160 93.43146 160 110 c h S Q Q".utf8) }
    static func ascii(_ string: String) throws -> Data {
        guard let data=string.data(using:.ascii),data.count<=128 else {throw OperationError(code:.verificationFailed)}
        return (data.count<15 ? Data([UInt8(0x50+data.count)]) : Data([0x5f,0x10,UInt8(data.count)]))+data
    }
    /// Reuse the existing test-only inert slot rebasing; no plist unarchiver.
    static func slot(_ raw: Data, _ index: Int, _ token: Data) throws -> Data {
        try TextBoxSquareProfileFixture.slot(raw,index,token:token)
    }
    static func token(_ raw: Data, _ index: Int) throws -> Data {
        try TextBoxSquareProfileFixture.token(raw,index)
    }
    static func physicalFault(_ raw: Data, _ mode: String) throws -> Data {
        var archive=try Native40GateFixture.archive(raw)
        func integer(_ at: Int, _ count: Int) -> Int {archive[at..<(at+count)].reduce(0){($0<<8)|Int($1)}}
        let table=integer(archive.count-8,8),count=integer(archive.count-24,8)
        guard count==116,archive[archive.count-26]==2,archive[archive.count-25]==1 else {throw OperationError(code:.verificationFailed)}
        switch mode {
        case "header":archive[0]=0
        case "offset-width":archive[archive.count-26]=1
        case "ref-width":archive[archive.count-25]=2
        case "overlap":archive[table+2]=archive[table];archive[table+3]=archive[table+1]
        case "extent":archive[integer(table+2*52,2)]=8
        case "root":archive[archive.count-9]=1
        case "physical-cycle":archive[16]=0
        case "gap":archive[table+1]=9
        default:
            guard mode=="physical117" else {throw OperationError(code:.verificationFailed)}
            var trailer=Data(archive.suffix(32))
            for (value,at) in [(117,8),(table+1,24)] {for i in 0..<8 {trailer[at+i]=UInt8(truncatingIfNeeded:value >> ((7-i)*8))}}
            var extra=archive.subdata(in:0..<table);extra.append(9)
            extra.append(archive.subdata(in:table..<(archive.count-32)))
            extra.append(UInt8(table>>8));extra.append(UInt8(truncatingIfNeeded:table));extra.append(trailer);archive=extra
        }
        return try Native40GateFixture.replacingArchive(raw,with:archive)
    }
    /// Add one actual root field while retaining exactly20 semantic rows.
    /// This is a hostile fixture constructor, never production output.
    static func rootKey(_ raw: Data, _ key: String, valueSlot: UInt8) throws -> Data {
        var tokens=try (0..<116).map {try token(raw,$0)}
        let root=tokens[12]
        guard root.count==55,root[2]==26 else {throw OperationError(code:.verificationFailed)}
        tokens[12]=Data([0xdf,0x10,27])+root.subdata(in:3..<29)+Data([116])+root.subdata(in:29..<55)+Data([valueSlot])
        tokens.append(try ascii(key))
        var archive=Data("bplist00".utf8),offsets=[Int]()
        for token in tokens {offsets.append(archive.count);archive.append(token)}
        let table=archive.count
        for offset in offsets {archive.append(UInt8(offset>>8));archive.append(UInt8(truncatingIfNeeded:offset))}
        var trailer=Data(repeating:0,count:32);trailer[6]=2;trailer[7]=1
        for (value,at) in [(tokens.count,8),(table,24)] {for i in 0..<8 {trailer[at+i]=UInt8(truncatingIfNeeded:value >> ((7-i)*8))}}
        archive.append(trailer)
        return try Native40GateFixture.replacingArchive(raw,with:archive)
    }
    /// Paired hostile APs, derived from the real capture by changing ONLY
    /// decoded paint plus Flate bytes. All retain Length140/Filter/resources;
    /// the parent can therefore distinguish the literal-program gate from an
    /// earlier dictionary/resource refusal. No producer output is fabricated.
    static var literalProgramFaults: [(String,Data)] { [
        ("curve-control",Data(base64Encoded:"eAFFj0EOwyAMBO95xX4glMWOQ868IOLQB6BKvbRSeun3a5KokYW8eMc2bFixIXowKUzxeeCONxK+uJVKlArufi0OHpIYJWOcM9oLNO9lHE6lFibLEygSKDNBdT/68dxgFrKlJe3X7qST75qd0DgsElSodtH5mOGpXZN70Zf/6fMljjxR/V/rD0gIK6k=")!),
        ("missing-close",Data(base64Encoded:"eAFNj0sOwyAMRPc5xVwglMGOQ9acIGLRA0RdtlK66fVr8mmKhTwwzzasmLEiejApTPF+4I4XEj64lUqUCm5+LQ7ukuglox8zlidoXsvYHSpZGCwPoEigjATV/ejb8wKzkC1NaTs25+SbZiM0dpMEFapddN57eFquzu3Sh//o4yWOVP/VjL/1Bf7HLJ8=")!),
        ("fill",Data(base64Encoded:"eAFFj0EOwjAMBO99xX6gIRu7bnrOC6oeeEAE4gJSufB9nLZQWZE33rGdrJixInowKUzxvuGKFxI+uJSFKAu4+UtxcJdELxn9mFGfoHkvY3eoZGGwPIAigTISVPejH88VZiFbmtJ2bc6Pb5qN0NhNElSodtJ5n+GpnpNb0Zf/6eMljjxw93/NX0dPK7o=")!)
    ] }
    static func encodedProgram(_ raw:Data, _ bytes:Data)throws->Data {
        guard bytes.count==140,let header=raw.range(of:Data("\n24 0 obj\n".utf8)),
              let marker=raw.range(of:Data("stream\n".utf8),in:header.upperBound..<raw.count),
              marker.upperBound+140<raw.count,
              raw.subdata(in:(marker.upperBound+140)..<(marker.upperBound+150))==Data("\nendstream".utf8) else {throw OperationError(code:.verificationFailed)}
        var changed=raw;changed.replaceSubrange(marker.upperBound..<(marker.upperBound+140),with:bytes);return changed
    }
    /// Same3144-byte ICC, same tag extents/RGB header/channels and Flate2612;
    /// one creation-year byte is changed. This tests the FULL payload pin,
    /// without a channel/name/length mismatch as a substitute detector.
    static func changedICCPayload(_ raw:Data)throws->Data {
        let encoded=Data(base64Encoded: """
            eAGdlndUU9kWh8+9N73QEkKH0GvoJYD03qQKgiiEJEAoAUICYhcRFRhRRKRYkVEBBxwdiowVUSwMCIpdJ8hDRB0HRxEVy7sZ11Lf
            W2vmvTX7j7O+s89vr7PP3vuudQGgBIYKhDmwAgDZQrEoKsCbuTA+gYkbBDAgAhywAYDDzc8Ni/aPAagF+fkw81GRjL/a6xsAku2u
            sQIjmMyv/v+LFLm5IjEAUASqtuPx87kol6CcVSjOlfmnUaanZMoYxshYhCaIsqqM0z6zxZ+az+wpY162kIdqZDnn8rJ5Mu5DeWOB
            hI8yEopyaYGAX4jydZQNsiTZApTfoEzP5nPyAcBQZH4xn5uOsjXKFFFMlA/K8wAgUNK+4ZRvWMxfiuYJgE9ObpFIkJYuZppwTZk2
            zs5sZiC/MIsvFrMiONxMjojH9MnJzuUIiwD4/GZZFFCS1ZaJFtnRxtnRkWVriZb/i/3t4RfV34Ost58VLyP/7BnEGPjq+xr71ZfT
            CAB7Bq3Nlq++lDoAutYDoHrnq89gLwDyJQB0Dn3zHoZsXtLF4lwXK6vCwkJLAZ9rKSvoF/ufgi/Kv4Zv7rOU3feldkxffipHkiVm
            yorKzcnKkYiY+bkcLp/J+u8h/seB36T1TR4WUfxUvogvRK+KRadMIExD2y3kCcSCHCFTIPyrDv/DsG9ykOHnuUaB1vQR0JMsgcIQ
            HSC/DQAMjQyQxN3oCfSlb6HEWCD78uJ0Jj/PPcro+Z/rfyxwJbqF8wVpTJnbJyqGyZWICmSMfhOyBQtIQB7QgRrQBvrABLCALXAC
            rsAT+IFgEA5iQDxYArggHWQDESgEK8BaUArKwRawHdSDPaAJNIM2cBR0gRPgLLgAroCrYBTcBVIwAZ6CafAazEEQhIeoEA1Sg3Qg
            Q8gcsoXYkDvkB4VCUVA8lAylQUJIAq2A1kHlUBVUD+2DmqEfoePQWegSNAzdhsagKegP6B2MwBSYDmvBRrAVzIa94BA4Bl4Mp8F5
            8DK4BN4M18KN8GG4Ez4LX4FHYSn8FJ5BAEJGGIguwkLYiA8SjiQgqYgIWYWUITVII9KG9CD9yDVEijxD3mJwGBqGiWFhXDGBmAUY
            LiYPswpTganHHMJ0Yvow1zBjmGnMRywVq4k1x7pgg7ALsWnYQmwptgZ7ANuBPY8dxU5gX+NwOAbOGOeEC8TF4zJwy3EVuF24dtwZ
            3DBuHDeDx+PV8OZ4N3w4noMX40vxdfjD+NP4EfwE/g2BTNAh2BL8CQkEIaGYUENoIZwijBAmCXNEBaIh0YUYTuQRi4iVxCZiD3GI
            OEGcIymSjElupBhSBmktqZbURjpPukd6SSaT9cjO5EiygLyGXEs+Qr5IHiO/pShRzCg+lESKhLKZcpByhnKb8pJKpRpRPakJVDF1
            M7WZeo76gPpGjiZnKRckx5NbLdcg1yk3IvdcnihvKO8lv0R+mXyN/DH5IflnCkQFIwUfBY7CKoUGheMKNxVmFGmKNorhitmKFYot
            ipcUHyvhlYyU/JR4SiVK+5XOKY3TEJo+zYfGpa2jNdHO0yboOLoxPYieQS+n/0AfpE8rKynbK8cqL1VuUD6pLGUgDCNGECOLUck4
            yrjBeKeipeKlwlfZpNKmMqIyq6qh6qnKVy1TbVcdVX2nxlTzU8tU26rWpXZfHaNuph6pXqi+W/28+jMNuoarBlejTOOoxh1NWNNM
            M0pzueZ+zQHNGS1trQCtXK06rXNaz7QZ2p7aGdrV2qe0p3RoOu46Ap1qndM6T5jKTC9mFrOW2cec1tXUDdSV6O7THdSd0zPWW6BX
            rNeud1+fpM/WT9Wv1u/VnzbQMQgzWGHQanDHkGjINkw33GHYbzhrZGwUZ7TBqMvosbGqcZDxMuNW43smVBMPkzyTRpPrpjhTtmmm
            6S7Tq2awmYNZulmD2ZA5bO5oLjDfZT5sgbVwthBaNFrcZFFYXqwCVitrzJJhGWpZbNll+dzKwCrBaqtVv9VHawfrLOsm67s2SjbB
            NsU2PTZ/2JrZcm0bbK/bUe387Vbbddu9sDe359vvtr/lQHMIc9jg0OvwwdHJUeTY5jjlZOCU7LTT6Sabzo5gV7AvOmOdvZ1XO59w
            fuvi6CJ2OeryuyvLNdO1xfXxPON5/HlN88bd9Nw4bvvcpO5M92T3ve5SD10Pjkejx0NPfU+e5wHPSS9Trwyvw17Pva29Rd4d3rM+
            Lj4rfc74Ir4BvmW+g35Kfgv86v0e+Ov5p/m3+k8HOAQsDzgTiA0MCdwaeDNIK4gb1Bw0HewUvDK4L4QSEh1SH/Iw1CxUFNoTBocF
            h20LuzffcL5wflc4CA8K3xZ+P8I4Ii/i50hcZERkQ+SjKJuoFVH90bTopOiW6Ncx3jGVMXcXmCyQLOiNlY9NjG2OnY3zjauKky60
            Wrhy4ZV49XhBfHcCPiE24UDCzCK/RdsXTSQ6JJYm3lhsvHjp4ktL1JdkLTmZJJ/ESTqWjE2OS25Jfs8J5zRyZlKCUnamTHN9uDu4
            T3mevGreFN+NX8WfTHVLrUp9nOaWti1tKt0jvSb9mcBHUC94kRGYsSdjNjM882Dmp6y4rPZsQnZy9nGhkjBT2JejnbM0ZzjXPLc0
            V5rnkrc9b1oUIjqQD+Uvzu8W09GfqQGJiWS9ZKzAvaCh4E1hbOGxpYpLhUsHisyKNhVNLvNf9v1yzHLu8t4VuivWrhhb6bVy3ypo
            Vcqq3tX6q0tWT6wJWHNoLWlt5tpfiq2Lq4pfrYtb11OiVbKmZHx9wPrWUrlSUenNDa4b9mzEbBRsHNxkt6lu08cyXtnlcuvymvL3
            FdyKy9/ZfFf73afNqZsHKx0rd2/BbRFuubHVY+uhKsWqZVXj28K2dVYzq8uqX21P2n6pxr5mzw7SDskOaW1obXedQd2Wuvf16fWj
            Dd4N7Ts1d27aObuLt2tkt+futj1ae8r3vNsr2HtrX8C+zkajxpr9uP0F+x81xTb1f8/+vvmA+oHyAx8OCg9KD0Ud6mt2am5u0Wyp
            bIVbJa1ThxMPX/3B94fuNlbbvnZGe/kRcERy5MmPyT/eOBpytPcY+1jbT4Y/7eygdZR1Qp1FndNd6V3S7vju4ePBx3t7XHs6frb8
            +eAJ3RMNJ5VPVp4inSo59en0stMzZ3LPPDubdna8N6n37rmF5673RfYNng85f/GC/4Vz/V79py+6XTxxyeXS8cvsy11XHK90DjgM
            dPzi8EvHoONg55DTUPdV56s9w/OGT414jJy95nvtwvWg61dG548O31hw49bNxJvSW7xbj29n3X5xp+DO3N0197D3yu4r3K95oPmg
            8VfTX9uljtKTY75jAw+jH94d544//Vf+v95PlDyiPqqZ1Jlsfmz7+MSU/9TVJ4ueTDzNfTr3rPQ3xd92Pjd5/tPvnr8PTC+cnngh
            evHpj4qXai8PvrJ/1TsTMfPgdfbrudmyN2pvDr1lv+1/F/ducq7wPf597QfTDz0fQz7e+5T96dO/AetU8/o=
            """,options:.ignoreUnknownCharacters)!
        guard encoded.count==2612,let header=raw.range(of:Data("\n25 0 obj\n".utf8)),
              let marker=raw.range(of:Data("stream\n".utf8),in:header.upperBound..<raw.count),
              marker.upperBound+2622<=raw.count,
              raw.subdata(in:(marker.upperBound+2612)..<(marker.upperBound+2622))==Data("\nendstream".utf8) else {throw OperationError(code:.verificationFailed)}
        var changed=raw;changed.replaceSubrange(marker.upperBound..<(marker.upperBound+2612),with:encoded);return changed
    }
    // post-T047-focused-five-attachments/29DDB17F-2D7B-4C47-9B96-2F48D4942566.pdf
    static var raw: Data { Data(base64Encoded: """
        JVBERi0xLjcKJcTl8uXrp/Og0MTGCjEgMCBvYmoKPDwgL1QwNDFQcml2YXRlIChjYXRhbG9nLW9yaWdpbmFsKSAvVDA0MUFsaWFz
        IFsgMiAwIFIgMiAwIFIgXSAvUGFnZXMgMyAwIFIKL1R5cGUgL0NhdGFsb2cgPj4KZW5kb2JqCjMgMCBvYmoKPDwgL0NvdW50IDIg
        L0tpZHMgWyA0IDAgUiA1IDAgUiBdIC9UeXBlIC9QYWdlcyA+PgplbmRvYmoKNCAwIG9iago8PCAvQW5ub3RzIFsgNiAwIFIgXSAv
        Q29udGVudHMgNyAwIFIgL1Jlc291cmNlcyA8PCAvWE9iamVjdCA8PCAvVW51c2VkSW1hZ2UKMiAwIFIgL0ltIDIgMCBSID4+IC9G
        b250IDw8IC9VbnVzZWQgOCAwIFIgL0YxIDggMCBSID4+ID4+IC9NZWRpYUJveCBbIDAgMAozMDAgNDAwIF0gL1BhcmVudCAzIDAg
        UiAvVHlwZSAvUGFnZSA+PgplbmRvYmoKNSAwIG9iago8PCAvQ29udGVudHMgOSAwIFIgL1Jlc291cmNlcyA8PCAvWE9iamVjdCA8
        PCAvVW51c2VkSW1hZ2UgMiAwIFIgL0ltIDIgMCBSCj4+IC9Gb250IDw8IC9VbnVzZWQgOCAwIFIgL0YxIDggMCBSID4+ID4+IC9S
        b3RhdGUgOTAgL01lZGlhQm94IFsgMCAwIDMwMCA0MDAKXSAvQW5ub3RzIFsgMTAgMCBSIDExIDAgUiAxMiAwIFIgMTMgMCBSIDE0
        IDAgUiAxNSAwIFIgMTYgMCBSIDE3IDAgUiBdIC9Dcm9wQm94ClsgMTAgMjAgMjkwIDM4MCBdIC9QYXJlbnQgMyAwIFIgL1R5cGUg
        L1BhZ2UgPj4KZW5kb2JqCjggMCBvYmoKPDwgL0Jhc2VGb250IC9IZWx2ZXRpY2EgL1N1YnR5cGUgL1R5cGUxIC9UeXBlIC9Gb250
        ID4+CmVuZG9iagoyIDAgb2JqCjw8IC9Db2xvclNwYWNlIC9EZXZpY2VSR0IgL1R5cGUgL1hPYmplY3QgL0hlaWdodCAxIC9TdWJ0
        eXBlIC9JbWFnZSAvV2lkdGgKMSAvQml0c1BlckNvbXBvbmVudCA4IC9MZW5ndGggMyA+PiAKc3RyZWFtCiCA4AplbmRzdHJlYW0K
        ZW5kb2JqCjcgMCBvYmoKPDwgL0xlbmd0aCA1NyA+PiAKc3RyZWFtCkJUIC9GMSAxMiBUZiAyMCAzNTAgVGQgKHVudG91Y2hlZCBm
        aXJzdC1wYWdlIHRleHQpIFRqIEVUCgplbmRzdHJlYW0KZW5kb2JqCjYgMCBvYmoKPDwgL0FQIDw8IC9OIDE4IDAgUiA+PiAvRiA0
        IC9SZWN0IFsgMjAgMjUwIDQwIDI3MCBdIC9OTSAoZmlyc3QtcGFnZS1ub3RlKQovQ29udGVudHMgKHVudG91Y2hlZCBub3RlKSAv
        U3VidHlwZSAvVGV4dCAvVHlwZSAvQW5ub3QgPj4KZW5kb2JqCjkgMCBvYmoKPDwgL0xlbmd0aCAxMTIgPj4gCnN0cmVhbQpCVCAv
        RjEgMTIgVGYgMzAgMzMwIFRkIChyZXRhaW5lZCBwYWdlIHRleHQpIFRqIEVUCnEgNDAgMCAwIDQwIDIyMCA0MCBjbSAvSW0gRG8g
        UQowIDAgMCBSRyAyMDAgMjAwIG0gMjYwIDIwMCBsIFMKCmVuZHN0cmVhbQplbmRvYmoKMTAgMCBvYmoKPDwgL0FQIDw8IC9OIDE5
        IDAgUiA+PiAvTSAoRDoyMDI2MTExNjA5MDAwMFopIC9UMDQxUHJpdmF0ZSAocmV0YWluZWQgaW5rIHByaXZhdGUpCi9Db250ZW50
        cyAoaW5rLWNhbmFyeSkgL0YgNCAvQlMgPDwgL1MgL1MgL1cgMiA+PiAvQyBbIDEgMCAwIF0gL1AgNSAwIFIgL0lua0xpc3QKWyBb
        IDQwIDEwMCAxNjAgMTAwIF0gWyA0MCAxNDAgMTYwIDE0MCBdIFsgNDAgMTgwIDE2MCAxODAgXSBdIC9UIChPcmlnaW5hbCBpbmsg
        YXV0aG9yKQovUmVjdCBbIDMwIDgwIDE4MCAyMDAgXSAvTk0gKDQxMDAwMDAwLTAwMDAtMDAwMC0wMDAwLTAwMDAwMDAwMDAwMSkg
        L1N1YnR5cGUKL0luayAvVHlwZSAvQW5ub3QgPj4KZW5kb2JqCjExIDAgb2JqCjw8IC9GIDQgL0JTIDw8IC9TIC9TIC9XIDIgPj4g
        L0FQIDw8IC9OIDIwIDAgUiA+PiAvQyBbIDAgMCAxIF0gL0lua0xpc3QgWyBbCjQwIDIyMCAxNjAgMjIwIF0gXSAvUmVjdCBbIDMw
        IDIxMCAxODAgMjQwIF0gL1AgNSAwIFIgL05NICg0MTAwMDAwMC0wMDAwLTAwMDAtMDAwMC0wMDAwMDAwMDAwMDIpCi9TdWJ0eXBl
        IC9JbmsgL1R5cGUgL0Fubm90ID4+CmVuZG9iagoxMiAwIG9iago8PCAvQVAgPDwgL04gMjEgMCBSID4+IC9GIDQgL0RBICgvRjEg
        MTAgVGYgMCBnKSAvUmVjdCBbIDIwMCAxMDAgMjYwIDEzMCBdCi9OTSAoNDEwMDAwMDAtMDAwMC0wMDAwLTAwMDAtMDAwMDAwMDAw
        MDAzKSAvQ29udGVudHMgKHJldGFpbmVkIGZyZWUgdGV4dCkKL1N1YnR5cGUgL0ZyZWVUZXh0IC9UeXBlIC9Bbm5vdCA+PgplbmRv
        YmoKMTMgMCBvYmoKPDwgL0YgNCAvQlMgPDwgL1MgL1MgL1cgMSA+PiAvUmVjdCBbIDIwMCAxNDAgMjYwIDE5MCBdIC9BUCA8PCAv
        TiAyMiAwIFIgPj4KL0MgWyAwIDAgMCBdIC9OTSAoc2hhcGUtY2FuYXJ5KSAvU3VidHlwZSAvU3F1YXJlIC9UeXBlIC9Bbm5vdCA+
        PgplbmRvYmoKMTQgMCBvYmoKPDwgL0FQIDw8IC9OIDE4IDAgUiA+PiAvRiA0IC9SZWN0IFsgMjAwIDI0MCAyMjAgMjYwIF0gL05N
        ICh0aHJlYWQtcm9vdCkgL0NvbnRlbnRzCihyZXRhaW5lZCByb290KSAvU3VidHlwZSAvVGV4dCAvVHlwZSAvQW5ub3QgPj4KZW5k
        b2JqCjE1IDAgb2JqCjw8IC9BUCA8PCAvTiAxOCAwIFIgPj4gL0YgNCAvVDA0MVByaXZhdGUgKHJlcGx5LWNhbmFyeSkgL1JUIC9S
        IC9SZWN0IFsgMjMwCjI0MCAyNTAgMjYwIF0gL05NICh0aHJlYWQtcmVwbHkpIC9Db250ZW50cyAocmV0YWluZWQgcmVwbHkpIC9J
        UlQgMTQgMCBSIC9TdWJ0eXBlCi9UZXh0IC9UeXBlIC9Bbm5vdCA+PgplbmRvYmoKMTYgMCBvYmoKPDwgL1QwNDFQcml2YXRlIFsg
        NCAwIFIgMiAwIFIgXSAvRiAxIC9SZWN0IFsgMjQwIDMwMCAyNjAgMzIwIF0gL05NICh1bmtub3duLWltcG9ydCkKL1N1YnR5cGUg
        L1QwNDFVbmtub3duIC9UeXBlIC9Bbm5vdCA+PgplbmRvYmoKMTggMCBvYmoKPDwgL1Jlc291cmNlcyA8PCA+PiAvQkJveCBbIDAg
        MCAyMCAyMCBdIC9TdWJ0eXBlIC9Gb3JtIC9UeXBlIC9YT2JqZWN0IC9MZW5ndGgKMjQgPj4gCnN0cmVhbQowIDEgMSByZyAwIDAg
        MjAgMjAgcmUgZgoKZW5kc3RyZWFtCmVuZG9iagoxOSAwIG9iago8PCAvUmVzb3VyY2VzIDw8ID4+IC9CQm94IFsgMCAwIDE1MCAx
        MjAgXSAvU3VidHlwZSAvRm9ybSAvVHlwZSAvWE9iamVjdCAvTGVuZ3RoCjcyID4+IApzdHJlYW0KMSAwIDAgUkcgMiB3IDEwIDIw
        IG0gMTMwIDIwIGwgUyAxMCA2MCBtIDEzMCA2MCBsIFMgMTAgMTAwIG0gMTMwIDEwMCBsIFMKCmVuZHN0cmVhbQplbmRvYmoKMjAg
        MCBvYmoKPDwgL1Jlc291cmNlcyA8PCA+PiAvQkJveCBbIDAgMCAxNTAgMzAgXSAvU3VidHlwZSAvRm9ybSAvVHlwZSAvWE9iamVj
        dCAvTGVuZ3RoCjMyID4+IApzdHJlYW0KMCAwIDEgUkcgMiB3IDEwIDEwIG0gMTMwIDEwIGwgUwoKZW5kc3RyZWFtCmVuZG9iagoy
        MSAwIG9iago8PCAvUmVzb3VyY2VzIDw8IC9Gb250IDw8IC9GMSA4IDAgUiA+PiA+PiAvQkJveCBbIDAgMCA2MCAzMCBdIC9TdWJ0
        eXBlIC9Gb3JtCi9UeXBlIC9YT2JqZWN0IC9MZW5ndGggNDggPj4gCnN0cmVhbQpCVCAvRjEgMTAgVGYgMiAxMiBUZCAocmV0YWlu
        ZWQgZnJlZSB0ZXh0KSBUaiBFVAoKZW5kc3RyZWFtCmVuZG9iagoyMiAwIG9iago8PCAvUmVzb3VyY2VzIDw8ID4+IC9CQm94IFsg
        MCAwIDYwIDUwIF0gL1N1YnR5cGUgL0Zvcm0gL1R5cGUgL1hPYmplY3QgL0xlbmd0aAoyOCA+PiAKc3RyZWFtCjAgMCAwIFJHIDEg
        dyAxIDEgNTggNDggcmUgUwoKZW5kc3RyZWFtCmVuZG9iagoyMyAwIG9iago8PCAvS2V5d29yZHMgKGFscGhhLGJldGEpIC9UMDQx
        UHJpdmF0ZSA8PCAvQ2FuYXJ5IChpbmZvLW9yaWdpbmFsKSAvVHlwZSAvVDA0MU1ldGFkYXRhCj4+IC9Qcm9kdWNlciAoVDA0MU9y
        aWdpbmFsUHJvZHVjZXIpID4+CmVuZG9iagoxNyAwIG9iago8PCAvTk0gKDQ4RTdGNTNCLTY1NDgtNDVEOC1CQUY0LUYyRjBBMUM3
        QkQ2QikgL1JEIFsgMiAyIDIgMiBdIC9CUyA8PCAvVyAyCj4+IC9BUCA8PCAvTiAyNCAwIFIgPj4gL0MgWyAxIDAgMCBdIC9SZWN0
        IFsgMzggNzggMTYyIDE0MiBdIC9UIChMYXVyZW50IER1YmVydHJhbmQpCi9BQVBMOkFLRXh0cmFzIDw8IC9BQVBMOkFLUERGQW5u
        b3RhdGlvbkRpY3Rpb25hcnkgPDwgL0YgNCAvU3VidHlwZSAvQ2lyY2xlCi9UIChMYXVyZW50IER1YmVydHJhbmQpIC9SZWN0IFsg
        MzggNzggMTYyIDE0MiBdIC9DIFsgMSAwIDAgXSAvQlMgPDwgL1cgMiA+PgovUkQgWyAyIDIgMiAyIF0gL05NICg0OEU3RjUzQi02
        NTQ4LTQ1RDgtQkFGNC1GMkYwQTFDN0JENkIpID4+IC9BQVBMOkFLQW5ub3RhdGlvbk9iamVjdAooWW5Cc2FYTjBNRERVQVFJREJB
        VUdCd3BZSkhabGNuTnBiMjVaSkdGeVkyaHBkbVZ5VkNSMGIzQllKRzlpYW1WamRITVNBQUdHb0Y4UUQwNVRTMlY1WldSQmNtTm9h
        WFpsY3RFSUNWUnliMjkwZ0FHdkVCUUxERDQvUUVGUFVGRlNVMVJWVmxkZVltWnFiRlVrYm5Wc2JOOFFHZzBPRHhBUkVoTVVGUllY
        R0JrYUd4d2RIaDhnSVNJakpDVW1KeWNwSnlzc0xTd3VMekF4S3k4ekxUVTJLemN2Snk4dFBEMWZFQmh6YUc5MWJHUlZjMlZRYkdG
        alpXaHZiR1JsY2xSbGVIUmZFQkYwWlhoMFNYTkdhWGhsWkVobGFXZG9kRjhRRTNSNWNHbHVaMEYwZEhKcFluVjBaWE5TVkVaZkVC
        QjBaWGgwU1hOR2FYaGxaRmRwWkhSb1h4QVhiM0pwWjJsdVlXeEZlR2xtVDNKcFpXNTBZWFJwYjI1ZkVCeHZjbWxuYVc1aGJFMXZa
        R1ZzUW1GelpWTmpZV3hsUm1GamRHOXlYeEFTWm05eVpXZHliM1Z1WkVOdmJHOXlVMFJTWFhKdmRHRjBhVzl1UVc1bmJHVldZV3RX
        WlhKelh4QVFRVXRKYzBadmNtMUdhV1ZzWkV0bGVWWWtZMnhoYzNOYmMzUnliMnRsVjJsa2RHaGFZbkoxYzJoVGRIbHNaVjEwWlho
        MFNYTkRiR2x3Y0dWa1ZtRnJVR3hoZEY4UUQyWnBiR3hEYjJ4dmNsTjBjbWx1WjFseVpXTjBZVzVuYkdWZkVCRnpkSEp2YTJWRGIy
        eHZjbE4wY21sdVoxOFFEMlp2Y20xRGIyNTBaVzUwVkhsd1pWUlZWVWxFV1doaGMxTm9ZV1J2ZDE4UUhtVmthWFJ6UkdsellXSnNa
        VUZ3Y0dWaGNtRnVZMlZQZG1WeWNtbGtaVlprWVhOb1pXUmZFQlZqZFhOMGIyMVFiR0ZqWldodmJHUmxjbFJsZUhSZkVCQjBlWEJw
        Ym1kQmRIUnlhV0oxZEdWelZtRjFkR2h2Y2drSmdBOEpFQUFqQUFBQUFBQUFBQUNBQUJBQ0NJQVRJMEFBQUFBQUFBQUFDQkFCZ0FD
        QUJZQUVnQUlJQ1FpQUFJQVJnQU5mRUNReU0wVTJNek0yUWkwMVFUSTNMVFF3UWtJdFFUVTVReTAxUmtNNU9EQTRPRFUxTnpSZkVC
        Sk1ZWFZ5Wlc1MElFUjFZbVZ5ZEhKaGJtUmZFRDR4TGpBd01EQXdNQ0F3TGpBd01EQXdNQ0F3TGpBd01EQXdNQ0F4TGpBd01EQXdN
        Q0JyUTBkRGIyeHZjbE53WVdObFUxSkhRaUF4TGpBd01EQXdNTk5DUXhkRVNVNVhUbE11YTJWNWMxcE9VeTV2WW1wbFkzUnpwRVZH
        UjBpQUJvQUhnQWlBQ2FSS1MweE5nQXFBQzRBTWdBMkFEbFZYYVdSMGFGWklaV2xuYUhSUldWRllJMEJmQUFBQUFBQUFJMEJRQUFB
        QUFBQUFJMEJUZ0FBQUFBQUFJMEJEQUFBQUFBQUEwbGhaV2x0YUpHTnNZWE56Ym1GdFpWZ2tZMnhoYzNObGMxOFFFMDVUVFhWMFlX
        SnNaVVJwWTNScGIyNWhjbm1qV2x4ZFhFNVRSR2xqZEdsdmJtRnllVmhPVTA5aWFtVmpkTkpmRjJCaFYwNVRMbVJoZEdGUEVRRTRl
        MXh5ZEdZeFhHRnVjMmxjWVc1emFXTndaekV5TlRKY1kyOWpiMkZ5ZEdZeU9UQTRDbHhqYjJOdllYUmxlSFJ6WTJGc2FXNW5NRnhq
        YjJOdllYQnNZWFJtYjNKdE1IdGNabTl1ZEhSaWJGeG1NRnhtYzNkcGMzTmNabU5vWVhKelpYUXdJRWhsYkhabGRHbGpZVHQ5Q250
        Y1kyOXNiM0owWW13N1hISmxaREkxTlZ4bmNtVmxiakkxTlZ4aWJIVmxNalUxTzMwS2Uxd3FYR1Y0Y0dGdVpHVmtZMjlzYjNKMFlt
        dzdPMzBLWEhCaGNtUmNkSGcxTmpCY2RIZ3hNVEl3WEhSNE1UWTRNRngwZURJeU5EQmNkSGd5T0RBd1hIUjRNek0yTUZ4MGVETTVN
        akJjZEhnME5EZ3dYSFI0TlRBME1GeDBlRFUyTURCY2RIZzJNVFl3WEhSNE5qY3lNRnh3WVhKa2FYSnVZWFIxY21Gc1hIQmhjblJw
        WjJoMFpXNW1ZV04wYjNJd0NncGNaakJjWm5NeU5DQmNZMll3SUdGOWdCRFNXRmxqWkYxT1UwMTFkR0ZpYkdWRVlYUmhvMk5sWFZa
        T1UwUmhkR0hUUWtNWFoyaHBvS0NBRXRKWVdWeHJvbHhkMGxoWmJXNWZFQkJCUzA5MllXeEJibTV2ZEdGMGFXOXVwbTl3Y1hKelhW
        OFFFRUZMVDNaaGJFRnVibTkwWVhScGIyNWZFQnhCUzFKbFkzUmhibWQxYkdGeVUyaGhjR1ZCYm01dmRHRjBhVzl1WHhBUlFVdFRh
        R0Z3WlVGdWJtOTBZWFJwYjI1ZkVCTkJTMU4wY205clpXUkJibTV2ZEdGMGFXOXVYRUZMUVc1dWIzUmhkR2x2YmdBSUFCRUFHZ0Fr
        QUNrQU1nQTNBRWtBVEFCUkFGTUFhZ0J3QUtjQXdnRFdBT3dBL3dFWkFUZ0JUUUZiQVdJQmRRRjhBWWdCa3dHaEFhZ0J1Z0hFQWRn
        QjZnSHZBZmtDR2dJaEFqa0NUQUpUQWxRQ1ZRSlhBbGdDV2dKakFtVUNad0pvQW1vQ2N3SjBBbllDZUFKNkFud0NmZ0ovQW9BQ2dR
        S0RBb1VDaHdLdUFzTURCQU1MQXhNREhnTWpBeVVESndNcEF5c0RNQU15QXpRRE5nTTRBem9EUUFOSEEwa0RTd05VQTEwRFpnTnZB
        M1FEZndPSUE1NERvZ092QTdnRHZRUEZCUUVGQXdVSUJSWUZHZ1VoQlNnRktRVXFCU3dGTVFVMEJUa0ZUQVZUQldZRmhRV1pCYThB
        QUFBQUFBQUNBUUFBQUFBQUFBQjBBQUFBQUFBQUFBQUFBQUFBQUFBRnZBPT0pCj4+IC9TdWJ0eXBlIC9DaXJjbGUgL0YgNCA+Pgpl
        bmRvYmoKMjQgMCBvYmoKPDwgL0ZpbHRlciAvRmxhdGVEZWNvZGUgL1Jlc291cmNlcyA8PCAvQ29sb3JTcGFjZSA8PCAvQ1MxIFsg
        L0lDQ0Jhc2VkIDI1IDAgUgpdID4+ID4+IC9CQm94IFsgMCAwIDEyNCA2NCBdIC9UeXBlIC9YT2JqZWN0IC9TdWJ0eXBlIC9Gb3Jt
        IC9MZW5ndGggMTQwID4+CgpzdHJlYW0KeAFFj0sOwyAMRPc5xVwglMGOQ9acIGLRA0SVummldNPr1+TTyEIePM82rJixInowKUzx
        eeCONxK+uJVKlApufi0O7pLoJaMfM5YXaN7L2B0qWRgsD6BIoIwE1f3ox/MCs5AtTWm7Nufkm2YjNHaTBBWqXXTeZ3harsmt6Mv/
        9PESR56o/q/5B0bwK6cKZW5kc3RyZWFtCmVuZG9iagoyNSAwIG9iago8PCAvTGVuZ3RoIDI2MTIgL0FsdGVybmF0ZSAvRGV2aWNl
        UkdCIC9GaWx0ZXIgL0ZsYXRlRGVjb2RlIC9OIDMgPj4gCnN0cmVhbQp4AZ2Wd1RT2RaHz703vdASIiAl9Bp6CSDSO0gVBFGJSYBQ
        AoaEJnZEBUYUESlWZFTAAUeHImNFFAuDgmLXCfIQUMbBUURF5d2MawnvrTXz3pr9x1nf2ee319ln733XugBQ/IIEwnRYAYA0oVgU
        7uvBXBITy8T3AhgQAQ5YAcDhZmYER/hEAtT8vT2ZmahIxrP27i6AZLvbLL9QJnPW/3+RIjdDJAYACkXVNjx+JhflApRTs8UZMv8E
        yvSVKTKGMTIWoQmirCLjxK9s9qfmK7vJmJcm5KEaWc4ZvDSejLtQ3pol4aOMBKFcmCXgZ6N8B2W9VEmaAOX3KNPT+JxMADAUmV/M
        5yahbIkyRRQZ7onyAgAIlMQ5vHIOi/k5aJ4AeKZn5IoEiUliphHXmGnl6Mhm+vGzU/liMSuUw03hiHhMz/S0DI4wF4Cvb5ZFASVZ
        bZloke2tHO3tWdbmaPm/2d8eflP9Pch6+1XxJuzPnkGMnlnfbOysL70WAPYkWpsds76VVQC0bQZA5eGsT+8gAPIFALTenPMehmxe
        ksTiDCcLi+zsbHMBn2suK+g3+5+Cb8q/hjn3mcvu+1Y7phc/gSNJFTNlReWmp6ZLRMzMDA6Xz2T99xD/48A5ac3Jwyycn8AX8YXo
        VVHolAmEiWi7hTyBWJAuZAqEf9Xhfxg2JwcZfp1rFGh1XwB9hTlQuEkHyG89AEMjAyRuP3oCfetbEDEKyL68aK2Rr3OPMnr+5/of
        C1yKbuFMQSJT5vYMj2RyJaIsGaPfhGzBAhKQB3SgCjSBLjACLGANHIAzcAPeIACEgEgQA5YDLkgCaUAEskE+2AAKQTHYAXaDanAA
        1IF60AROgjZwBlwEV8ANcAsMgEdACobBSzAB3oFpCILwEBWiQaqQFqQPmULWEBtaCHlDQVA4FAPFQ4mQEJJA+dAmqBgqg6qhQ1A9
        9CN0GroIXYP6oAfQIDQG/QF9hBGYAtNhDdgAtoDZsDscCEfCy+BEeBWcBxfA2+FKuBY+DrfCF+Eb8AAshV/CkwhAyAgD0UZYCBvx
        REKQWCQBESFrkSKkAqlFmpAOpBu5jUiRceQDBoehYZgYFsYZ44dZjOFiVmHWYkow1ZhjmFZMF+Y2ZhAzgfmCpWLVsaZYJ6w/dgk2
        EZuNLcRWYI9gW7CXsQPYYew7HA7HwBniHHB+uBhcMm41rgS3D9eMu4Drww3hJvF4vCreFO+CD8Fz8GJ8Ib4Kfxx/Ht+PH8a/J5AJ
        WgRrgg8hliAkbCRUEBoI5wj9hBHCNFGBqE90IoYQecRcYimxjthBvEkcJk6TFEmGJBdSJCmZtIFUSWoiXSY9Jr0hk8k6ZEdyGFlA
        Xk+uJJ8gXyUPkj9QlCgmFE9KHEVC2U45SrlAeUB5Q6VSDahu1FiqmLqdWk+9RH1KfS9HkzOX85fjya2Tq5FrleuXeyVPlNeXd5df
        Lp8nXyF/Sv6m/LgCUcFAwVOBo7BWoUbhtMI9hUlFmqKVYohimmKJYoPiNcVRJbySgZK3Ek+pQOmw0iWlIRpC06V50ri0TbQ62mXa
        MB1HN6T705PpxfQf6L30CWUlZVvlKOUc5Rrls8pSBsIwYPgzUhmljJOMu4yP8zTmuc/jz9s2r2le/7wplfkqbip8lSKVZpUBlY+q
        TFVv1RTVnaptqk/UMGomamFq2Wr71S6rjc+nz3eez51fNP/k/IfqsLqJerj6avXD6j3qkxqaGr4aGRpVGpc0xjUZmm6ayZrlmuc0
        x7RoWgu1BFrlWue1XjCVme7MVGYls4s5oa2u7act0T6k3as9rWOos1hno06zzhNdki5bN0G3XLdTd0JPSy9YL1+vUe+hPlGfrZ+k
        v0e/W3/KwNAg2mCLQZvBqKGKob9hnmGj4WMjqpGr0SqjWqM7xjhjtnGK8T7jWyawiZ1JkkmNyU1T2NTeVGC6z7TPDGvmaCY0qzW7
        x6Kw3FlZrEbWoDnDPMh8o3mb+SsLPYtYi50W3RZfLO0sUy3rLB9ZKVkFWG206rD6w9rEmmtdY33HhmrjY7POpt3mta2pLd92v+19
        O5pdsN0Wu067z/YO9iL7JvsxBz2HeIe9DvfYdHYou4R91RHr6OG4zvGM4wcneyex00mn351ZzinODc6jCwwX8BfULRhy0XHhuBxy
        kS5kLoxfeHCh1FXbleNa6/rMTdeN53bEbcTd2D3Z/bj7Kw9LD5FHi8eUp5PnGs8LXoiXr1eRV6+3kvdi72rvpz46Pok+jT4Tvna+
        q30v+GH9Av12+t3z1/Dn+tf7TwQ4BKwJ6AqkBEYEVgc+CzIJEgV1BMPBAcG7gh8v0l8kXNQWAkL8Q3aFPAk1DF0V+nMYLiw0rCbs
        ebhVeH54dwQtYkVEQ8S7SI/I0shHi40WSxZ3RslHxUXVR01Fe0WXRUuXWCxZs+RGjFqMIKY9Fh8bFXskdnKp99LdS4fj7OIK4+4u
        M1yWs+zacrXlqcvPrpBfwVlxKh4bHx3fEP+JE8Kp5Uyu9F+5d+UE15O7h/uS58Yr543xXfhl/JEEl4SyhNFEl8RdiWNJrkkVSeMC
        T0G14HWyX/KB5KmUkJSjKTOp0anNaYS0+LTTQiVhirArXTM9J70vwzSjMEO6ymnV7lUTokDRkUwoc1lmu5iO/kz1SIwkmyWDWQuz
        arLeZ0dln8pRzBHm9OSa5G7LHcnzyft+NWY1d3Vnvnb+hvzBNe5rDq2F1q5c27lOd13BuuH1vuuPbSBtSNnwy0bLjWUb326K3tRR
        oFGwvmBos+/mxkK5QlHhvS3OWw5sxWwVbO3dZrOtatuXIl7R9WLL4oriTyXckuvfWX1X+d3M9oTtvaX2pft34HYId9zd6brzWJli
        WV7Z0K7gXa3lzPKi8re7V+y+VmFbcWAPaY9kj7QyqLK9Sq9qR9Wn6qTqgRqPmua96nu37Z3ax9vXv99tf9MBjQPFBz4eFBy8f8j3
        UGutQW3FYdzhrMPP66Lqur9nf19/RO1I8ZHPR4VHpcfCj3XVO9TXN6g3lDbCjZLGseNxx2/94PVDexOr6VAzo7n4BDghOfHix/gf
        754MPNl5in2q6Sf9n/a20FqKWqHW3NaJtqQ2aXtMe9/pgNOdHc4dLT+b/3z0jPaZmrPKZ0vPkc4VnJs5n3d+8kLGhfGLiReHOld0
        Prq05NKdrrCu3suBl69e8blyqdu9+/xVl6tnrjldO32dfb3thv2N1h67npZf7H5p6bXvbb3pcLP9luOtjr4Ffef6Xfsv3va6feWO
        /50bA4sG+u4uvnv/Xtw96X3e/dEHqQ9eP8x6OP1o/WPs46InCk8qnqo/rf3V+Ndmqb307KDXYM+ziGePhrhDL/+V+a9PwwXPqc8r
        RrRG6ketR8+M+YzderH0xfDLjJfT44W/Kf6295XRq59+d/u9Z2LJxPBr0euZP0reqL45+tb2bedk6OTTd2nvpqeK3qu+P/aB/aH7
        Y/THkensT/hPlZ+NP3d8CfzyeCZtZubf94Tz+wplbmRzdHJlYW0KZW5kb2JqCnhyZWYKMCAyNgowMDAwMDAwMDAwIDY1NTM1IGYg
        CjAwMDAwMDAwMjIgMDAwMDAgbiAKMDAwMDAwMDc2MSAwMDAwMCBuIAowMDAwMDAwMTMwIDAwMDAwIG4gCjAwMDAwMDAxOTUgMDAw
        MDAgbiAKMDAwMDAwMDM5OSAwMDAwMCBuIAowMDAwMDAxMDE1IDAwMDAwIG4gCjAwMDAwMDA5MDcgMDAwMDAgbiAKMDAwMDAwMDY5
        MSAwMDAwMCBuIAowMDAwMDAxMTYyIDAwMDAwIG4gCjAwMDAwMDEzMjYgMDAwMDAgbiAKMDAwMDAwMTY4NyAwMDAwMCBuIAowMDAw
        MDAxOTA0IDAwMDAwIG4gCjAwMDAwMDIxMDMgMDAwMDAgbiAKMDAwMDAwMjI1OSAwMDAwMCBuIAowMDAwMDAyNDA0IDAwMDAwIG4g
        CjAwMDAwMDI1OTggMDAwMDAgbiAKMDAwMDAwMzcwMSAwMDAwMCBuIAowMDAwMDAyNzM2IDAwMDAwIG4gCjAwMDAwMDI4NzkgMDAw
        MDAgbiAKMDAwMDAwMzA3MiAwMDAwMCBuIAowMDAwMDAzMjI0IDAwMDAwIG4gCjAwMDAwMDM0MTMgMDAwMDAgbiAKMDAwMDAwMzU2
        MCAwMDAwMCBuIAowMDAwMDA2NDU2IDAwMDAwIG4gCjAwMDAwMDY3ODIgMDAwMDAgbiAKCnRyYWlsZXIKPDwgL0luZm8gMjMgMCBS
        IC9JRCBbIDxmNDEwODcwNDAwMWJkMTc0OWVkN2VlMDBmNjBmYzEwMz4gPGY0MTA4NzA0MDAxYmQxNzQ5ZWQ3ZWUwMGY2MGZjMTAz
        PgpdIC9Sb290IDEgMCBSIC9TaXplIDI2ID4+IApzdGFydHhyZWYKOTQ5NgolJUVPRgo=
        """, options:.ignoreUnknownCharacters)! }
}
