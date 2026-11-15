#import "ImageEditingNative.h"
#include <PDFium/fpdf_edit.h>
#include <PDFium/fpdf_ppo.h>
#include <PDFium/fpdf_transformpage.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <vector>

namespace {
struct Refusal { NSInteger code; };
void Require(bool ok, NSInteger code = 4) { if (!ok) throw Refusal{code}; }
template<class H, void (*Close)(H)> struct Owner {
    H value = nullptr;
    explicit Owner(H handle = nullptr) : value(handle) {}
    ~Owner() { if (value) Close(value); }
    Owner(const Owner&) = delete; Owner& operator=(const Owner&) = delete;
    H release() { auto result = value; value = nullptr; return result; }
};
using Page = Owner<FPDF_PAGE, FPDF_ClosePage>;
using Document = Owner<FPDF_DOCUMENT, FPDF_CloseDocument>;
using Object = Owner<FPDF_PAGEOBJECT, FPDFPageObj_Destroy>;
using Bitmap = Owner<FPDF_BITMAP, FPDFBitmap_Destroy>;
using XObject = Owner<FPDF_XOBJECT, FPDF_CloseXObject>;
using Clip = Owner<FPDF_CLIPPATH, FPDF_DestroyClipPath>;
using Matrix = std::array<double,6>;
Matrix Numbers(id value, size_t count) {
    Require([value isKindOfClass:NSArray.class] && [(NSArray*)value count] == count,5);
    Matrix result{};
    for (size_t i=0;i<count;++i) {
        id number = value[i]; Require([number isKindOfClass:NSNumber.class],5);
        result[i] = [number doubleValue]; Require(std::isfinite(result[i]) && std::abs(result[i]) <= 1e7,5);
    }
    if (count == 6) Require(std::abs(result[0]*result[3]-result[1]*result[2]) >= 1e-8,5);
    return result;
}
bool Near(double x,double y) { return std::abs(x-y) <= 1e-5 * std::max({1.,std::abs(x),std::abs(y)}); }
void MatrixMatches(FPDF_PAGEOBJECT object, const Matrix& expected) {
    FS_MATRIX actual{}; Require(FPDFPageObj_GetMatrix(object,&actual));
    const double m[] = {actual.a,actual.b,actual.c,actual.d,actual.e,actual.f};
    for (size_t i=0;i<6;++i) Require(Near(m[i],expected[i]),10);
}
void SetMatrix(FPDF_PAGEOBJECT object,const Matrix& m) {
    FS_MATRIX native{static_cast<float>(m[0]),static_cast<float>(m[1]),static_cast<float>(m[2]),
        static_cast<float>(m[3]),static_cast<float>(m[4]),static_cast<float>(m[5])};
    Require(FPDFPageObj_SetMatrix(object,&native)); MatrixMatches(object,m);
}
FPDF_PAGEOBJECT ImageIn(FPDF_PAGEOBJECT object) {
    Require(object,10);
    if (FPDFPageObj_GetType(object) == FPDF_PAGEOBJ_IMAGE) return object;
    Require(FPDFPageObj_GetType(object) == FPDF_PAGEOBJ_FORM && FPDFFormObj_CountObjects(object) == 1,5);
    auto child = FPDFFormObj_GetObject(object,0);
    Require(child && FPDFPageObj_GetType(child) == FPDF_PAGEOBJ_IMAGE,5);
    MatrixMatches(child,Matrix{1,0,0,1,0,0}); return child;
}
void Bind(FPDF_PAGEOBJECT top, NSDictionary* p) {
    MatrixMatches(top,Numbers(p[@"beforeMatrix"],6));
    auto image = ImageIn(top); unsigned width=0,height=0;
    Require(FPDFImageObj_GetImagePixelSize(image,&width,&height));
    Require(width == [p[@"sourceWidth"] unsignedIntValue] && height == [p[@"sourceHeight"] unsignedIntValue],10);
    NSData* expected=p[@"sourceBytes"]; Require([expected isKindOfClass:NSData.class] && expected.length && expected.length<=16*1024*1024,5);
    const bool jpeg=[p[@"sourceJPEG"] boolValue];
    const unsigned long size=jpeg ? FPDFImageObj_GetImageDataRaw(image,nullptr,0) : FPDFImageObj_GetImageDataDecoded(image,nullptr,0);
    Require(size==expected.length,10); std::vector<uint8_t> actual(size);
    const auto copied=jpeg ? FPDFImageObj_GetImageDataRaw(image,actual.data(),size) : FPDFImageObj_GetImageDataDecoded(image,actual.data(),size);
    Require(copied==size && std::memcmp(actual.data(),expected.bytes,size)==0,10);
    Require(!FPDFPageObj_HasTransparency(top) && !FPDFPageObj_HasTransparency(image),5);
}
struct JPEGSource {
    NSData* data;
    static int Read(void* context,unsigned long position,unsigned char* bytes,unsigned long count) {
        auto& source=*static_cast<JPEGSource*>(context);
        if (position>source.data.length || count>source.data.length-position) return 0;
        std::memcpy(bytes,static_cast<const uint8_t*>(source.data.bytes)+position,count); return 1;
    }
};
FPDF_PAGEOBJECT NewImage(FPDF_DOCUMENT document,NSDictionary* p) {
    const NSInteger width=[p[@"width"] integerValue],height=[p[@"height"] integerValue];
    Require(width>0 && height>0 && width<=4096 && height<=4096 && width*height<=4194304,2);
    Object image(FPDFPageObj_NewImageObj(document)); Require(image.value);
    NSData* jpeg=p[@"jpeg"];
    if ([jpeg isKindOfClass:NSData.class]) {
        Require(jpeg.length>0 && jpeg.length<=16*1024*1024,2);
        JPEGSource source{jpeg}; FPDF_FILEACCESS access{static_cast<unsigned long>(jpeg.length),&JPEGSource::Read,&source};
        Require(FPDFImageObj_LoadJpegFileInline(nullptr,0,image.value,&access));
    } else {
        NSData* pixels=p[@"pixels"];
        Require([pixels isKindOfClass:NSData.class] && pixels.length==static_cast<NSUInteger>(width*height*4),5);
        Bitmap bitmap(FPDFBitmap_CreateEx(static_cast<int>(width),static_cast<int>(height),FPDFBitmap_BGRx,
            const_cast<void*>(pixels.bytes),static_cast<int>(width*4))); Require(bitmap.value);
        Require(FPDFImageObj_SetBitmap(nullptr,0,image.value,bitmap.value));
    }
    unsigned w=0,h=0; Require(FPDFImageObj_GetImagePixelSize(image.value,&w,&h) && w==width && h==height);
    return image.release();
}
FPDF_PAGEOBJECT NewOccurrence(FPDF_DOCUMENT destination,NSDictionary* p,const Matrix& matrix) {
    auto crop=Numbers(p[@"crop"],4);
    Require(crop[0]>=0 && crop[1]>=0 && crop[2]>0 && crop[3]>0 && crop[0]+crop[2]<=1 && crop[1]+crop[3]<=1,5);
    if (crop[0]==0 && crop[1]==0 && crop[2]==1 && crop[3]==1) {
        Object image(NewImage(destination,p)); SetMatrix(image.value,matrix); return image.release();
    }
    // Public PDFium form import gives this ONE image its own clip scope. Never
    // call InsertClipPath on the user's page, where it would clip all canaries.
    Document scratch(FPDF_CreateNewDocument()); Require(scratch.value);
    {
        Page page(FPDFPage_New(scratch.value,0,1,1)); Require(page.value);
        Object image(NewImage(scratch.value,p)); SetMatrix(image.value,Matrix{1,0,0,1,0,0});
        Require(FPDFPage_InsertObject(page.value,image.release()));
        Require(FPDFPage_GenerateContent(page.value));
        Clip clip(FPDF_CreateClipPath(static_cast<float>(crop[0]),static_cast<float>(crop[1]),
            static_cast<float>(crop[0]+crop[2]),static_cast<float>(crop[1]+crop[3]))); Require(clip.value);
        // Insert AFTER generation; no subsequent generation may discard this
        // content-level clip. Reopening the saved candidate is independent.
        FPDFPage_InsertClipPath(page.value,clip.value);
    }
    XObject xobject(FPDF_NewXObjectFromPage(destination,scratch.value,0)); Require(xobject.value);
    Object form(FPDF_NewFormObjectFromXObject(xobject.value)); Require(form.value);
    SetMatrix(form.value,matrix); return form.release();
}
}

