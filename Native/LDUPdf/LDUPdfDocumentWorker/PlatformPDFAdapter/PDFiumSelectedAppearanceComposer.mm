#import "PDFiumSelectedAppearanceComposer.h"
#if DEBUG
#include <PDFium/fpdf_annot.h>
#include <PDFium/fpdf_edit.h>
#include <PDFium/fpdf_ppo.h>
#include <cmath>

namespace {
struct Refusal { NSInteger code; };
void Require(bool condition, NSInteger code = 4) { if (!condition) throw Refusal{code}; }

template<typename H, void (*Close)(H)> struct Owner {
    H value;
    explicit Owner(H h) : value(h) {}
    ~Owner() { if (value) Close(value); }
    Owner(const Owner&) = delete;
    Owner& operator=(const Owner&) = delete;
    H release() { H result = value; value = nullptr; return result; }
};
using Document = Owner<FPDF_DOCUMENT, FPDF_CloseDocument>;
using Page = Owner<FPDF_PAGE, FPDF_ClosePage>;
using XObject = Owner<FPDF_XOBJECT, FPDF_CloseXObject>;
using Object = Owner<FPDF_PAGEOBJECT, FPDFPageObj_Destroy>;
}

NSInteger LDUPdfAppendSelectedAppearance(FPDF_DOCUMENT document, NSData *overlayPDF, int pageIndex) {
    @try { try {
        Require(document && pageIndex >= 0 && pageIndex < FPDF_GetPageCount(document), 5);
        Require(overlayPDF.length > 0 && overlayPDF.length <= 16u * 1024u * 1024u, 2);
        // NSData remains alive until all source-page/XObject handles are closed.
        // The caller already owns the single initialized library and process lock.
        Document overlay(FPDF_LoadMemDocument64(overlayPDF.bytes, overlayPDF.length, nullptr));
        Require(overlay.value && FPDF_GetPageCount(overlay.value) == 1, 5);
        Page source(FPDF_LoadPage(overlay.value, 0));
        Page destination(FPDF_LoadPage(document, pageIndex));
        Require(source.value && destination.value);
        Require(FPDFPage_GetRotation(source.value) == 0 && FPDFPage_GetRotation(destination.value) == 0, 5);
        Require(FPDFPage_GetAnnotCount(source.value) == 0, 5);
        const float width = FPDF_GetPageWidthF(destination.value), height = FPDF_GetPageHeightF(destination.value);
        Require(std::isfinite(width) && std::isfinite(height) && width > 0 && height > 0, 5);
        Require(width == FPDF_GetPageWidthF(source.value) && height == FPDF_GetPageHeightF(source.value), 5);
        const int count = FPDFPage_CountObjects(source.value);
        Require(count > 0 && count <= 4096, 2);
        XObject xobject(FPDF_NewXObjectFromPage(document, overlay.value, 0));
        Require(xobject.value);
        Object form(FPDF_NewFormObjectFromXObject(xobject.value));
        Require(form.value);
        // Pinned InsertObject contract consumes the object, freeing on failure.
        // Release our owner BEFORE insertion so either path has exactly one owner.
        FPDF_PAGEOBJECT consumed = form.release();
        Require(FPDFPage_InsertObject(destination.value, consumed));
        // Generate BEFORE closing/reloading the mutated page; otherwise its
        // unsaved object list may be lost. RunStage retains its regeneration
        // check and full save after this helper has released every handle.
        Require(FPDFPage_GenerateContent(destination.value));
        // XObject closes before destination document; page before overlay doc.
        return 0;
    } catch (const Refusal& failure) { return failure.code; }
      catch (...) { return 4; }
    } @catch (NSException *exception) { return 4; }
}
#endif
