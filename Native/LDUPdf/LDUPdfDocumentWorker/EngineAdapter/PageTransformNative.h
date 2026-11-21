#pragma once
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#ifdef __cplusplus
#include <PDFium/fpdfview.h>
#endif

NS_ASSUME_NONNULL_BEGIN
/// Call-local immutable values, never Codable/XPC values or native owners.
@interface LDUPdfPageInput : NSObject
@property(nonatomic, copy, readonly) NSData *bytes;
@property(nonatomic, readonly) NSInteger pageCount;
@property(nonatomic, readonly) uint32_t authoredPermissions;
@property(nonatomic, readonly) uint32_t requiredPermissions;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
- (instancetype)initWithBytes:(NSData *)bytes pageCount:(NSInteger)count authoredPermissions:(uint32_t)authored requiredPermissions:(uint32_t)required
    NS_SWIFT_NAME(init(bytes:pageCount:authoredPermissions:requiredPermissions:));
@end

typedef NS_ENUM(NSInteger, LDUPdfPageGeometryChange) {
    LDUPdfPageGeometryChangeUnchanged = 0,
    LDUPdfPageGeometryChangeMedia,
    LDUPdfPageGeometryChangeCrop,
    LDUPdfPageGeometryChangeRotation
};
@interface LDUPdfPageOccurrence : NSObject
@property(nonatomic, readonly) NSInteger sourceIndex;
@property(nonatomic, readonly) NSInteger pageIndex;
@property(nonatomic, readonly) CGRect mediaBox;
@property(nonatomic, readonly) CGRect cropBox;
@property(nonatomic, readonly) NSInteger rotation;
@property(nonatomic, readonly) LDUPdfPageGeometryChange geometryChange;
@property(nonatomic, readonly) BOOL retained;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
- (instancetype)initWithSource:(NSInteger)source ordinal:(NSInteger)ordinal media:(CGRect)media crop:(CGRect)crop rotation:(NSInteger)rotation change:(LDUPdfPageGeometryChange)change retained:(BOOL)retained
    NS_SWIFT_NAME(init(source:ordinal:media:crop:rotation:change:retained:));
@end

@interface LDUPdfPagePlan : NSObject
@property(nonatomic, copy, readonly) NSArray<LDUPdfPageOccurrence *> *pages;
@property(nonatomic, readonly) BOOL retainPrimaryOrder;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
- (instancetype)initWithPages:(NSArray<LDUPdfPageOccurrence *> *)pages retainPrimaryOrder:(BOOL)retain
    NS_SWIFT_NAME(init(pages:retainPrimaryOrder:));
@end

#ifdef __cplusplus
/// Borrowed RunStage library, mutex and primary document. No init/lock/lane/files.
NSArray<NSData *> * _Nullable LDUPdfTransformPages(FPDF_DOCUMENT primary,
    NSArray<LDUPdfPageInput *> *inputs, NSArray<LDUPdfPagePlan *> *plans,
    BOOL (NS_NOESCAPE ^safePoint)(void), NSInteger& code);
/// Explicit original-based route. Executes the raw operation first, proves its
/// page semantics, then conserves only that delta while borrowing the SAME owner.
NSArray<NSData *> * _Nullable LDUPdfTransformPagesConserving(FPDF_DOCUMENT primary,
    NSArray<LDUPdfPageInput *> *inputs, NSArray<LDUPdfPagePlan *> *plans,
    BOOL (NS_NOESCAPE ^safePoint)(void), NSInteger& code);
#endif
#if DEBUG
/// Read-only calibration of the production intermediate proof. No PDFium
/// execution, writer, replacement bytes, stage receipt or publication authority.
@interface LDUPdfPageConservationQualification : NSObject
+ (BOOL)verifyInputs:(NSArray<LDUPdfPageInput *> *)inputs plans:(NSArray<LDUPdfPagePlan *> *)plans
    candidates:(NSArray<NSData *> *)candidates safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint
    error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(verify(_:plans:candidates:safePoint:));
@end
#endif
NS_ASSUME_NONNULL_END
