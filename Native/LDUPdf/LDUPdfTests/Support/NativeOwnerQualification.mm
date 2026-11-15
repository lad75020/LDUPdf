// Test-only direct helper route: real structural implementation, no PDFium
// initialization. Signed-worker cases separately exercise its Process mutex.
#import "StructuralQualificationBridge.h"
#import "../../LDUPdfDocumentWorker/StructuralPDFAdapter/SelectedAppearanceStructural.h"
#include <mutex>
@implementation LDUPdfNativeStage
+ (NSDictionary<NSString *, id> *)prepareSelectedStructuralPDF:(NSData *)data
    pageIndex:(NSInteger)pageIndex annotationIDs:(NSArray<NSString *> *)ids error:(NSError **)error {
    static std::mutex mutex;
    std::lock_guard<std::mutex> lock(mutex);
    return LDUPdfPrepareSelectedStructural(data, pageIndex, ids, error);
}
+ (NSData *)applyGeneratedOutlinePDF:(NSData *)source candidate:(NSData *)candidate
    beforePreorder:(NSArray<NSArray *> *)beforePreorder afterPreorder:(NSArray<NSArray *> *)afterPreorder
    operationKind:(NSString *)operationKind selectedID:(NSString *)selectedID error:(NSError **)error {
    static std::mutex mutex;
    std::lock_guard<std::mutex> lock(mutex);
    return LDUPdfApplyGeneratedOutlineEdits(source, candidate, beforePreorder,
        afterPreorder, operationKind, selectedID, error);
}
@end
