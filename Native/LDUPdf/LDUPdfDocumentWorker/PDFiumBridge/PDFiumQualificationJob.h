#pragma once

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import "../StructuralPDFAdapter/SelectedAppearanceStructural.h"
#import "../EngineAdapter/TextEditingSupport/T033TextNative.h"
#import "../EngineAdapter/PageTransformNative.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, LDUPdfApplyInventoryError) {
    LDUPdfApplyInventoryErrorUnverifiedRelationship = 10
};

#if DEBUG
/// Inert development declaration. Implemented ONLY by the test compilation TU,
/// never by the app/worker. Fixed owned Head21 inputs; no wire representation.
typedef NS_ENUM(NSInteger, LDUPdfHead21JoinQualificationMode) {
    LDUPdfHead21JoinQualificationModePositive = 0,
    LDUPdfHead21JoinQualificationModeSelectedCopy = 1,
    LDUPdfHead21JoinQualificationModeSerializedWrite = 2
};
@interface LDUPdfHead21JoinQualification : NSObject
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
/// Receipt only: output is present solely when the normal bridge returns it.
/// Fault receipts retain the real refusal code/line and constructor witnesses.
+ (NSDictionary<NSString *, id> *)runSource:(NSData *)source candidate:(NSData *)candidate
    mode:(LDUPdfHead21JoinQualificationMode)mode NS_SWIFT_NAME(run(_:candidate:mode:));
@end
#endif

/// Ephemeral private observation of genuine PDFKit memory bytes. No public
/// initializer, wire representation, persistence, document authority or token.
@interface LDUPdfSDKLinkIDs : NSObject
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

/// Immutable component-local intent from validated operation/public producer.
/// Never decoded from XPC, persisted, or accepted as appearance evidence.
typedef NS_ENUM(NSInteger, LDUPdfSDKReviewMetadataKind) {
    LDUPdfSDKReviewMetadataKindInkOpacity = 1,
    LDUPdfSDKReviewMetadataKindTypedText = 2,
    LDUPdfSDKReviewMetadataKindBoxGeometry = 3,
    LDUPdfSDKReviewMetadataKindPracticalText = 4,
    LDUPdfSDKReviewMetadataKindLineGeometry = 5,
    LDUPdfSDKReviewMetadataKindTextBox = 6,
    LDUPdfSDKReviewMetadataKindOrdinaryText = 7
};
@interface LDUPdfSDKReviewMetadata : NSObject
@property(nonatomic, readonly) LDUPdfSDKReviewMetadataKind kind;
@property(nonatomic, readonly) double opacity;
@property(nonatomic, copy, readonly, nullable) NSString *text;
@property(nonatomic, copy, readonly, nullable) NSString *fontName;
@property(nonatomic, readonly) double fontSize;
/// New single-line producer fact, captured before SDK serialization. Nil is legacy.
@property(nonatomic, copy, readonly, nullable) NSString *producerAuthor;
/// Closed, immutable new-box intent. Flat finite scalar copies; never AP bytes.
@property(nonatomic, copy, readonly, nullable) NSString *shapeKind;
@property(nonatomic, copy, readonly, nullable) NSArray<NSNumber *> *shapePoints;
@property(nonatomic, copy, readonly, nullable) NSArray<NSNumber *> *shapeColor;
@property(nonatomic, readonly) double shapeWidth;
/// Closed practical text facts from a fresh, already selected public Helvetica.
/// Ordered tables: head,hhea,maxp,cmap,glyf,hmtx,loca,cvt ,fpgm,prep,name,post,Zapf.
@property(nonatomic, copy, readonly, nullable) NSArray<NSData *> *trustedTables;
/// x,y,width,height. Glyph stride8: originalGID,MacRoman,start,end,x,y,advanceX,advanceY.
@property(nonatomic, copy, readonly, nullable) NSArray<NSNumber *> *textBounds;
@property(nonatomic, copy, readonly, nullable) NSArray<NSNumber *> *glyphLayout;
@property(nonatomic, copy, readonly, nullable) NSString *ordinaryKind;
@property(nonatomic, copy, readonly, nullable) NSArray<NSNumber *> *callout;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
- (instancetype)initWithInkOpacity:(double)opacity NS_SWIFT_NAME(init(inkOpacity:));
- (instancetype)initWithText:(NSString *)text fontName:(NSString *)fontName fontSize:(double)fontSize
    NS_SWIFT_NAME(init(text:fontName:fontSize:));
