#import "PageTransformNative.h"
#include <PDFium/fpdf_edit.h>
#include <PDFium/fpdf_ppo.h>
#include <PDFium/fpdf_save.h>
#include <PDFium/fpdf_signature.h>
#include <PDFium/fpdf_transformpage.h>
#include <cmath>
#include <map>
#include <memory>
#include <set>
#include <type_traits>
#include <vector>

@implementation LDUPdfPageInput
- (instancetype)initWithBytes:(NSData *)bytes pageCount:(NSInteger)count authoredPermissions:(uint32_t)authored requiredPermissions:(uint32_t)required {
    if ((self = [super init])) { _bytes = [bytes copy]; _pageCount = count; _authoredPermissions = authored; _requiredPermissions = required; }
    return self;
}
@end
@implementation LDUPdfPageOccurrence
- (instancetype)initWithSource:(NSInteger)source ordinal:(NSInteger)ordinal media:(CGRect)media crop:(CGRect)crop rotation:(NSInteger)rotation change:(LDUPdfPageGeometryChange)change retained:(BOOL)retained {
    if ((self = [super init])) { _sourceIndex = source; _pageIndex = ordinal; _mediaBox = media; _cropBox = crop; _rotation = rotation; _geometryChange = change; _retained = retained; }
    return self;
}
@end
@implementation LDUPdfPagePlan
- (instancetype)initWithPages:(NSArray<LDUPdfPageOccurrence *> *)pages retainPrimaryOrder:(BOOL)retain {
    if ((self = [super init])) { _pages = [pages copy]; _retainPrimaryOrder = retain; } return self;
}
@end

namespace {
struct Failure { NSInteger code; };
void Require(bool value, NSInteger code) { if (!value) throw Failure{code}; }
struct DocumentCloser { void operator()(FPDF_DOCUMENT value) const { if (value) FPDF_CloseDocument(value); } };
using Document = std::unique_ptr<std::remove_pointer<FPDF_DOCUMENT>::type, DocumentCloser>;
struct PageCloser { void operator()(FPDF_PAGE value) const { if (value) FPDF_ClosePage(value); } };
using Page = std::unique_ptr<std::remove_pointer<FPDF_PAGE>::type, PageCloser>;
constexpr size_t kInlineLimit = 1u << 20;
struct Writer : FPDF_FILEWRITE {
    std::vector<uint8_t> bytes;
    BOOL (^checkpoint)(void);
    NSInteger failure = 0;
    explicit Writer(BOOL (^point)(void)) : checkpoint(point) {
        version = 1;
        WriteBlock = [](FPDF_FILEWRITE *base, const void *data, unsigned long length) -> int {
            auto& writer = *static_cast<Writer *>(base);
            if (writer.failure) return 0;
            if (!writer.checkpoint()) { writer.failure = 3; return 0; }
            if (length > kInlineLimit - writer.bytes.size()) { writer.failure = 2; return 0; }
            if (!length) return 1;
            try {
                const auto *start = static_cast<const uint8_t *>(data);
                writer.bytes.insert(writer.bytes.end(), start, start + length); return 1;
            } catch (...) { writer.failure = 2; return 0; }
        };
    }
};
bool ValidRect(CGRect r) {
    return std::isfinite(r.origin.x) && std::isfinite(r.origin.y) && std::isfinite(r.size.width) && std::isfinite(r.size.height)
        && r.size.width > 0 && r.size.height > 0 && std::isfinite(CGRectGetMaxX(r)) && std::isfinite(CGRectGetMaxY(r))
        && std::abs(r.origin.x) <= 1000000 && std::abs(r.origin.y) <= 1000000
        && std::abs(CGRectGetMaxX(r)) <= 1000000 && std::abs(CGRectGetMaxY(r)) <= 1000000;
}
}

