#import "PresentationNative.h"
#include <CoreFoundation/CoreFoundation.h>
#include <PDFium/fpdf_edit.h>
#include <PDFium/fpdf_text.h>
#include <PDFium/fpdf_transformpage.h>
#include <cmath>
#include <cstring>
#include <memory>
#include <set>
#include <vector>

namespace {
struct Refusal { NSInteger code; };
void Need(bool value, NSInteger code = 5) { if (!value) throw Refusal{code}; }
template<typename T, void (*Close)(T)> class Owner {
    T value = nullptr;
public:
    explicit Owner(T p = nullptr): value(p) {}
    ~Owner() { if (value) Close(value); }
    Owner(const Owner&) = delete;
    Owner& operator=(const Owner&) = delete;
    Owner(Owner&& other) noexcept: value(other.release()) {}
    Owner& operator=(Owner&& other) noexcept {
        if(this != &other) { if(value) Close(value); value=other.release(); }
        return *this;
    }
    T get() const { return value; }
    T release() { T p=value; value=nullptr; return p; }
    void reset(T p) { if(value) Close(value); value=p; }
    explicit operator bool() const { return value != nullptr; }
};
using Page = Owner<FPDF_PAGE, FPDF_ClosePage>;
using Object = Owner<FPDF_PAGEOBJECT, FPDFPageObj_Destroy>;

// Both mark getter sizes are BYTES, including UTF-16LE terminator. Do not read
// them as code-unit counts. Parameter setters accept byte strings (ASCII here).
NSString *Wide(const std::vector<FPDF_WCHAR>& buffer, unsigned long size) {
    Need(size >= 2 && size <= 512 && size % 2 == 0 && buffer[size/2-1] == 0);
    NSString *result = [[NSString alloc] initWithBytes:buffer.data() length:size-2 encoding:NSUTF16LittleEndianStringEncoding];
    Need(result != nil); return result;
}
NSString *MarkName(FPDF_PAGEOBJECTMARK mark) {
    unsigned long size = 0;
    Need(FPDFPageObjMark_GetName(mark, nullptr, 0, &size) && size <= 512 && size >= 2, 4);
    std::vector<FPDF_WCHAR> buffer((size+1)/2);
    Need(FPDFPageObjMark_GetName(mark, buffer.data(), size, &size), 4); return Wide(buffer, size);
}
NSString *Tag(FPDF_PAGEOBJECT object) {
    const int count = FPDFPageObj_CountMarks(object); Need(count >= 0 && count <= 64, 2);
    NSString *result = nil;
    for (int i = 0; i < count; ++i) {
        auto mark = FPDFPageObj_GetMark(object, static_cast<unsigned long>(i)); Need(mark != nullptr, 4);
        NSString *name = MarkName(mark);
        if (![name isEqualToString:@"LDUPdfPresentation"]) continue;
        Need(result == nil && FPDFPageObjMark_CountParams(mark) == 1, 10);
        Need(FPDFPageObjMark_GetParamValueType(mark, "Tag") == FPDF_OBJECT_STRING, 10);
        unsigned long size = 0;
        Need(FPDFPageObjMark_GetParamStringValue(mark, "Tag", nullptr, 0, &size) && size <= 512 && size >= 2, 10);
        std::vector<FPDF_WCHAR> buffer((size+1)/2);
        Need(FPDFPageObjMark_GetParamStringValue(mark, "Tag", buffer.data(), size, &size), 10);
        result = Wide(buffer, size);
    }
    return result;
}
NSArray *Bounds(FPDF_PAGEOBJECT object) {
    float l, b, r, t;
    Need(FPDFPageObj_GetBounds(object, &l, &b, &r, &t), 4);
    Need(std::isfinite(l) && std::isfinite(b) && std::isfinite(r) && std::isfinite(t) && r > l && t > b);
    return @[@(l), @(b), @(r), @(t)];
}
double Number(id value) {
    Need([value isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)value) != CFBooleanGetTypeID());
    double result = [value doubleValue]; Need(std::isfinite(result)); return result;
}
int Integer(id value, int low, int high) {
    double n = Number(value); Need(n >= low && n <= high && n == std::floor(n)); return static_cast<int>(n);
}
void Keys(NSDictionary *dictionary, NSSet *allowed) {
    Need([dictionary isKindOfClass:NSDictionary.class] && dictionary.count == allowed.count);
    for (id key in dictionary) Need([allowed containsObject:key]);
}
std::vector<float> PresentationRect(id value) {
    Need([value isKindOfClass:NSArray.class] && [value count] == 4);
    std::vector<float> result;
    for (id n in value) { double d = Number(n); Need(std::abs(d) <= 1000000 && double(float(d)) == d); result.push_back(float(d)); }
    Need(result[2] > result[0] && result[3] > result[1]); return result;
}
void Contained(FPDF_PAGE page, const std::vector<float>& bounds) {
    float l, b, r, t;
    if (!FPDFPage_GetCropBox(page, &l, &b, &r, &t)) Need(FPDFPage_GetMediaBox(page, &l, &b, &r, &t), 4);
    Need(bounds[0] >= l && bounds[1] >= b && bounds[2] <= r && bounds[3] <= t);
}
void SetTag(FPDF_DOCUMENT doc, FPDF_PAGEOBJECT object, NSString *tag) {
    Need([tag isKindOfClass:NSString.class] && [tag hasPrefix:@"org.ldupdf.presentation/v1/"] && tag.length <= 128);
    auto mark = FPDFPageObj_AddMark(object, "LDUPdfPresentation"); Need(mark != nullptr, 4);
    Need(FPDFPageObjMark_SetStringParam(doc, object, mark, "Tag", tag.UTF8String), 4);
}
Object NewObject(FPDF_DOCUMENT document, FPDF_PAGE page, NSDictionary *row) {
    NSString *kind = row[@"kind"], *text = row[@"text"];
    Need([kind isKindOfClass:NSString.class] && [text isKindOfClass:NSString.class]);
    const bool background = [kind isEqualToString:@"background"];
    Need(background || [@[@"watermark", @"header", @"footer", @"pageNumber", @"bates"] containsObject:kind]);
    Object object;
    if (background) {
        auto rect = PresentationRect(row[@"rect"]); Contained(page, rect);
        object.reset(FPDFPageObj_CreateNewRect(rect[0], rect[1], rect[2]-rect[0], rect[3]-rect[1]));
        Need(bool(object), 4); Need(FPDFPath_SetDrawMode(object.get(), FPDF_FILLMODE_WINDING, false), 4);
    } else {
        Need(text.length > 0 && text.length <= 4096);
        for (NSUInteger i = 0; i < text.length; ++i) Need([text characterAtIndex:i] >= 32 && [text characterAtIndex:i] <= 126);
        const double size = Number(row[@"size"]); Need(size > 0 && size <= 1296 && double(float(size)) == size);
        Need([row[@"position"] isKindOfClass:NSArray.class] && [row[@"position"] count] == 2);
        float x = static_cast<float>(Number(row[@"position"][0])), y = static_cast<float>(Number(row[@"position"][1]));
        Need(std::isfinite(x) && std::isfinite(y));
        object.reset(FPDFPageObj_NewTextObj(document, "Helvetica", static_cast<float>(size))); Need(bool(object), 4);
        std::vector<FPDF_WCHAR> characters(text.length+1, 0);
        for (NSUInteger i = 0; i < text.length; ++i) characters[i] = [text characterAtIndex:i];
        Need(FPDFText_SetText(object.get(), characters.data()), 4);
        const FS_MATRIX matrix{1, 0, 0, 1, x, y}; Need(FPDFPageObj_SetMatrix(object.get(), &matrix), 4);
        NSArray *bounds = Bounds(object.get());
        Contained(page, { [bounds[0] floatValue], [bounds[1] floatValue], [bounds[2] floatValue], [bounds[3] floatValue] });
    }
    Need([row[@"rgba"] isKindOfClass:NSArray.class] && [row[@"rgba"] count] == 4);
    unsigned int rgba[4]; for (int i=0; i<4; ++i) rgba[i] = static_cast<unsigned>(Integer(row[@"rgba"][i], 0, 255));
    Need(rgba[3] > 0 && FPDFPageObj_SetFillColor(object.get(), rgba[0], rgba[1], rgba[2], rgba[3]), 4);
    SetTag(document, object.get(), row[@"tag"]); return object;
}
}