- (instancetype)initWithSingleLineText:(NSString *)text fontName:(NSString *)fontName fontSize:(double)fontSize
    producerAuthor:(NSString *)producerAuthor NS_SWIFT_NAME(init(singleLineText:fontName:fontSize:producerAuthor:));
- (instancetype)initWithBoxKind:(NSString *)kind points:(NSArray<NSNumber *> *)points
    color:(NSArray<NSNumber *> *)color width:(double)width producerAuthor:(NSString *)producerAuthor
    NS_SWIFT_NAME(init(boxKind:points:color:width:producerAuthor:));
- (instancetype)initWithPracticalText:(NSString *)text fontSize:(double)size bounds:(NSArray<NSNumber *> *)bounds
    producerAuthor:(NSString *)author trustedTables:(NSArray<NSData *> *)tables glyphLayout:(NSArray<NSNumber *> *)layout
    NS_SWIFT_NAME(init(practicalText:fontSize:bounds:producerAuthor:trustedTables:glyphLayout:));
- (instancetype)initWithTextBoxText:(NSString *)text bounds:(NSArray<NSNumber *> *)bounds
    producerAuthor:(NSString *)author trustedTables:(NSArray<NSData *> *)tables glyphLayout:(NSArray<NSNumber *> *)layout
    NS_SWIFT_NAME(init(textBoxText:bounds:producerAuthor:trustedTables:glyphLayout:));
- (instancetype)initWithOrdinaryText:(NSString *)text kind:(NSString *)kind bounds:(NSArray<NSNumber *> *)bounds
    author:(NSString *)author callout:(NSArray<NSNumber *> *)callout trustedTables:(NSArray<NSData *> *)tables
    glyphPairs:(NSArray<NSNumber *> *)pairs NS_SWIFT_NAME(init(ordinaryText:kind:bounds:author:callout:trustedTables:glyphPairs:));
@end

/// Call-local observation of the actual selected SDK serialization. Never a wire
/// value or grant. Source bytes, generated bytes and selection are inseparable.
@interface LDUPdfSDKReviewObservation : NSObject
@property(nonatomic, readonly) BOOL ordinaryAppearance;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end
@interface LDUPdfSDKInkObservation : NSObject
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

/// Synchronous, one-attempt public-C-API qualification prototype.
/// Each run attempt consumes the job, including invalid or cancelled attempts.
/// Swift uses the standard Objective-C NSError import convention; no custom name.
@interface LDUPdfPDFiumQualificationJob : NSObject

/// Thread-safe and cooperative. An in-flight native call cannot be interrupted.
/// Cancellation and result publication race atomically; completion wins once
/// the result has been published internally. Cancellation is otherwise sticky.
- (void)cancel;
#if DEBUG
/// Deterministic fault-injection barrier after real PDFium load/text/render calls.
/// Only the development qualification harness may arm/release it.
- (void)pauseAfterRenderForQualification;
- (BOOL)hasReachedQualificationCheckpoint;
- (void)releaseQualificationCheckpoint;
#endif

/// Limits: input 16 MiB, 1...1000 pages, output 32 MiB, first-page raster 512x512.
/// Returns nil on failure, with domain LDUPdf.Qualification and code:
/// 1 invalidPDF, 2 resourceLimit, 3 cancelled, 4 verificationFailed,
/// 5 unsupportedContent. Error descriptions contain no input text or paths.
/// Success keys: outputPDF (NSData), pageCount, importedPages, textCharacters
/// (input page 0, including PDFium-generated characters), maxActiveNativeCalls
/// (process maximum for calls through this prototype), lifecycleBalanced
/// (BOOL NSNumber describing this run's ownership/init/teardown accounting).
/// Output requires independent verification by the parent; this job does not
/// reopen it or claim that the content guards constitute a hostile-PDF parser.
/// These limits do not bound PDFium's internal decoded memory or execution time.
- (nullable NSDictionary<NSString *, id> *)runWithPDFData:(NSData *)data
                                                 error:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END

