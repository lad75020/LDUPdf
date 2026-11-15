import Foundation

nonisolated struct T034ExpectedImage {
    let matrix:T034Matrix, crop:PDFRect
    let pixels:T034Raster.Pixels
    let originalJPEG:Data?
    let unchangedGraph:T034PDFValue?
}

/// Independent of the producer's return flags and PDFium self-reopen. Compares
/// exact retained Core Graphics graphs plus actual content invocation sequence.
/// No unrelated drift is repaired/normalized/accepted by a raster-only test.
nonisolated enum ImageEditingVerifier {
    static func verify(_ before:T034Observation.Document,_ after:T034Observation.Document,
        page:Int,selected:Int?,expected:T034ExpectedImage?,removing:Bool) throws {
        func require(_ condition:Bool) throws { guard condition else { throw OperationError(code:.fidelityRequiresReview) } }
        guard before.pages.indices.contains(page),selected.map({before.images.indices.contains($0)}) ?? true else {
            throw OperationError(code:.revisionConflict)
        }
        try require(before.catalog==after.catalog && before.info==after.info && before.pages.count==after.pages.count)
        var layers=before.layers
        if let selected {
            let objectIndex=before.images[selected].objectIndex
            try require(layers.indices.contains(objectIndex) && layers[objectIndex] == .image)
            if removing { layers.remove(at:objectIndex) }
        } else { layers.append(.image) }
        try require(layers == after.layers)
        for i in before.pages.indices {
            let a=before.pages[i],b=after.pages[i]
            try require(a.attributes==b.attributes && a.geometry==b.geometry && a.inheritance==b.inheritance)
            if i != page { try require(a.resources==b.resources && a.contents==b.contents); continue }
            // Retained named entries remain exact. The exclusively selected
            // XObject binding may change/disappear; the selected-image proof
            // below still verifies its replacement/removal. Shared bindings and
            // unused/unselected entries cannot use this exception.
            try require(Set(a.resources.keys).subtracting(["XObject","ExtGState"]) == Set(b.resources.keys).subtracting(["XObject","ExtGState"]))
            for (key,value) in a.resources where key != "XObject" && key != "ExtGState" { try require(value==b.resources[key]) }
            func entries(_ value:T034PDFValue?) throws -> [String:T034PDFValue] {
                guard let value else { return [:] }
                guard case .dictionary(let entries)=value else { throw OperationError(code:.unsupportedContent) }; return entries
            }
            let oldGraphics=try entries(a.resources["ExtGState"]),newGraphics=try entries(b.resources["ExtGState"])
            for (key,value) in oldGraphics { try require(newGraphics[key]==value) }
            for key in Set(newGraphics.keys).subtracting(oldGraphics.keys) {
                try require(after.images.contains(where:{$0.defaultGraphicsNames.contains(key)}) && T034Observation.isDefaultGraphics(newGraphics[key]!))
            }
            let old=try entries(a.resources["XObject"]),new=try entries(b.resources["XObject"])
            let exclusiveSelectedName = selected.map { before.images[$0].resourceName }.flatMap { name in
                before.images.filter({$0.resourceName==name}).count==1 ? name:nil
            }
            for (key,value) in old where key != exclusiveSelectedName { try require(new[key]==value) }
            let additions=Set(new.keys).subtracting(old.keys)
            try require(additions.isSubset(of:Set(after.images.map(\.resourceName))))
        }
        let delta = selected == nil ? 1 : (removing ? -1 : 0)
        try require(after.images.count==before.images.count+delta)
        var destination=0
        for (i,image) in before.images.enumerated() {
            if i==selected {
                if !removing {
                    guard let expected else { throw OperationError(code:.verificationFailed) }
                    try selectedImage(after.images[destination],expected:expected); destination += 1
                }
            } else {
                let saved=after.images[destination]
                try require(image.matrix==saved.matrix && image.crop==saved.crop && image.width==saved.width && image.height==saved.height &&
                    image.gray==saved.gray && image.jpeg==saved.jpeg && image.payload==saved.payload && image.graph==saved.graph)
                destination += 1
            }
        }
        if selected==nil {
            guard let expected else { throw OperationError(code:.verificationFailed) }
            try selectedImage(after.images[destination],expected:expected)
        }
    }
    private static func selectedImage(_ image:T034ObservedImage,expected:T034ExpectedImage) throws {
        guard image.matrix.near(expected.matrix),near(image.crop,expected.crop),
              image.width==expected.pixels.width,image.height==expected.pixels.height,
              try image.pixels()==expected.pixels else { throw OperationError(code:.verificationFailed) }
        if let jpeg=expected.originalJPEG {
            guard image.jpeg,image.payload==jpeg else { throw OperationError(code:.fidelityRequiresReview) }
        }
        if let graph=expected.unchangedGraph {
            guard image.graph==graph else { throw OperationError(code:.fidelityRequiresReview) }
        }
    }
    static func near(_ a:PDFRect,_ b:PDFRect) -> Bool {
        zip([a.x,a.y,a.width,a.height],[b.x,b.y,b.width,b.height]).allSatisfy { abs($0-$1)<=0.000001 }
    }
}