NSDictionary *LDUPdfPresentationObjects(FPDF_DOCUMENT document, NSInteger *code) {
    @try { try {
        Need(document != nullptr, 4); int count = FPDF_GetPageCount(document); Need(count > 0 && count <= 1000, 2);
        NSMutableArray *pages = [NSMutableArray array];
        size_t total = 0;
        for (int ordinal = 0; ordinal < count; ++ordinal) {
            Page page(FPDF_LoadPage(document, ordinal)); Need(bool(page), 4);
            int objects = FPDFPage_CountObjects(page.get()); Need(objects >= 0 && objects <= 10000 && (total += objects) <= 50000, 2);
            NSMutableArray *rows = [NSMutableArray array];
            for (int index = 0; index < objects; ++index) {
                auto object = FPDFPage_GetObject(page.get(), index); Need(bool(object), 4);
                // Forms/images can be conserved on untouched pages; they cannot
                // be selected by this presentation-only authoring profile.
                NSString *tag = Tag(object);
                [rows addObject:@{ @"index": @(index), @"type": @(FPDFPageObj_GetType(object)),
                    @"bounds": Bounds(object), @"tag": tag ?: NSNull.null }];
            }
            [pages addObject:rows];
        }
        return @{ @"pages": pages };
    } catch (const Refusal& f) { if (code) *code=f.code; }
      catch (...) { if (code) *code=4; }
    } @catch (NSException *) { if (code) *code=4; }
    return nil;
}