/// Production foundation bridge. All calls are synchronous on NativeExecutionLane.
/// Passwords are transient; reports contain only bounded facts and exact output bytes.
NS_ASSUME_NONNULL_BEGIN
@interface LDUPdfNativeStage : NSObject
/// Raw authored bytes, before independent Swift verification; not a stage receipt.
+ (nullable NSArray<NSData *> *)transformPages:(NSArray<LDUPdfPageInput *> *)inputs plans:(NSArray<LDUPdfPagePlan *> *)plans
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(transformPages(_:plans:safePoint:));
/// Explicit T048 production conservation, inside the same RunStage invocation.
/// Still requires the unchanged independent final verifier before stage success.
+ (nullable NSArray<NSData *> *)transformPagesConserving:(NSArray<LDUPdfPageInput *> *)inputs plans:(NSArray<LDUPdfPagePlan *> *)plans
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(transformPagesConserving(_:plans:safePoint:));
+ (nullable NSDictionary<NSString *, id> *)inspectPDF:(NSData *)data password:(nullable NSString *)password
    error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(inspect(_:password:));
+ (nullable NSData *)rewritePDF:(NSData *)data password:(nullable NSString *)password
    expectedFacts:(NSDictionary<NSString *, id> *)facts indices:(NSArray<NSNumber *> *)indices
    error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(rewrite(_:password:expectedFacts:indices:));
/// Borrowed helpers execute only inside the existing RunStage native owner.
+ (nullable NSDictionary<NSString *, id> *)inspectTextPDF:(NSData *)data
    expectedFacts:(NSDictionary<NSString *, id> *)facts pageIndex:(NSInteger)page
    binding:(NSString *)binding hit:(nullable NSArray<NSNumber *> *)hit
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint
    error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(inspectText(_:expectedFacts:pageIndex:binding:hit:safePoint:));
+ (nullable NSData *)editTextPDF:(NSData *)data
    expectedFacts:(NSDictionary<NSString *, id> *)facts pageIndex:(NSInteger)page
    binding:(NSString *)binding command:(NSDictionary<NSString *, id> *)command
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint
    error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(editText(_:expectedFacts:pageIndex:binding:command:safePoint:));
+ (nullable NSData *)editImagePDF:(NSData *)data
    expectedFacts:(NSDictionary<NSString *, id> *)facts packet:(NSDictionary<NSString *, id> *)packet
    error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(editImage(_:expectedFacts:packet:));
+ (nullable NSData *)editImageCheckedPDF:(NSData *)data expectedFacts:(NSDictionary *)facts packet:(NSDictionary *)packet
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(editImageChecked(_:expectedFacts:packet:safePoint:));
+ (nullable NSDictionary<NSString *, id> *)presentationObjectsPDF:(NSData *)data
    error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(presentationObjects(_:));
+ (nullable NSData *)presentationRewritePDF:(NSData *)data
    expectedFacts:(NSDictionary<NSString *, id> *)facts plan:(NSDictionary<NSString *, id> *)plan
    error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(presentationRewrite(_:expectedFacts:plan:));
