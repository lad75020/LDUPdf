#pragma once
#import <Foundation/Foundation.h>
#if DEBUG
NS_ASSUME_NONNULL_BEGIN
/// UNQUALIFIED qpdf 12.4.2 public C++ memory API candidate; awaits parent
/// header/link/package integration. Caller MUST hold the existing Process mutex.
/// No PDFium initialization, file authority, credentials, external process or I/O.
/// Returns basePDF (selected objects detached), overlayPDF (exact APs only),
/// candidatePDF (original base streams plus AP invocations), removedFieldNames.
/// All intermediates remain private/unverified until parent independent checks.
FOUNDATION_EXPORT NSDictionary<NSString *, id> * _Nullable LDUPdfPrepareSelectedStructural(
    NSData *data, NSInteger pageIndex, NSArray<NSString *> *annotationIDs, NSError **error);
NS_ASSUME_NONNULL_END
#endif

NS_ASSUME_NONNULL_BEGIN
/// Generated PDFKit candidate ONLY, never an original-input repair API.
/// Caller holds Process mutex on NativeExecutionLane. Native preorder facts are
/// [title, page ordinal (zero based), x, y, depth, open]. No payload is authored.
/// Plaintext/local XYZ only, 1024 nodes/32 levels, 32 MiB candidate/output.
FOUNDATION_EXPORT NSData * _Nullable LDUPdfNormalizeGeneratedOutlineLinks(
    NSData *candidate, NSArray<NSArray *> *nativePreorder, NSError **error);
NS_ASSUME_NONNULL_END

NS_ASSUME_NONNULL_BEGIN
/// T027 outline-only application. Original bytes are the base, never repaired.
/// Before/after facts: [stable UUID string, title, page ordinal, x, y, depth, open].
/// operationKind is add/rename/remove; selectedID conveys identity only. Selected
/// payload comes exclusively from the actual generated candidate, never a request.
/// Caller holds Process mutex on NativeExecutionLane; returns private bytes only.
FOUNDATION_EXPORT NSData * _Nullable LDUPdfApplyGeneratedOutlineEdits(
    NSData *source, NSData *candidate, NSArray<NSArray *> *beforePreorder,
    NSArray<NSArray *> *afterPreorder, NSString *operationKind, NSString *selectedID,
    NSError **error);
NS_ASSUME_NONNULL_END

#if DEBUG
NS_ASSUME_NONNULL_BEGIN
/// Fixed final-candidate loss controls and hosted T079 diagnostic; caller holds
/// the existing Process mutex. T079 returns private raw/final evidence in a plist.
/// Missing fixture/profile or unsuccessful mutation returns verificationFailed (5).
FOUNDATION_EXPORT NSData * _Nullable LDUPdfPerturbReaderOutlineQualification(
    NSData *data, NSString *mode, NSError **error);
NS_ASSUME_NONNULL_END
#endif

NS_ASSUME_NONNULL_BEGIN
/// T028 private, read-only saved normal AP overlay, never an edit/output stage.
/// Existing native lane/Process mutex required. No passwords, files or PDFium owner.
/// Returns pageCount and overlayPDF (NSData, or NSNull for no visible AP).
FOUNDATION_EXPORT NSDictionary<NSString *, id> * _Nullable LDUPdfReaderDisplayOverlay(
    NSData *source, NSInteger pageIndex, NSError **error);
NS_ASSUME_NONNULL_END

NS_ASSUME_NONNULL_BEGIN
/// T043 only: ORIGINAL input, selected /F or explicit /Annots removals.
/// Rows: [object, generation, pageObject, pageGeneration, pageOrdinal,
/// annotationOrdinal, UUID string, originalFlags]. Every field is rebound to
/// the original graph. Nil visible means removal; no implicit cascade.
/// Existing native lane/Process mutex required. Private bytes need unchanged
/// independent CommentMutationProof and affected-page display admission.
FOUNDATION_EXPORT NSData * _Nullable LDUPdfMutateSelectedComments(
    NSData *source, NSArray<NSArray *> *selection, NSNumber * _Nullable visible,
    BOOL (NS_NOESCAPE ^safePoint)(void), NSError **error);
NS_ASSUME_NONNULL_END

NS_ASSUME_NONNULL_BEGIN
/// T079 only, on the serialized native worker lane. Original plaintext bytes
/// in, verified private candidate out. No PDFium ownership or filesystem access.
FOUNDATION_EXPORT NSData * _Nullable LDUPdfRewriteBoundedMetadata(
    NSData *source, BOOL (NS_NOESCAPE ^safePoint)(void), NSInteger *status);
NS_ASSUME_NONNULL_END
