import CoreGraphics
import Foundation

nonisolated struct ImageEditingStageProduct: Sendable {
    let bytes:Data?
    let element:ContentElement?
    let extraction:ImageExtractionArtifact?
}

/// Synchronous stateless adapter. The existing FoundationStageJob owns selected
/// descriptors, authentication/preflight, operation deadline, cancellation,
/// staging and cleanup; PDFEngine/RunStage own their one native lane/lifetime.
/// Only immutable bytes and T032 domain values escape this call.
nonisolated enum ImageEditingService {
    static func execute(_ request:OperationRequest,source:WorkerSourceDescriptor,bytes:Data,manifest:PageManifest,
        inspection:FoundationStageInspection,resources:[SelectedImageResource]=[],extractionDestinationID:UUID?=nil,
        consent:SignatureInvalidationConsent?=nil,safePoint:() throws -> Void,
        nativeEntered:(() -> Void)?=nil,nativeDrained:(() -> Void)?=nil,
        captureCandidate:((Data) -> Void)?=nil, rawConservationLoss:Int=0) throws -> ImageEditingStageProduct {
        dispatchPrecondition(condition:.onQueue(NativeExecutionLane.queue))
        return try autoreleasepool {
            try safePoint();try request.validate();_ = try manifest.validated()
            guard source.operationID==request.operationID,source.sessionID==request.sessionID,
                  source.revision.revisionID==request.expectedRevisionID,inspection.source==source else { throw OperationError(code:.revisionConflict) }
            guard !bytes.isEmpty,Int64(bytes.count)==source.byteCount,source.identity.contentHash==source.revision.contentHash,
                  T034Observation.hash(bytes)==source.revision.contentHash else { throw OperationError(code:.sourceChanged) }
            guard inspection.pageCount==manifest.pageIDs.count,(1...1000).contains(inspection.pageCount),
                  case .content(let command)=request.command else { throw OperationError(code:.unsupportedContent) }
            try command.validate()
            let pageID:PageID,token:SelectionToken?,action:PermissionAction?
            switch command {
            case .hitTest(let page,_): pageID=page;token=nil;action=nil
            case .addImage(let page,_,_): pageID=page;token=nil;action = .edit
            case .replaceImage(let t,_),.cropImage(let t,_),.rotateImage(let t,_),.moveImage(let t,_),.removeElement(let t):
                pageID=t.pageID;token=t;action = .edit
            case .extractImage(let t): pageID=t.pageID;token=t;action = .extract
            default: throw OperationError(code:.unsupportedContent)
            }
            guard let page=manifest.pageIDs.firstIndex(of:pageID) else { throw OperationError(code:.revisionConflict) }
            if let action {
                try PermissionAuthorizer.authorize(action,request:request,source:source,inspection:inspection.policy,consent:consent)
                if action == .edit {
                    guard inspection.certificationPermissions.allSatisfy({$0==0}) else { throw OperationError(code:.permissionDenied) }
                }
            } else { guard consent==nil,!inspection.permissions.locked else { throw OperationError(code:.permissionDenied) } }
            if case .extractImage=command {
                guard extractionDestinationID != nil,resources.isEmpty else { throw OperationError(code:.permissionDenied) }
            } else { guard extractionDestinationID==nil else { throw OperationError(code:.unsupportedContent) } }
            // Protection-preserving serialization of encrypted images is not
            // qualified here. Authored denials were enforced ABOVE this profile gate.
            guard !inspection.permissions.encrypted else { throw OperationError(code:.unsupportedContent) }
            guard resources.count<=1 else { throw OperationError(code:.resourceLimit) }
            let needed:UUID?
            switch command { case .addImage(_,_,let id),.replaceImage(_,let id):needed=id;default:needed=nil }
            guard resources.map(\.resourceID) == (needed.map({[$0]}) ?? []) else { throw OperationError(code:.permissionDenied) }
            let resourcePixels=try resources.first.map { try T034Raster.decode($0.bytes,format:$0.format,width:$0.pixelWidth,height:$0.pixelHeight,requireQualifiedJPEG:true) }
            try safePoint()
            if action == .edit {
                guard let provider=CGDataProvider(data:bytes as CFData),let document=CGPDFDocument(provider),
                      let selectedPage=document.page(at:page+1) else { throw OperationError(code:.invalidPDF) }
                _ = try T033ContentObserver.content(selectedPage,requireTransportKeys:true)
            }
            let before=try T034Observation.observe(bytes,selectedPage:page,safePoint:safePoint)
            let context=SelectionContext(sessionID:request.sessionID,revisionID:request.expectedRevisionID,
                pages:manifest.pageIDs.map { PageContentIdentity(pageID:$0,contentFingerprint:pageFingerprint(source,$0)) })
            let selected:T034ObservedImage?
            if let token {
                try ContentSelector(token:token).validate(in:context)
                let matches=try before.images.filter { try element($0,page:page,pageID:pageID,source:source,permissions:inspection.permissions).token==token }
                guard matches.count==1 else { throw OperationError(code:.revisionConflict) };selected=matches[0]
            } else { selected=nil }
            if case .hitTest(_,let point)=command {
                let g=before.pages[page].geometry // crop geometry second box
                guard point.x>=g[4],point.y>=g[5],point.x<=g[4]+g[6],point.y<=g[5]+g[7] else { throw OperationError(code:.unsupportedContent) }
                guard let hit=try before.images.reversed().first(where:{try $0.contains(point)}) else { throw OperationError(code:.unsupportedContent) }
                let value=try element(hit,page:page,pageID:pageID,source:source,permissions:inspection.permissions)
                try safePoint();return ImageEditingStageProduct(bytes:nil,element:value,extraction:nil)
            }
            if case .extractImage=command {
                guard let selected,let destination=extractionDestinationID else { throw OperationError(code:.revisionConflict) }
                let format:ImageArtifactFormat=selected.jpeg ? .jpeg:.png
                let output=try selected.jpeg ? selected.payload:T034Raster.png(selected.pixels())
                guard try T034Raster.decode(output,format:format,width:selected.width,height:selected.height)==selected.pixels() else {
                    throw OperationError(code:.verificationFailed)
                }
                let artifact=try ImageExtractionArtifact(destinationSelectionID:destination,format:format,pixelWidth:selected.width,pixelHeight:selected.height,
                    byteCount:output.count,sha256:T034Observation.hash(output))
                try safePoint();return ImageEditingStageProduct(bytes:output,element:nil,extraction:artifact)
            }
            var packet:[String:Any] = ["page":page,"index":selected?.objectIndex ?? before.layers.count]
            if let selected {
                packet["beforeMatrix"]=selected.matrix.v;packet["sourceBytes"]=selected.payload;packet["sourceJPEG"]=selected.jpeg
                packet["sourceWidth"]=selected.width;packet["sourceHeight"]=selected.height
            }
            let matrix:T034Matrix,crop:PDFRect,pixels:T034Raster.Pixels?,originalJPEG:Data?,unchanged:T034PDFValue?,removing:Bool
            switch command {
            case .addImage(_,let bounds,_):
                matrix=try T034Matrix.bounds(bounds);crop=T034Observation.unit;pixels=resourcePixels;originalJPEG=resources.first?.format == .jpeg ? resources.first?.bytes:nil
                unchanged=nil;removing=false;packet["mode"]="add"
            case .replaceImage:
                guard let selected else { throw OperationError(code:.revisionConflict) }
                matrix=selected.matrix;crop=selected.crop;pixels=resourcePixels;originalJPEG=resources.first?.format == .jpeg ? resources.first?.bytes:nil
                unchanged=nil;removing=false;packet["mode"]="replace"
            case .cropImage(_,let value):
                guard let selected else { throw OperationError(code:.revisionConflict) };try T034Observation.validateCrop(value)
                matrix=selected.matrix;crop=value;pixels=try selected.pixels();originalJPEG=selected.jpeg ? selected.payload:nil
                unchanged=nil;removing=false;packet["mode"]="crop"
            case .moveImage(_,let bounds):
                guard let selected else { throw OperationError(code:.revisionConflict) }
                crop=selected.crop
                // The requested move quad is the visible cropped rectangle.
                // Undo intrinsic crop normalization before placing that quad.
                let unCrop=try T034Matrix([1/crop.width,0,0,1/crop.height,-crop.x/crop.width,-crop.y/crop.height])
                matrix=try T034Matrix.bounds(bounds).concatenating(unCrop)
                pixels=try selected.pixels();originalJPEG=selected.jpeg ? selected.payload:nil
                unchanged=selected.graph;removing=false;packet["mode"]="transform"
            case .rotateImage(_,let degrees):
                guard let selected else { throw OperationError(code:.revisionConflict) }
                // Positive is CCW in unrotated lower-left PDF user space. Quarter
                // turns use exact coefficients, about full intrinsic image center.
                let c:Double=degrees==180 ? -1:0,s:Double=degrees==90 ? 1:(degrees==270 ? -1:0)
                let center=selected.matrix.point(0.5,0.5)
                let rotation=try T034Matrix([c,s,-s,c,center.x-c*center.x+s*center.y,center.y-s*center.x-c*center.y])
                matrix=try rotation.concatenating(selected.matrix);crop=selected.crop;pixels=try selected.pixels();originalJPEG=selected.jpeg ? selected.payload:nil
                unchanged=selected.graph;removing=false;packet["mode"]="transform"
            case .removeElement:
                guard let selected else { throw OperationError(code:.revisionConflict) }
                matrix=selected.matrix;crop=selected.crop;pixels=nil;originalJPEG=nil;unchanged=nil;removing=true;packet["mode"]="remove"
            default: throw OperationError(code:.unsupportedContent)
            }
            packet["matrix"]=matrix.v;packet["crop"]=[crop.x,crop.y,crop.width,crop.height]
            if let pixels {
                packet["width"]=pixels.width;packet["height"]=pixels.height;packet["pixels"]=pixels.bgra
                if let originalJPEG {packet["jpeg"]=originalJPEG}
            }
            try safePoint()
            let facts=try LDUPdfNativeStage.inspect(bytes,password:nil)
            let output:Data
            var checkpointFailure: (any Error)?
            do {
                output = try withoutActuallyEscaping(safePoint) { check in
                    let checkpoint = { do { try check(); return true } catch { checkpointFailure = error; return false } }
                #if DEBUG
                if let nativeEntered {
                    return try LDUPdfNativeStage.editImageCheckedForQualification(bytes,expectedFacts:facts,packet:packet,loss:rawConservationLoss,safePoint:checkpoint,entered:nativeEntered)
                } else { return try LDUPdfNativeStage.editImageChecked(bytes,expectedFacts:facts,packet:packet,safePoint:checkpoint) }
                #else
                return try LDUPdfNativeStage.editImageChecked(bytes,expectedFacts:facts,packet:packet,safePoint:checkpoint)
                #endif
                }
                if let checkpointFailure { throw checkpointFailure }
                nativeDrained?()
            }
            catch {
                if let checkpointFailure { throw checkpointFailure }
                switch (error as NSError).code {
                case 3:throw OperationError(code:.cancelled)
                case 2:throw OperationError(code:.resourceLimit)
                case 5:throw OperationError(code:.unsupportedContent)
                case 8:throw OperationError(code:.permissionDenied)
                case 9:throw OperationError(code:.fidelityRequiresReview)
                case 10:throw OperationError(code:.revisionConflict)
                default:throw OperationError(code:.verificationFailed)
                }
            }
            captureCandidate?(output) // bounded private diagnosis only; never a success signal
            try safePoint()
            let after:T034Observation.Document
            do { after=try T034Observation.observe(output,selectedPage:page,safePoint:safePoint) }
            catch let failure as OperationError {
                if failure.code == .resourceLimit || failure.code == .cancelled { throw failure }
                throw OperationError(code:.fidelityRequiresReview)
            }
            let expected=try pixels.map { value in
                try T034Observation.validateCrop(crop)
                return T034ExpectedImage(matrix:matrix,crop:crop,pixels:value,originalJPEG:originalJPEG,unchangedGraph:unchanged)
            }
            try ImageEditingVerifier.verify(before,after,page:page,selected:selected?.index,expected:expected,removing:removing)
            try safePoint();return ImageEditingStageProduct(bytes:output,element:nil,extraction:nil)
        }
    }
    private static func pageFingerprint(_ source:WorkerSourceDescriptor,_ page:PageID) -> String {
        T034Observation.hash(Data((source.revision.contentHash+":"+source.sessionID.rawValue.uuidString+":"+source.revision.revisionID.rawValue.uuidString+":"+page.rawValue.uuidString).utf8))
    }
    private static func uuid(_ text:String) throws -> UUID {
        let h=Array(T034Observation.hash(Data(text.utf8)))
        let formatted=String(h[0..<8])+"-"+String(h[8..<12])+"-"+String(h[12..<16])+"-"+String(h[16..<20])+"-"+String(h[20..<32])
        guard let id=UUID(uuidString:formatted) else { throw OperationError(code:.verificationFailed) };return id
    }
    private static func element(_ image:T034ObservedImage,page:Int,pageID:PageID,source:WorkerSourceDescriptor,permissions:PermissionSnapshot) throws -> ContentElement {
        let crop=image.crop
        let facts=image.matrix.v.map { String($0) }.joined(separator:",")+":\(crop.x),\(crop.y),\(crop.width),\(crop.height):"+image.resourceDigest
        let digest=T034Observation.hash(Data(facts.utf8))
        let locator="t034-image-v1:\(page):\(image.index):"+digest
        let token=SelectionToken(sessionID:source.sessionID,revisionID:source.revision.revisionID,pageID:pageID,engineObjectLocator:locator,
            boundingQuads:[image.matrix.quad(crop)],contentFingerprint:pageFingerprint(source,pageID))
        let descriptor=try ImageOccurrenceDescriptor(occurrenceID:uuid("occurrence:"+source.revision.contentHash+":"+locator),
            resourceID:uuid("resource:"+source.revision.contentHash+":"+image.resourceDigest),pixelWidth:image.width,pixelHeight:image.height,
            pixelFormat:image.gray ? .gray8:.rgb8,crop:crop)
        let m=image.matrix.v
        return try ContentElement(selector:ContentSelector(token:token),kind:.image,bounds:T034Matrix.identity.quad(crop),
            transform:ContentTransformValue(a:m[0],b:m[1],c:m[2],d:m[3],tx:m[4],ty:m[5]),payload:.image(descriptor:descriptor),
            editability:ContentEditability(editable:permissions.canEdit,reason:permissions.canEdit ? nil:"Editing is not permitted.",requiredPermissions:[.edit]))
    }
}