+ (nullable NSData *)presentationRewriteCheckedPDF:(NSData *)data expectedFacts:(NSDictionary *)facts plan:(NSDictionary *)plan
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(presentationRewriteChecked(_:expectedFacts:plan:safePoint:));
/// Closed T035/T036 memory-only operations, under the SAME RunStage owner.
/// Bounded typed web-Link commands; URI is already admitted by Swift.
+ (nullable NSData *)authorURIPDF:(NSData *)data expectedFacts:(NSDictionary *)facts
    page:(NSInteger)page annotationIndex:(NSInteger)index uri:(NSString *)uri bounds:(NSArray<NSNumber *> *)bounds
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(authorURI(_:expectedFacts:page:annotationIndex:uri:bounds:safePoint:));
+ (nullable NSData *)removeWebLinkPDF:(NSData *)data expectedFacts:(NSDictionary *)facts
    page:(NSInteger)page annotationIndex:(NSInteger)index bounds:(NSArray<NSNumber *> *)bounds
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(removeWebLink(_:expectedFacts:page:annotationIndex:bounds:safePoint:));
/// Closed selected FileAttachment removal; identity is observed from the bound
/// original inventory, never a generic deletion selector or wire payload.
+ (nullable NSData *)removeAttachmentPDF:(NSData *)data expectedFacts:(NSDictionary *)facts
    page:(NSInteger)page annotationIndex:(NSInteger)index annotationObject:(NSInteger)object
    annotationGeneration:(NSInteger)generation bounds:(NSArray<NSNumber *> *)bounds
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(removeAttachment(_:expectedFacts:page:annotationIndex:annotationObject:annotationGeneration:bounds:safePoint:));
+ (nullable NSData *)authorFitPDF:(NSData *)data expectedFacts:(NSDictionary *)facts
    page:(NSInteger)page annotationIndex:(NSInteger)index targetPage:(NSInteger)target bounds:(NSArray<NSNumber *> *)bounds
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(authorFit(_:expectedFacts:page:annotationIndex:targetPage:bounds:safePoint:));
+ (nullable NSData *)authorXYZPDF:(NSData *)data expectedFacts:(NSDictionary *)facts
    page:(NSInteger)page annotationIndex:(NSInteger)index targetPage:(NSInteger)target bounds:(NSArray<NSNumber *> *)bounds point:(NSArray<NSNumber *> *)point
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(authorXYZ(_:expectedFacts:page:annotationIndex:targetPage:bounds:point:safePoint:));
+ (nullable NSData *)authorAttachmentPDF:(NSData *)data expectedFacts:(NSDictionary *)facts
    page:(NSInteger)page fileName:(NSString *)name payload:(NSData *)payload bounds:(NSArray<NSNumber *> *)bounds
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(authorAttachment(_:expectedFacts:page:fileName:payload:bounds:safePoint:));
/// Original-only T043 bridge. Selection rows are observed source facts (see
/// SelectedAppearanceStructural.h), never wire authority or SDK payload.
+ (nullable NSData *)mutateCommentsPDF:(NSData *)source selection:(NSArray<NSArray *> *)selection
    visible:(nullable NSNumber *)visible safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint
    error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(mutateComments(_:selection:visible:safePoint:));