NSArray<NSData *> *LDUPdfTransformPages(FPDF_DOCUMENT primary, NSArray<LDUPdfPageInput *> *inputs,
    NSArray<LDUPdfPagePlan *> *plans, BOOL (NS_NOESCAPE ^safePoint)(void), NSInteger& code) {
    code = 0;
    @try { try {
        Require(primary && safePoint && inputs.count >= 1 && inputs.count <= 8 && plans.count >= 1 && plans.count <= 1000, 5);
        std::vector<Document> owned; std::vector<FPDF_DOCUMENT> sources;
        size_t totalBytes = 0; NSInteger totalPages = 0;
        for (NSUInteger i = 0; i < inputs.count; ++i) {
            Require(safePoint(), 3); LDUPdfPageInput *input = inputs[i];
            Require(input.bytes.length > 0 && input.bytes.length <= 16u * 1024u * 1024u - totalBytes, 2);
            totalBytes += input.bytes.length;
            FPDF_DOCUMENT doc = primary;
            if (i) {
                Document next(FPDF_LoadMemDocument64(input.bytes.bytes, input.bytes.length, nullptr));
                Require(next != nullptr, 1); doc = next.get(); owned.push_back(std::move(next));
            }
            Require(FPDF_GetSecurityHandlerRevision(doc) == -1 && FPDF_GetSignatureCount(doc) == 0, 9);
            Require(FPDF_GetPageCount(doc) == input.pageCount && input.pageCount > 0 && input.pageCount <= 1000 - totalPages, 4);
            totalPages += input.pageCount;
            const uint32_t flags = static_cast<uint32_t>(FPDF_GetDocUserPermissions(doc));
            Require(flags == input.authoredPermissions && (flags & input.requiredPermissions) == input.requiredPermissions, 8);
            sources.push_back(doc);
        }
        NSMutableArray<NSData *> *outputs = [NSMutableArray array]; size_t outputBytes = 0; NSInteger outputPages = 0;
        for (LDUPdfPagePlan *plan in plans) {
            Require(safePoint(), 3);
            Require(plan.pages.count > 0 && plan.pages.count <= static_cast<NSUInteger>(1000 - outputPages), 2);
            outputPages += plan.pages.count;
            Document destination(FPDF_LoadMemDocument64(inputs[0].bytes.bytes, inputs[0].bytes.length, nullptr));
            Require(destination != nullptr, 1);
            const int oldCount = FPDF_GetPageCount(destination.get());
            bool sameOrder = plan.pages.count == static_cast<NSUInteger>(oldCount);
            bool primaryPermutation = sameOrder;
            bool hasCopies = false;
            std::set<int> primaryIndices;
            std::set<int> retained; int lastRetained = -1;
            for (NSUInteger i = 0; i < plan.pages.count; ++i) {
                LDUPdfPageOccurrence *page = plan.pages[i];
                Require(page.sourceIndex >= 0 && page.sourceIndex < static_cast<NSInteger>(sources.size())
                    && page.pageIndex >= 0 && page.pageIndex < inputs[page.sourceIndex].pageCount, 5);
                Require(ValidRect(page.mediaBox) && ValidRect(page.cropBox) && CGRectContainsRect(page.mediaBox, page.cropBox)
                    && page.rotation >= 0 && page.rotation <= 270 && page.rotation % 90 == 0, 5);
                Require(page.geometryChange >= LDUPdfPageGeometryChangeUnchanged && page.geometryChange <= LDUPdfPageGeometryChangeRotation, 5);
                if (plan.retainPrimaryOrder && page.retained) {
                    Require(page.sourceIndex == 0 && page.pageIndex > lastRetained, 5);
                    lastRetained = static_cast<int>(page.pageIndex); retained.insert(lastRetained);
                }
                sameOrder = sameOrder && page.sourceIndex == 0 && page.pageIndex == static_cast<NSInteger>(i);
                primaryPermutation = primaryPermutation && page.sourceIndex == 0
                    && primaryIndices.insert(static_cast<int>(page.pageIndex)).second;
                hasCopies = hasCopies || !page.retained;
            }
            if (primaryPermutation && !sameOrder) {
                std::vector<int> indices;
                for (LDUPdfPageOccurrence *page in plan.pages) indices.push_back(static_cast<int>(page.pageIndex));
                Require(safePoint(), 3);
                Require(FPDF_MovePages(destination.get(), indices.data(), indices.size(), 0), 4);
            } else if (plan.retainPrimaryOrder && !hasCopies) {
                // Deletion/geometry-only plans need no import cache at all.
                for (int i = oldCount - 1; i >= 0; --i) {
                    Require(safePoint(), 3); if (!retained.count(i)) FPDFPage_Delete(destination.get(), i);
                }
            } else if (!sameOrder) {
                // One import cache per selected source, then ONE final import
                // cache for every ordered occurrence (including retained zero
                // and duplicates). Never merge equal objects or repair aliases.
                // Both private documents borrow the existing native owner.
                Require(safePoint(), 3);
                Document aggregate(FPDF_CreateNewDocument()); Require(aggregate != nullptr, 1);
                std::vector<std::set<int>> selected(sources.size());
                std::vector<std::map<int, int>> positions(sources.size());
                for (LDUPdfPageOccurrence *page in plan.pages)
                    selected[page.sourceIndex].insert(static_cast<int>(page.pageIndex));
                int aggregateCount = 0;
                for (size_t source = 0; source < sources.size(); ++source) {
                    if (selected[source].empty()) continue;
                    Require(safePoint(), 3);
                    std::vector<int> indices(selected[source].begin(), selected[source].end());
                    Require(indices.size() <= static_cast<size_t>(1000 - aggregateCount), 2);
                    for (int ordinal : indices) positions[source].emplace(ordinal, aggregateCount++);
                    Require(FPDF_ImportPagesByIndex(aggregate.get(), sources[source], indices.data(), indices.size(),
                        aggregateCount - static_cast<int>(indices.size())), 4);
                    Require(FPDF_GetPageCount(aggregate.get()) == aggregateCount, 4);
                }
                std::vector<int> ordered;
                for (LDUPdfPageOccurrence *page in plan.pages) {
                    Require(safePoint(), 3);
                    ordered.push_back(positions[page.sourceIndex].at(static_cast<int>(page.pageIndex)));
                }
                // Drop only the private destination's old pages first, keeping
                // its transient page count inside the same 1000-page cap.
                for (int i = oldCount - 1; i >= 0; --i) { Require(safePoint(), 3); FPDFPage_Delete(destination.get(), i); }
                Require(FPDF_GetPageCount(destination.get()) == 0, 4);
                Require(safePoint(), 3);
                Require(FPDF_ImportPagesByIndex(destination.get(), aggregate.get(), ordered.data(), ordered.size(), 0), 4);
            }
            Require(FPDF_GetPageCount(destination.get()) == static_cast<int>(plan.pages.count), 4);
            for (NSUInteger i = 0; i < plan.pages.count; ++i) {
                Require(safePoint(), 3); LDUPdfPageOccurrence *intent = plan.pages[i];
                Page page(FPDF_LoadPage(destination.get(), static_cast<int>(i))); Require(page != nullptr, 4);
                CGRect m = intent.mediaBox, c = intent.cropBox;
                switch (intent.geometryChange) {
                    case LDUPdfPageGeometryChangeUnchanged: break;
                    case LDUPdfPageGeometryChangeMedia:
                        FPDFPage_SetMediaBox(page.get(), CGRectGetMinX(m), CGRectGetMinY(m), CGRectGetMaxX(m), CGRectGetMaxY(m)); break;
                    case LDUPdfPageGeometryChangeCrop:
                        FPDFPage_SetCropBox(page.get(), CGRectGetMinX(c), CGRectGetMinY(c), CGRectGetMaxX(c), CGRectGetMaxY(c)); break;
                    case LDUPdfPageGeometryChangeRotation:
                        FPDFPage_SetRotation(page.get(), static_cast<int>(intent.rotation / 90)); break;
                }
                // Page-tree/box changes do not regenerate retained content streams.
            }
            Require(safePoint(), 3); Writer writer(safePoint);
            const bool saved = FPDF_SaveAsCopy(destination.get(), &writer, FPDF_NO_INCREMENTAL);
            Require(!writer.failure, writer.failure); Require(saved && !writer.bytes.empty(), 4); Require(safePoint(), 3);
            Require(writer.bytes.size() <= kInlineLimit - outputBytes, 2); outputBytes += writer.bytes.size();
            [outputs addObject:[NSData dataWithBytes:writer.bytes.data() length:writer.bytes.size()]];
        }
        Require(safePoint(), 3); return [outputs copy];
    } catch (const Failure& failure) { code = failure.code; }
      catch (...) { code = 4; }
    } @catch (__unused NSException *exception) { code = 4; }
    return nil;
}

#include "PageTransformConservation.inc"