NSInteger LDUPdfApplyImageEdit(FPDF_DOCUMENT document,NSDictionary* p) {
    @try { try {
        Require(document && [p isKindOfClass:NSDictionary.class],5);
        const int ordinal=[p[@"page"] intValue], index=[p[@"index"] intValue];
        Require(ordinal>=0 && ordinal<FPDF_GetPageCount(document),10);
        Page page(FPDF_LoadPage(document,ordinal)); Require(page.value);
        const int count=FPDFPage_CountObjects(page.value); Require(count>=0 && count<=512,2);
        NSString* mode=p[@"mode"]; Require([mode isKindOfClass:NSString.class],5);
        const bool add=[mode isEqualToString:@"add"];
        FPDF_PAGEOBJECT original=nullptr;
        if (!add) {
            Require(index>=0 && index<count,10); original=FPDFPage_GetObject(page.value,index); Bind(original,p);
        }
        if ([mode isEqualToString:@"transform"]) {
            // Matrix for our form wrapper maps intrinsic coordinates. A direct
            // source image is admitted only with NO object clip (CG verifier).
            SetMatrix(original,Numbers(p[@"matrix"],6));
        } else if ([mode isEqualToString:@"remove"]) {
            Require(FPDFPage_RemoveObject(page.value,original)); Object removed(original);
        } else {
            Require(add || [mode isEqualToString:@"replace"] || [mode isEqualToString:@"crop"],5);
            Object replacement(NewOccurrence(document,p,Numbers(p[@"matrix"],6)));
            if (original) { Require(FPDFPage_RemoveObject(page.value,original)); Object removed(original); }
            // Indexed insertion retains original z-order; only a selected
            // occurrence is detached. Shared image resources are never edited.
            auto consumed=replacement.release();
            Require(FPDFPage_InsertObjectAtIndex(page.value,consumed,add?count:index));
        }
        Require(FPDFPage_GenerateContent(page.value)); return 0;
    } catch (const Refusal& failure) { return failure.code; }
      catch (...) { return 4; }
    } @catch (NSException *exception) { return 4; }
}