+ (nullable NSData *)authorInfoPDF:(NSData *)data expectedFacts:(NSDictionary *)facts
    title:(nullable NSString *)title author:(nullable NSString *)author subject:(nullable NSString *)subject keywords:(nullable NSArray<NSString *> *)keywords
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(authorInfo(_:expectedFacts:title:author:subject:keywords:safePoint:));
+ (nullable LDUPdfSDKReviewObservation *)observeSDKReviewPDF:(NSData *)data candidate:(NSData *)candidate
    page:(NSInteger)page annotationID:(NSString *)annotationID subtype:(NSString *)subtype bounds:(NSArray<NSNumber *> *)bounds metadata:(nullable LDUPdfSDKReviewMetadata *)metadata
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(observeSDKReview(_:candidate:page:annotationID:subtype:bounds:metadata:safePoint:));
+ (BOOL)verifyReviewFont:(NSData *)subset trustedTables:(NSArray<NSData *> *)tables usedGlyphs:(NSArray<NSNumber *> *)pairs
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(verifyReviewFont(_:trustedTables:usedGlyphs:safePoint:));
+ (BOOL)verifyPracticalReview:(NSData *)bytes page:(NSInteger)page annotationIndex:(NSInteger)index
    annotationID:(NSString *)identity metadata:(LDUPdfSDKReviewMetadata *)metadata
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(verifyPracticalReview(_:page:annotationIndex:annotationID:metadata:safePoint:));
+ (BOOL)verifyOrdinaryReview:(NSData *)bytes page:(NSInteger)page annotationIndex:(NSInteger)index
    annotationID:(NSString *)identity metadata:(LDUPdfSDKReviewMetadata *)metadata
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(verifyOrdinaryReview(_:page:annotationIndex:annotationID:metadata:safePoint:));
+ (nullable NSData *)applySDKReviewPDF:(NSData *)data expectedFacts:(NSDictionary *)facts candidate:(NSData *)candidate
    observation:(LDUPdfSDKReviewObservation *)observation page:(NSInteger)page annotationID:(NSString *)annotationID
    subtype:(NSString *)subtype bounds:(NSArray<NSNumber *> *)bounds metadata:(nullable LDUPdfSDKReviewMetadata *)metadata
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(applySDKReview(_:expectedFacts:candidate:observation:page:annotationID:subtype:bounds:metadata:safePoint:));
+ (nullable NSData *)authorReviewAttachmentPDF:(NSData *)data expectedFacts:(NSDictionary *)facts
    page:(NSInteger)page annotationID:(NSString *)annotationID fileName:(NSString *)name payload:(NSData *)payload bounds:(NSArray<NSNumber *> *)bounds
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(authorReviewAttachment(_:expectedFacts:page:annotationID:fileName:payload:bounds:safePoint:));
/// Read-only isolated normal appearance carrier for independent CG rendering.
/// No SDK annotation draw(), page content, candidate root or trailer is copied.
+ (nullable NSData *)reviewAppearancePDF:(NSData *)data expectedFacts:(NSDictionary *)facts
    page:(NSInteger)page annotationID:(NSString *)annotationID
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(reviewAppearance(_:expectedFacts:page:annotationID:safePoint:));
+ (nullable NSData *)reviewAppearanceIndexPDF:(NSData *)data expectedFacts:(NSDictionary *)facts
    page:(NSInteger)page annotationIndex:(NSInteger)index
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(reviewAppearance(_:expectedFacts:page:annotationIndex:safePoint:));
/// Independent saved-AP text consumer; returns painted glyph Unicode only.
/// Non-whitespace glyph boxes must fit the isolated carrier page. Readback only.
+ (nullable NSString *)reviewAppearanceTextPDF:(NSData *)data expectedFacts:(NSDictionary *)facts
    page:(NSInteger)page annotationIndex:(NSInteger)index
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(reviewAppearanceText(_:expectedFacts:page:annotationIndex:safePoint:));
+ (nullable LDUPdfSDKInkObservation *)observeSDKInkErasePDF:(NSData *)data candidate:(NSData *)candidate
    page:(NSInteger)page annotationIndices:(NSArray<NSNumber *> *)indices path:(NSArray<NSArray<NSNumber *> *> *)path radius:(double)radius
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(observeSDKInkErase(_:candidate:page:annotationIndices:path:radius:safePoint:));
+ (nullable NSData *)applySDKInkErasePDF:(NSData *)data expectedFacts:(NSDictionary *)facts candidate:(NSData *)candidate
    observation:(LDUPdfSDKInkObservation *)observation page:(NSInteger)page annotationIndices:(NSArray<NSNumber *> *)indices
    path:(NSArray<NSArray<NSNumber *> *> *)path radius:(double)radius
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(applySDKInkErase(_:expectedFacts:candidate:observation:page:annotationIndices:path:radius:safePoint:));
+ (nullable LDUPdfSDKLinkIDs *)observeSDKLinkIDsPDF:(NSData *)data candidate:(NSData *)candidate
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(observeSDKLinkIDs(_:candidate:safePoint:));
+ (nullable NSData *)applySDKLinkPDF:(NSData *)data expectedFacts:(NSDictionary *)facts candidate:(NSData *)candidate observedIDs:(LDUPdfSDKLinkIDs *)observedIDs
    page:(NSInteger)page annotationIndex:(NSInteger)index change:(NSString *)change
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(applySDKLink(_:expectedFacts:candidate:observedIDs:page:annotationIndex:change:safePoint:));
#if DEBUG
+ (nullable NSData *)applySDKLinkRawIDLossForQualificationPDF:(NSData *)data expectedFacts:(NSDictionary *)facts candidate:(NSData *)candidate observedIDs:(LDUPdfSDKLinkIDs *)observedIDs
    page:(NSInteger)page annotationIndex:(NSInteger)index change:(NSString *)change loss:(NSInteger)loss
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(applySDKLinkRawIDLossForQualification(_:expectedFacts:candidate:observedIDs:page:annotationIndex:change:loss:safePoint:));
+ (nullable NSData *)presentationRawLossForQualificationPDF:(NSData *)data expectedFacts:(NSDictionary *)facts plan:(NSDictionary *)plan
    loss:(NSInteger)loss safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(presentationRawLossForQualification(_:expectedFacts:plan:loss:safePoint:));
