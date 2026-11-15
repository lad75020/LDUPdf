#pragma once
#import <Foundation/Foundation.h>
#ifdef __cplusplus
#include <PDFium/fpdfview.h>
#endif

NS_ASSUME_NONNULL_BEGIN
/// Pure memory Core Text layout; synchronous on NativeExecutionLane. No font
/// registration/name lookup. Only bounded immutable values leave this call.
@interface LDUPdfT033Layout : NSObject
+ (nullable NSDictionary<NSString *, id> *)planFont:(NSData *)font text:(NSString *)text
    style:(NSDictionary<NSString *, id> *)style frame:(NSArray<NSNumber *> *)frame
    origin:(NSArray<NSNumber *> *)origin safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint
    error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(plan(font:text:style:frame:origin:safePoint:));
@end

#ifdef __cplusplus
/// Borrowed document only. Caller MUST hold PDFiumQualificationJob.mm's existing
/// Process mutex, Library/Document lifetime and facts/permission policy. These
/// helpers never initialize, save, open files or create another execution lane.
/// Codes match LDUPdf.Stage (1 invalid, 2 bound, 3 cancelled, 4 verification,
/// 5 unsupported, 8 permission, 9 review, 10 stale). All exceptions contained.
NSDictionary * _Nullable LDUPdfT033Inspect(FPDF_DOCUMENT document, int page,
    NSString *binding, NSArray<NSNumber *> * _Nullable hit,
    BOOL (NS_NOESCAPE ^safePoint)(void), NSInteger& code);
NSInteger LDUPdfT033Apply(FPDF_DOCUMENT document, int page, NSString *binding,
    NSDictionary<NSString *, id> *command, NSDictionary * __strong _Nullable &authoredText,
    BOOL (NS_NOESCAPE ^safePoint)(void)
#if DEBUG
    , NSInteger qualificationLoss = 0
#endif
);
#endif
NS_ASSUME_NONNULL_END
