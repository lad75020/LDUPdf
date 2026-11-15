#pragma once

#import <Foundation/Foundation.h>
#import "../EngineAdapter/TextEditingSupport/T033TextNative.h"

NS_ASSUME_NONNULL_BEGIN

/// Ephemeral private observation of genuine PDFKit memory bytes. No public
/// initializer, wire representation, persistence, document authority or token.
@interface LDUPdfSDKLinkIDs : NSObject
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
+ (nullable NSData *)authorInfoPDF:(NSData *)data expectedFacts:(NSDictionary *)facts
    title:(nullable NSString *)title author:(nullable NSString *)author subject:(nullable NSString *)subject keywords:(nullable NSArray<NSString *> *)keywords
    safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(authorInfo(_:expectedFacts:title:author:subject:keywords:safePoint:));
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