+ (nullable NSData *)editTextRawLossForQualificationPDF:(NSData *)data expectedFacts:(NSDictionary *)facts
    pageIndex:(NSInteger)page binding:(NSString *)binding command:(NSDictionary *)command loss:(NSInteger)loss
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(editTextRawLossForQualification(_:expectedFacts:pageIndex:binding:command:loss:safePoint:));
+ (nullable NSData *)editImageCheckedForQualificationPDF:(NSData *)data expectedFacts:(NSDictionary *)facts packet:(NSDictionary *)packet loss:(NSInteger)loss
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint entered:(void (NS_NOESCAPE ^)(void))entered
    error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(editImageCheckedForQualification(_:expectedFacts:packet:loss:safePoint:entered:));
+ (nullable NSDictionary<NSString *, id> *)inspectTextForQualificationPDF:(NSData *)data
    expectedFacts:(NSDictionary<NSString *, id> *)facts pageIndex:(NSInteger)page
    binding:(NSString *)binding hit:(nullable NSArray<NSNumber *> *)hit
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint entered:(void (NS_NOESCAPE ^)(void))entered
    error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(inspectTextForQualification(_:expectedFacts:pageIndex:binding:hit:safePoint:entered:));
+ (nullable NSData *)editImageForQualificationPDF:(NSData *)data
    expectedFacts:(NSDictionary<NSString *, id> *)facts packet:(NSDictionary<NSString *, id> *)packet
    entered:(void (NS_NOESCAPE ^)(void))entered error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(editImageForQualification(_:expectedFacts:packet:entered:));
/// T017 UNQUALIFIED structural candidate; awaits parent qpdf 12.4.2 public
/// header/link/embed/license integration. Memory only, 16 MiB input/32 MiB per
/// output, existing NativeExecutionLane and Process mutex; no new library owner.
/// No password/decrypt API. Unsupported/protected inputs fail closed with safe
/// LDUPdf.Stage codes and a fixed LDUPdfStructuralGate (never parser text).
+ (nullable NSDictionary<NSString *, id> *)prepareSelectedStructuralPDF:(NSData *)data
    pageIndex:(NSInteger)pageIndex annotationIDs:(NSArray<NSString *> *)annotationIDs
    error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(prepareSelectedStructural(_:pageIndex:annotationIDs:));
/// T017 vector overlay append, using RunStage's existing process/lifecycle owner.
/// Data is the PDFKit-stripped base; overlay is selected appearances only.
+ (nullable NSData *)composeSelectedAppearancePDF:(NSData *)data overlay:(NSData *)overlay
    pageIndex:(NSInteger)pageIndex expectedFacts:(NSDictionary<NSString *, id> *)facts
    error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(composeSelectedAppearance(_:overlay:pageIndex:expectedFacts:));
/// T016 bounded edit-probe. Same process lock/facts/permission checks and full
/// save as rewrite; fixed modes only, no caller-supplied font/path/raw handle.
+ (nullable NSData *)editProbePDF:(NSData *)data expectedFacts:(NSDictionary<NSString *, id> *)facts
    mode:(NSString *)mode error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(editProbe(_:expectedFacts:mode:));
/// Owner-local lifecycle pause after real load/facts, before regeneration.
+ (nullable NSData *)rewriteForQualificationPDF:(NSData *)data password:(nullable NSString *)password
    expectedFacts:(NSDictionary<NSString *, id> *)facts indices:(NSArray<NSNumber *> *)indices
    entered:(void (NS_NOESCAPE ^)(void))entered error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(rewriteForQualification(_:password:expectedFacts:indices:entered:));
/// T019 synthetic candidate: replace exactly one visible, top-level text
/// object on page 0. Existing Process mutex and RAII own the entire lifecycle.
+ (nullable NSData *)editOCRTextForQualificationPDF:(NSData *)data old:(NSString *)oldText replacement:(NSString *)replacement
    error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(editOCRTextForQualification(_:old:replacement:));
/// T019 producer completion ONLY, after its final PDFKit serialization and
/// before strict generated-output verification. Per-page arrays contain at most
/// 256 numeric [left,bottom,right,top] erasures from real recognition geometry.
/// Inserts newly authored opaque native-RGB paths below the new visible glyphs;
/// never recolors source objects. Empty page arrays leave that page untouched.
/// Input is bounded in-memory PDF data, 1...8 pages; no file authority/handles.
+ (nullable NSData *)finishEditableOCRPDF:(NSData *)data
    masksByPage:(NSArray<NSArray<NSArray<NSNumber *> *> *> *)masksByPage
    error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(finishEditableOCR(_:masksByPage:));
