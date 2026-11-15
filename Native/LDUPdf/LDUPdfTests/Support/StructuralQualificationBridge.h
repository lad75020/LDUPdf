#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
@interface LDUPdfNativeStage : NSObject
+ (nullable NSDictionary<NSString *, id> *)prepareSelectedStructuralPDF:(NSData *)data
    pageIndex:(NSInteger)pageIndex annotationIDs:(NSArray<NSString *> *)annotationIDs
    error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(prepareSelectedStructural(_:pageIndex:annotationIDs:));
+ (nullable NSData *)applyGeneratedOutlinePDF:(NSData *)source
    candidate:(NSData *)candidate beforePreorder:(NSArray<NSArray *> *)beforePreorder
    afterPreorder:(NSArray<NSArray *> *)afterPreorder operationKind:(NSString *)operationKind
    selectedID:(NSString *)selectedID error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(applyGeneratedOutline(_:candidate:beforePreorder:afterPreorder:operationKind:selectedID:));
@end
NS_ASSUME_NONNULL_END
