#import "ContentEditProbe.h"
#if DEBUG
#include <PDFium/fpdf_edit.h>
#include <PDFium/fpdf_text.h>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <string>
#include <utility>
#include <vector>

namespace {
struct Refusal { NSInteger code; };
void Require(bool condition, NSInteger code = 4) { if (!condition) throw Refusal{code}; }

template<typename H, void (*Close)(H)> struct Owner {
    H value;
    explicit Owner(H h = nullptr) : value(h) {}
    ~Owner() { if (value) Close(value); }
    Owner(const Owner&) = delete;
    Owner& operator=(const Owner&) = delete;
    H release() { H h = value; value = nullptr; return h; }
    void reset() { if (value) Close(value); value = nullptr; }
};
using Page = Owner<FPDF_PAGE, FPDF_ClosePage>;
using Text = Owner<FPDF_TEXTPAGE, FPDFText_ClosePage>;
using Object = Owner<FPDF_PAGEOBJECT, FPDFPageObj_Destroy>;
using Bitmap = Owner<FPDF_BITMAP, FPDFBitmap_Destroy>;

// Revision-local handle table. Invalidate the text cache BEFORE RemoveObject;
// advance generation after success. An old locator never dereferences its raw
// pointer, even if the allocator later reuses that address for a new object.
struct Token { uint64_t generation; int index; };
struct Selection {
    FPDF_PAGE page;
    uint64_t generation = 1;
    Text text;
    explicit Selection(FPDF_PAGE p) : page(p), text(FPDFText_LoadPage(p)) { Require(text.value); }
    FPDF_PAGEOBJECT resolve(Token token) {
        Require(token.generation == generation, 10);
        Require(token.index >= 0 && token.index < FPDFPage_CountObjects(page), 10);
        auto object = FPDFPage_GetObject(page, token.index); Require(object, 10); return object;
    }
    void remove(Token token) {
        auto object = resolve(token);
        text.reset(); // Pinned API: all text-page handles become invalid on removal.
        Require(FPDFPage_RemoveObject(page, object));
        Object removed(object); // Successful removal transfers ownership to caller.
        ++generation;
    }
    void refresh() { Require(!text.value); text.value = FPDFText_LoadPage(page); Require(text.value); }
};

int First(FPDF_PAGE page, int type) {
    const int count = FPDFPage_CountObjects(page); Require(count > 0 && count <= 64);
    for (int i = 0; i < count; ++i) if (FPDFPageObj_GetType(FPDFPage_GetObject(page, i)) == type) return i;
    throw Refusal{5};
}
void Insert(FPDF_PAGE page, Object& object) {
    // Pinned header: InsertObject consumes on success AND frees on failure.
    FPDF_PAGEOBJECT consumed = object.release(); Require(FPDFPage_InsertObject(page, consumed));
}
void ReplaceText(FPDF_DOCUMENT document, FPDF_PAGE page, bool stale) {
    Selection selection(page);
    const Token old{selection.generation, First(page, FPDF_PAGEOBJ_TEXT)};
    auto original = selection.resolve(old);
    FS_MATRIX matrix{}; Require(FPDFPageObj_GetMatrix(original, &matrix));
    Require(std::isfinite(matrix.a) && std::isfinite(matrix.b) && std::isfinite(matrix.c) &&
        std::isfinite(matrix.d) && std::isfinite(matrix.e) && std::isfinite(matrix.f));
    // Narrow feasibility fixture: horizontal 18pt standard Helvetica only.
    // Arbitrary font shaping/reflow belongs to T033; never claim it here.
    Require(matrix.a == 1 && matrix.b == 0 && matrix.c == 0 && matrix.d == 1, 5);
    Object replacement(FPDFPageObj_NewTextObj(document, "Helvetica", 18)); Require(replacement.value);
    const unsigned short replacementText[] = {'N','E','W','_','T','0','1','6',0};
    Require(FPDFText_SetText(replacement.value, replacementText));
    Require(FPDFPageObj_SetFillColor(replacement.value, 0, 0, 0, 255));
    FPDFPageObj_Transform(replacement.value, matrix.a, matrix.b, matrix.c, matrix.d, matrix.e, matrix.f);
    selection.remove(old);
    Insert(page, replacement);
    selection.refresh(); // Fresh extraction cache, never the invalidated handle.
    if (stale) {
        // Actual second edit admission uses the same resolver as the first one.
        // It must throw revisionConflict before any PDFium access to the old token.
        (void)selection.resolve(old);
        throw Refusal{4}; // A broken resolver must not manufacture the expected code.
    }
    const int count = FPDFText_CountChars(selection.text.value); Require(count > 0 && count <= 4096);
    std::u16string extracted;
    for (int i = 0; i < count; ++i) {
        const unsigned unicode = FPDFText_GetUnicode(selection.text.value, i);
        Require(unicode <= 0xffff); extracted.push_back(static_cast<char16_t>(unicode));
    }
    Require(extracted.find(u"NEW_T016") != std::u16string::npos);
    Require(extracted.find(u"OLD_T016") == std::u16string::npos);
}
void ReplaceImage(FPDF_DOCUMENT document, FPDF_PAGE page) {
    const int index = First(page, FPDF_PAGEOBJ_IMAGE);
    auto original = FPDFPage_GetObject(page, index); Require(original);
    FS_MATRIX matrix{}; Require(FPDFPageObj_GetMatrix(original, &matrix));
    Object replacement(FPDFPageObj_NewImageObj(document)); Require(replacement.value);
    Bitmap bitmap(FPDFBitmap_Create(2, 2, 0)); Require(bitmap.value);
    Require(FPDFBitmap_FillRect(bitmap.value, 0, 0, 2, 2, 0xff0000ff));
    // A NEW image object owns NEW pixels; never SetBitmap on the shared source.
    Require(FPDFImageObj_SetBitmap(nullptr, 0, replacement.value, bitmap.value));
    Require(FPDFImageObj_SetMatrix(replacement.value, matrix.a, matrix.b, matrix.c, matrix.d, matrix.e, matrix.f));
    Require(FPDFPage_RemoveObject(page, original));
    Object removed(original);
    Insert(page, replacement);
}
}