NSInteger LDUPdfApplyPresentation(FPDF_DOCUMENT document, NSDictionary *plan, BOOL (^checkpoint)(void)) {
    @try { try {
        Keys(plan, [NSSet setWithArray:@[@"rows"]]);
        NSArray *rows = plan[@"rows"]; Need([rows isKindOfClass:NSArray.class] && rows.count > 0 && rows.count <= 64, 2);
        const int count = FPDF_GetPageCount(document); Need(count > 0 && count <= 1000, 2);
        std::set<int> seen;
        for (NSDictionary *row in rows) {
            if(checkpoint) Need(checkpoint(),3);
            int ordinal = Integer(row[@"page"], 0, count-1); Need(seen.insert(ordinal).second, 10);
            NSString *action = row[@"action"]; Need([action isKindOfClass:NSString.class]);
            Page page(FPDF_LoadPage(document, ordinal)); Need(bool(page), 4);
            if ([action isEqualToString:@"boxes"]) {
                Keys(row, [NSSet setWithArray:@[@"page", @"action", @"media", @"crop"]]);
                auto crop = PresentationRect(row[@"crop"]);
                if (row[@"media"] != NSNull.null) {
                    auto media = PresentationRect(row[@"media"]);
                    Need(crop[0] >= media[0] && crop[1] >= media[1] && crop[2] <= media[2] && crop[3] <= media[3]);
                    FPDFPage_SetMediaBox(page.get(), media[0], media[1], media[2], media[3]);
                } else { Contained(page.get(), crop); }
                FPDFPage_SetCropBox(page.get(), crop[0], crop[1], crop[2], crop[3]);
                continue; // No content object was changed. Do not regenerate it.
            }
#if DEBUG
            // Fixed qualification corruption, not a product/wire editing
            // action. Borrow the current RunStage document and its full save.
            if ([action isEqualToString:@"qualificationFillAlpha"]) {
                Keys(row, [NSSet setWithArray:@[@"page", @"action", @"index", @"expectedTag", @"expectedBounds", @"alpha"]]);
                int countObjects = FPDFPage_CountObjects(page.get()); Need(countObjects > 0 && countObjects <= 10000, 2);
                int index = Integer(row[@"index"], 0, countObjects-1);
                NSString *expectedTag = row[@"expectedTag"];
                Need([expectedTag isKindOfClass:NSString.class] && [expectedTag hasPrefix:@"org.ldupdf.presentation/v1/"] && expectedTag.length <= 128, 10);
                auto selected = FPDFPage_GetObject(page.get(), index); Need(selected != nullptr, 10);
                Need([Tag(selected) isEqual:expectedTag] && [Bounds(selected) isEqual:row[@"expectedBounds"]], 10);
                Need(FPDFPageObj_GetType(selected) == FPDF_PAGEOBJ_PATH || FPDFPageObj_GetType(selected) == FPDF_PAGEOBJ_TEXT);
                const int alpha = Integer(row[@"alpha"], 0, 255);
                Need(alpha == 255 || alpha == 179); // default 1, or wrong ~0.7
                unsigned int red, green, blue, previousAlpha;
                Need(FPDFPageObj_GetFillColor(selected, &red, &green, &blue, &previousAlpha), 4);
                Need(previousAlpha != static_cast<unsigned int>(alpha));
                Need(FPDFPageObj_SetFillColor(selected, red, green, blue, static_cast<unsigned int>(alpha)), 4);
                Need(FPDFPage_GenerateContent(page.get()), 4);
                continue; // page still owns selected; no destruction/transfer
            }
#endif
            Need([@[@"add", @"edit", @"remove"] containsObject:action]);
            NSSet *keys = [NSSet setWithArray:@[@"page", @"action", @"index", @"expectedTag", @"expectedBounds"]];
            if (![action isEqualToString:@"remove"]) keys = [keys setByAddingObjectsFromArray:@[@"kind", @"text", @"size", @"position", @"rect", @"rgba", @"tag"]];
            Keys(row, keys);
            int countObjects = FPDFPage_CountObjects(page.get()); Need(countObjects >= 0 && countObjects <= 10000, 2);
            int index = Integer(row[@"index"], 0, countObjects);
            Object replacement;
            if (![action isEqualToString:@"remove"]) replacement = NewObject(document, page.get(), row);
            if (![action isEqualToString:@"add"]) {
                Need(index < countObjects, 10);
                auto selected = FPDFPage_GetObject(page.get(), index); Need(selected != nullptr, 10);
                NSString *tag = Tag(selected);
                Need(row[@"expectedTag"] == NSNull.null ? tag == nil : [tag isEqual:row[@"expectedTag"]], 10);
                Need([Bounds(selected) isEqual:row[@"expectedBounds"]], 10);
                Need(FPDFPageObj_GetType(selected) == FPDF_PAGEOBJ_PATH || FPDFPageObj_GetType(selected) == FPDF_PAGEOBJ_TEXT);
                Need(FPDFPage_RemoveObject(page.get(), selected), 4);
                FPDFPageObj_Destroy(selected); // no live FPDF_TEXTPAGE exists
            }
            if (replacement) {
                // AtIndex's public header transfers ownership back to PDFium.
                auto inserted = replacement.release();
                if (!FPDFPage_InsertObjectAtIndex(page.get(), inserted, static_cast<size_t>(index))) {
                    // The public AtIndex contract transfers ownership to PDFium.
                    // Never destroy a transferred object again on failure.
                    throw Refusal{4};
                }
            }
            Need(FPDFPage_GenerateContent(page.get()), 4); // before page closes
        }
        return 0;
    } catch (const Refusal& f) { return f.code; } catch (...) { return 4; }
    } @catch (NSException *) { return 4; }
}