/// Observation only, at most 4 MiB per decoded FontFile2 and 128 SFNT tables.
/// Fixed facts mask: valid=1, same length=2, same tags=4, head adjustment=8,
/// head modified=16, glyph=32, cmap=64, metrics=128, program=256,
/// other table data=512, container/directory/padding=1024,
/// validated zero-only serialization relation=2048 (observation, not admission).
/// Bits 12-15 encode ONE first failed precondition in this priority order:
/// 1=header/directory, 2=checksum-head, 3=checksum-table, 4=checksum-whole,
/// 5=nonzero-padding (or missing padding), 6=nonzero-gap, 7=nonzero-tail,
/// 8=alignment, 9=DSIG, 10=table payload. Code 0 iff bit 2048 is set.
/// Bits 16-19 encode a SEPARATE exact-preservation first failure (no font
/// validity claim): 1=unreadable, 2=header/directory, 3=tags/lengths,
/// 4=directory checksum VALUES, 5=complete head bytes, 6=complete table bytes,
/// 7=padding, 8=gap, 9=tail, 10=alignment, 11=DSIG. Code 0 iff bit 20 is set.
/// Bit 20 proves only exact inherited fields/payloads plus zero-only relocation;
/// it neither certifies input validity nor enables admission. Bits 21+ are zero.
/// A zero return is inconclusive. No admission authority.
/// Only fixed classifications are logged; no bytes, names, tags or values.
+ (NSUInteger)probeFontFile2Before:(NSData *)before after:(NSData *)after
    NS_SWIFT_NAME(probeFontFile2(_:after:));
/// Built-in directory constants only; no PDF, paths, descriptors or caller data.
+ (BOOL)fontFile2ProbeSyntheticCheck;
/// Built-in, bounded SFNT container pairs only: before, after, expected match.
/// No caller input or real document/font bytes are returned. Existing test seam.
+ (NSArray<NSArray*>*)fontFile2ContainerRegressionCases;
#endif
/// Reader-only independently validated flat outline inventory. Legacy preservation
/// remains unchanged. Unknown nested Parent/Prev/Next payloads are traversed.
+ (nullable NSData *)readerPreservationPDF:(NSData *)data
    error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(readerPreservation(_:));
/// Real generated PDFKit forward tree + bounded native postedit disclosure facts.
/// Existing Process mutex, memory only. Never repairs selected original bytes.
+ (nullable NSData *)normalizeGeneratedOutlinePDF:(NSData *)data nativePreorder:(NSArray<NSArray *> *)nativePreorder
    error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(normalizeGeneratedOutline(_:nativePreorder:));
+ (nullable NSData *)applyGeneratedOutlinePDF:(NSData *)source
    candidate:(NSData *)candidate beforePreorder:(NSArray<NSArray *> *)beforePreorder
    afterPreorder:(NSArray<NSArray *> *)afterPreorder operationKind:(NSString *)operationKind
    selectedID:(NSString *)selectedID error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(applyGeneratedOutline(_:candidate:beforePreorder:afterPreorder:operationKind:selectedID:));
+ (nullable NSData *)preservationPDF:(NSData *)data password:(nullable NSString *)password
    error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(preservation(_:password:));
/// Apply-only inventory of the unlocked document used for the flat page-tree proof.
+ (nullable NSData *)applyPreservationDocument:(CGPDFDocumentRef)document byteCount:(NSUInteger)byteCount
    error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(applyPreservation(_:byteCount:));
#if DEBUG
+ (nullable NSData *)perturbReaderOutlineQualificationPDF:(NSData *)data mode:(NSString *)mode
    error:(NSError * _Nullable * _Nullable)error NS_SWIFT_NAME(perturbReaderOutlineQualification(_:mode:));
#endif
@end
NS_ASSUME_NONNULL_END

NS_ASSUME_NONNULL_BEGIN
@interface LDUPdfNativeStage (ReaderDisplay)
/// Production memory-only display preparation; same Process mutex as other stages.
/// overlayPDF is NSNull when no visible saved appearance is required.
+ (nullable NSDictionary<NSString *, id> *)readerDisplayOverlayPDF:(NSData *)data
    pageIndex:(NSInteger)pageIndex error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(readerDisplayOverlay(_:pageIndex:));
@end
NS_ASSUME_NONNULL_END