NSInteger LDUPdfApplyContentEditProbe(FPDF_DOCUMENT document, NSString *mode) {
    @try { try {
        Require(document && FPDF_GetPageCount(document) == 2, 5);
        Page page(FPDF_LoadPage(document, 0)); Require(page.value);
        if ([mode isEqualToString:@"editText"] || [mode isEqualToString:@"editStaleHandle"] ||
            [mode isEqualToString:@"editLoseUntouchedImage"]) {
            ReplaceText(document, page.value, [mode isEqualToString:@"editStaleHandle"]);
            if ([mode isEqualToString:@"editLoseUntouchedImage"]) {
                // Paired loss on page 2, outside the selected page. Its COMPLETE
                // inventory must reject even if PDFium isolates SetBitmap itself.
                Page untouched(FPDF_LoadPage(document, 1)); Require(untouched.value);
                auto image = FPDFPage_GetObject(untouched.value, First(untouched.value, FPDF_PAGEOBJ_IMAGE));
                Bitmap pixels(FPDFBitmap_Create(2, 2, 0)); Require(pixels.value);
                Require(FPDFBitmap_FillRect(pixels.value, 0, 0, 2, 2, 0xff00ff00));
                FPDF_PAGE loaded[] = {untouched.value}; Require(FPDFImageObj_SetBitmap(loaded, 1, image, pixels.value));
                Require(FPDFPage_GenerateContent(untouched.value));
            }
        } else if ([mode isEqualToString:@"editImage"]) {
            ReplaceImage(document, page.value);
        } else { return 5; }
        // Generate BEFORE closing this loaded page; otherwise PDFium can discard
        // the in-memory object edits. RunStage then full-saves the live document.
        Require(FPDFPage_GenerateContent(page.value));
        return 0;
    } catch (const Refusal& error) { return error.code; }
      catch (...) { return 4; }
    } @catch (NSException *exception) { return 4; }
}
#endif
