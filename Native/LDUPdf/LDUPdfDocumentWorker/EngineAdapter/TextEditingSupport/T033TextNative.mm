#import "T033TextNative.h"
#import <CoreText/CoreText.h>
#import <CommonCrypto/CommonDigest.h>
#include <PDFium/fpdf_edit.h>
#include <PDFium/fpdf_text.h>
#include <PDFium/fpdf_transformpage.h>
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <map>
#include <set>
#include <vector>

namespace {
struct Refusal { NSInteger code; };
void Need(bool b, NSInteger code = 5) { if (!b) throw Refusal{code}; }
void Safe(BOOL (^safe)(void)) { Need(safe && safe(), 3); }
template<typename H, void (*Close)(H)> struct Owner {
    H value = nullptr;
    explicit Owner(H h = nullptr) : value(h) {}
    ~Owner() { reset(); }
    Owner(const Owner&) = delete; Owner& operator=(const Owner&) = delete;
    void reset() { if (value) Close(value); value = nullptr; }
    H release() { auto h = value; value = nullptr; return h; }
};
using Page = Owner<FPDF_PAGE, FPDF_ClosePage>;
using Text = Owner<FPDF_TEXTPAGE, FPDFText_ClosePage>;
using Object = Owner<FPDF_PAGEOBJECT, FPDFPageObj_Destroy>;
using Font = Owner<FPDF_FONT, FPDFFont_Close>;
void ReleaseProvider(CGDataProviderRef x) { CGDataProviderRelease(x); }
void ReleaseFont(CGFontRef x) { CGFontRelease(x); }
void ReleaseCTFont(CTFontRef x) { CFRelease(x); }
void ReleaseTypesetter(CTTypesetterRef x) { CFRelease(x); }
void ReleaseLine(CTLineRef x) { CFRelease(x); }
void ReleaseContext(CGContextRef x) { CGContextRelease(x); }
using BitmapContext = Owner<CGContextRef, ReleaseContext>;
using Provider = Owner<CGDataProviderRef, ReleaseProvider>;
using GraphicsFont = Owner<CGFontRef, ReleaseFont>;
using CTFontOwner = Owner<CTFontRef, ReleaseCTFont>;
using Typesetter = Owner<CTTypesetterRef, ReleaseTypesetter>;
using Line = Owner<CTLineRef, ReleaseLine>;
NSString *Hash(NSData *data) {
    Need(data.length <= 16 * 1024 * 1024, 2);
    unsigned char digest[CC_SHA256_DIGEST_LENGTH]; CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *s = [NSMutableString stringWithCapacity:64];
    for (auto v : digest) [s appendFormat:@"%02x", v]; return s;
}
NSString *HashValue(id value) {
    Need([NSJSONSerialization isValidJSONObject:value]);
    NSData *bytes = [NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingSortedKeys error:nil];
    Need(bytes); return Hash(bytes);
}
uint16_t U16(const uint8_t *p) { return uint16_t(p[0]) << 8 | p[1]; }
uint32_t U32(const uint8_t *p) { return uint32_t(U16(p)) << 16 | U16(p+2); }
// Narrow complete TrueType SFNT, no TTC/OTC/CFF/variable font or external data.
// Refuse restricted/bitmap-only embedding. Entire font is embedded, no subsetting.
void FontProfile(NSData *data) {
    Need(data.length >= 12 && data.length <= 262144, 2);
    auto p = static_cast<const uint8_t *>(data.bytes);
    Need(U32(p) == 0x00010000);
    unsigned count = U16(p+4); Need(count > 0 && count <= 128 && 12 + count*16 <= data.length);
    std::set<uint32_t> tags; std::vector<std::pair<size_t,size_t>> ranges;
    bool glyf = false, cmap = false, head = false, rights = false;
    for (unsigned i = 0; i < count; ++i) {
        auto entry = p + 12 + i*16; uint32_t tag = U32(entry), start = U32(entry+8), length = U32(entry+12);
        Need(tags.insert(tag).second && start >= 12+count*16 && start % 4 == 0 && start <= data.length && length <= data.length-start);
        for (auto r : ranges) Need(start+length <= r.first || start >= r.second);
        ranges.emplace_back(start, start+length);
        if (tag == 0x676c7966) glyf = true;
        if (tag == 0x636d6170) cmap = true;
        if (tag == 0x68656164) { Need(length >= 54); head = true; }
        if (tag == 0x4f532f32) { Need(length >= 10); Need((U16(p+start+8) & (0x0002 | 0x0200)) == 0, 8); rights = true; }
        Need(tag != 0x66766172 && tag != 0x43464620 && tag != 0x43464632);
    }
    Need(glyf && cmap && head && rights);
}
double Number(id n) { Need([n isKindOfClass:NSNumber.class]); double v = [n doubleValue]; Need(std::isfinite(v) && std::abs(v) <= 100000); return v; }
NSArray *Numbers(id value, NSUInteger count) {
    Need([value isKindOfClass:NSArray.class] && [value count] == count);
    for (id n in value) (void)Number(n); return value;
}
NSString *UnicodeHex(NSString *text) {
    Need(text.length > 0 && text.length <= 32);
    NSMutableString *value = [NSMutableString string];
    for (NSUInteger i = 0; i < text.length; ++i) [value appendFormat:@"%04X", [text characterAtIndex:i]];
    return value;
}
NSDictionary *Layout(NSData *data, NSString *text, NSDictionary *style, NSArray *box, NSArray *origin, BOOL (^safe)(void)) {
    Safe(safe); FontProfile(data);
    Need([text isKindOfClass:NSString.class] && text.length > 0 && [text lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= 4096, 2);
    Need([text rangeOfString:[NSString stringWithFormat:@"%C",(unichar)0]].location == NSNotFound);
    Numbers(box,4); Numbers(origin,2);
    double left = Number(box[0]), bottom = Number(box[1]), width = Number(box[2]), height = Number(box[3]);
    double x = Number(origin[0]), y = Number(origin[1]), size = Number(style[@"size"]);
    Need(width > 0 && height > 0 && size > 0 && size <= 1296 && x >= left && x <= left+width && y >= bottom && y <= bottom+height);
    NSString *alignment = style[@"alignment"] ?: @"left";
    Need([@[@"left", @"center", @"right"] containsObject:alignment]); // Justification has no measured profile yet.
    Provider provider(CGDataProviderCreateWithCFData((__bridge CFDataRef)data)); Need(provider.value);
    GraphicsFont graphics(CGFontCreateWithDataProvider(provider.value)); Need(graphics.value);
    CTFontOwner font(CTFontCreateWithGraphicsFont(graphics.value, size, nullptr, nullptr)); Need(font.value);
    NSString *actual = CFBridgingRelease(CTFontCopyPostScriptName(font.value)); Need(actual.length > 0 && actual.length <= 256);
    // Check the actual supplied cmap before typesetting. Never accept a cascade
    // font; inspect every run font again after shaping (including ligatures).
    std::vector<UniChar> characters(text.length); std::vector<CGGlyph> covered(text.length);
    [text getCharacters:characters.data() range:NSMakeRange(0,text.length)];
    Need(CTFontGetGlyphsForCharacters(font.value,characters.data(),covered.data(),text.length));
    NSAttributedString *attributed = [[NSAttributedString alloc] initWithString:text attributes:@{
        (__bridge NSString *)kCTFontAttributeName:(__bridge id)font.value,
        (__bridge NSString *)kCTKernAttributeName:@0,
        (__bridge NSString *)kCTForegroundColorFromContextAttributeName:@YES}];
    Typesetter typesetter(CTTypesetterCreateWithAttributedString((__bridge CFAttributedStringRef)attributed)); Need(typesetter.value);
    NSMutableArray *lines = [NSMutableArray array], *mapping = [NSMutableArray array], *clusters = [NSMutableArray array];
    NSMutableData *gidMap = [NSMutableData dataWithLength:2];
    const size_t pixels = 128;
    std::vector<uint8_t> preview(pixels*pixels*4,255);
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB(); Need(space);
    BitmapContext bitmap(CGBitmapContextCreate(preview.data(),pixels,pixels,8,pixels*4,space,
        kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big)); CGColorSpaceRelease(space); Need(bitmap.value);
    double scale = pixels/std::max(width,height);
    CGContextScaleCTM(bitmap.value,scale,scale); CGContextTranslateCTM(bitmap.value,-left,-bottom);
    NSArray *inkColor = Numbers(style[@"color"],4);
    for (id n in inkColor) Need(Number(n) >= 0 && Number(n) <= 1);
    Need(Number(inkColor[3]) == 1);
    CGContextSetRGBFillColor(bitmap.value,Number(inkColor[0]),Number(inkColor[1]),Number(inkColor[2]),1);
    NSUInteger start = 0; uint32_t cid = 0;
    while (start < text.length) {
        Safe(safe); Need(lines.count < 256,2);
        CFIndex count = CTTypesetterSuggestLineBreak(typesetter.value, start, left+width-x);
        Need(count > 0 && (NSUInteger)count <= text.length-start);
        NSRange range = NSMakeRange(start,count);
        // Controls/newlines need a separate paragraph contract. Never drop them.
        Need([[text substringWithRange:range] rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location == NSNotFound);
        Line line(CTTypesetterCreateLine(typesetter.value, CFRangeMake(start,count))); Need(line.value);
        CGFloat ascent = 0, descent = 0, leading = 0;
        double advance = CTLineGetTypographicBounds(line.value, &ascent, &descent, &leading);
        const double trailing = CTLineGetTrailingWhitespaceWidth(line.value);
        Need(std::isfinite(advance) && std::isfinite(trailing) && trailing >= 0 &&
             advance-trailing <= left+width-x+0.001 && advance > 0);
        double flush = [alignment isEqualToString:@"right"] ? 1 : [alignment isEqualToString:@"center"] ? .5 : 0;
        double offset = CTLineGetPenOffsetForFlush(line.value,flush,left+width-x);
        Need(y+ascent <= bottom+height && y-descent >= bottom);
        struct Glyph { CGGlyph gid; CFIndex index; CGPoint point; };
        std::vector<Glyph> glyphs; bool hasRTL = false;
        CFArrayRef runs = CTLineGetGlyphRuns(line.value); Need(CFArrayGetCount(runs) <= 256,2);
        for (CFIndex r = 0; r < CFArrayGetCount(runs); ++r) {
            Safe(safe);
            auto run = static_cast<CTRunRef>(CFArrayGetValueAtIndex(runs,r));
            hasRTL = hasRTL || (CTRunGetStatus(run) & kCTRunStatusRightToLeft);
            auto attributes = CTRunGetAttributes(run);
            auto runFont = static_cast<CTFontRef>(CFDictionaryGetValue(attributes,kCTFontAttributeName)); Need(runFont);
            GraphicsFont actualFont(CTFontCopyGraphicsFont(runFont,nullptr)); Need(actualFont.value && CFEqual(actualFont.value,graphics.value));
            CGAffineTransform transform = CTRunGetTextMatrix(run); Need(CGAffineTransformIsIdentity(transform));
            CFIndex n = CTRunGetGlyphCount(run); Need(n > 0 && n <= 4096 && glyphs.size()+n <= 4096,2);
            std::vector<CGGlyph> ids(n); std::vector<CFIndex> indices(n); std::vector<CGPoint> points(n);
            CTRunGetGlyphs(run,CFRangeMake(0,n),ids.data()); CTRunGetStringIndices(run,CFRangeMake(0,n),indices.data());
            CTRunGetPositions(run,CFRangeMake(0,n),points.data());
            for (CFIndex i = 0; i < n; ++i) {
                Need(ids[i] != 0 && indices[i] >= (CFIndex)start && indices[i] < (CFIndex)(start+count));
                Need(std::isfinite(points[i].x) && points[i].y == 0);
                CGRect ink = CTFontGetBoundingRectsForGlyphs(runFont,kCTFontOrientationHorizontal,&ids[i],nullptr,1);
                Need(!CGRectIsNull(ink) && !CGRectIsInfinite(ink));
                // Trailing spaces remain real mapped glyphs in the PDF and
                // Unicode extraction, but have no ink to constrain to the box.
                if (!CGRectIsEmpty(ink)) Need(x+offset+points[i].x+CGRectGetMinX(ink) >= left-0.001 && x+offset+points[i].x+CGRectGetMaxX(ink) <= left+width+0.001 &&
                    y+CGRectGetMinY(ink) >= bottom-0.001 && y+CGRectGetMaxY(ink) <= bottom+height+0.001);
                glyphs.push_back({ids[i],indices[i],points[i]});
            }
        }
        // PDF consumers perform bidi extraction on visual-order glyph streams.
        // Keep each measured glyph/position/Unicode cluster intact, while
        // recording separate logical offsets for the independent proof.
        auto logicalGlyphs=glyphs;
        std::sort(logicalGlyphs.begin(),logicalGlyphs.end(),[](auto a,auto b){return a.index<b.index;});
        Need(!logicalGlyphs.empty() && logicalGlyphs.front().index==(CFIndex)start);
        for(size_t i=1;i<logicalGlyphs.size();++i) Need(logicalGlyphs[i-1].index<logicalGlyphs[i].index);
        if(hasRTL) std::stable_sort(glyphs.begin(),glyphs.end(),[](auto a,auto b){return a.point.x<b.point.x;});
        else glyphs=logicalGlyphs;
        NSMutableArray *codes = [NSMutableArray array], *positions = [NSMutableArray array], *logicalOffsets=[NSMutableArray array];
        double firstX = x+offset+glyphs.front().point.x;
        for (size_t i = 0; i < glyphs.size(); ++i) {
            Safe(safe); Need(++cid <= 4096,2);
            auto logical=std::lower_bound(logicalGlyphs.begin(),logicalGlyphs.end(),glyphs[i].index,
                [](auto g,CFIndex index){return g.index<index;});
            Need(logical!=logicalGlyphs.end() && logical->index==glyphs[i].index);
            auto next=logical+1;
            CFIndex end = next!=logicalGlyphs.end() ? next->index : start+count;
            Need(end > glyphs[i].index && end-glyphs[i].index <= 16);
            NSString *cluster = [text substringWithRange:NSMakeRange(glyphs[i].index,end-glyphs[i].index)];
            [mapping addObject:@[@(cid),UnicodeHex(cluster)]];
            [clusters addObject:cluster];
            [logicalOffsets addObject:@(glyphs[i].index-start)];
            uint8_t pair[] = {uint8_t(glyphs[i].gid >> 8),uint8_t(glyphs[i].gid)}; [gidMap appendBytes:pair length:2];
            [codes addObject:@(cid)]; if (i) [positions addObject:@(x+offset+glyphs[i].point.x-firstX)];
        }
        CGContextSetTextPosition(bitmap.value,x+offset,y); CTLineDraw(line.value,bitmap.value);
        // Visual glyph order + logical cluster offsets provides correct saved
        // extraction in both readers. An added ActualText replacement made
        // PDFium apply bidi twice, so ordinary output deliberately has none.
        [lines addObject:@{@"codes":codes,@"positions":positions,@"x":@(firstX),@"y":@(y),
            @"logicalText":[text substringWithRange:range],@"logicalOffsets":logicalOffsets,@"actualText":@NO}];
        start += count; y -= ascent+descent+std::max(leading,CGFloat(size*.2)); x = left;
    }
    NSMutableString *cmap = [NSMutableString stringWithString:@"/CIDInit /ProcSet findresource begin\n12 dict begin\nbegincmap\n/CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> def\n/CMapName /T033Unicode def\n/CMapType 2 def\n1 begincodespacerange\n<0000> <FFFF>\nendcodespacerange\n"];
    for (NSUInteger i = 0; i < mapping.count; i += 100) {
        NSUInteger n = std::min(NSUInteger(100),mapping.count-i); [cmap appendFormat:@"%lu beginbfchar\n",(unsigned long)n];
        for (NSUInteger j = i; j < i+n; ++j) [cmap appendFormat:@"<%04X> <%@>\n",[mapping[j][0] unsignedIntValue],mapping[j][1]];
        [cmap appendString:@"endbfchar\n"];
    }
    [cmap appendString:@"endcmap\nCMapName currentdict /CMap defineresource pop\nend\nend\n"];
    Safe(safe);
    return @{@"fontName":actual,@"fontHash":Hash(data),@"glyphCount":@(cid),@"lineCount":@(lines.count),
        @"lines":lines,@"cmap":cmap,@"gidMap":gidMap,@"clusters":clusters,@"logicalText":text,
        @"previewRGBA":[NSData dataWithBytes:preview.data() length:preview.size()],@"previewWidth":@(pixels),@"previewHeight":@(pixels)};
}
NSString *TextValue(FPDF_PAGEOBJECT object, FPDF_TEXTPAGE text) {
    unsigned long n = FPDFTextObj_GetText(object,text,nullptr,0); Need(n >= 2 && n <= 8194 && n%2 == 0,2);
    std::vector<unsigned short> buffer(n/2); Need(FPDFTextObj_GetText(object,text,buffer.data(),n) == n && buffer.back() == 0,4);
    NSString *value = [[NSString alloc] initWithBytes:buffer.data() length:n-2 encoding:NSUTF16LittleEndianStringEncoding];
    Need(value && value.length > 0 && [value lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= 4096);
    return value;
}
NSArray *Bounds(FPDF_PAGEOBJECT object) {
    float l,b,r,t; Need(FPDFPageObj_GetBounds(object,&l,&b,&r,&t),4);
    Need(std::isfinite(l) && std::isfinite(b) && std::isfinite(r) && std::isfinite(t) && r > l && t > b);
    return @[@(l),@(b),@(r),@(t)];
}
NSDictionary *Observe(FPDF_PAGEOBJECT object, FPDF_TEXTPAGE text, NSString *binding, int pageIndex, int slot) {
    auto font = FPDFTextObj_GetFont(object); Need(font);
    size_t length = FPDFFont_GetBaseFontName(font,nullptr,0); Need(length > 1 && length <= 257);
    std::vector<char> name(length); Need(FPDFFont_GetBaseFontName(font,name.data(),length) == length);
    NSString *fontName = [[NSString alloc] initWithBytes:name.data() length:length-1 encoding:NSUTF8StringEncoding]; Need(fontName);
    int embedded = FPDFFont_GetIsEmbedded(font); Need(embedded == 0 || embedded == 1);
    NSMutableData *fontData = nil;
    if (embedded) {
        size_t n = 0;
        // Unsupported font programs can still be inspected/removed if all other
        // object profile conditions hold; never expose a platform fallback font.
        if (FPDFFont_GetFontData(font,nullptr,0,&n) && n > 0 && n <= 262144) {
            fontData = [NSMutableData dataWithLength:n];
            Need(FPDFFont_GetFontData(font,(uint8_t *)fontData.mutableBytes,n,&n) && n == fontData.length,4);
        }
    }
    FS_MATRIX m{}; float size = 0; unsigned r=0,g=0,b=0,a=0;
    Need(FPDFPageObj_GetMatrix(object,&m) && FPDFTextObj_GetFontSize(object,&size),4);
    Need(size > 0 && size <= 1296 && std::isfinite(size));
    Need(FPDFPageObj_GetFillColor(object,&r,&g,&b,&a),4);
    NSArray *matrix = @[@(m.a),@(m.b),@(m.c),@(m.d),@(m.e),@(m.f)]; Numbers(matrix,6);
    auto clip = FPDFPageObj_GetClipPath(object);
    const int clipPaths = clip ? FPDFClipPath_CountPaths(clip) : 0;
    // The pinned API returns a non-null empty clip handle with count -1.
    // This only admits an ordinary-object profile: actual mutation also
    // requires the independent bounded CG source-show parser, which rejects
    // clipping operators. Real clip paths and all other states still refuse.
    bool supported = m.a == 1 && m.b == 0 && m.c == 0 && m.d == 1 &&
        (clipPaths == 0 || clipPaths == -1) && !FPDFPageObj_HasTransparency(object) && a == 255 &&
        FPDFTextObj_GetTextRenderMode(object) == FPDF_TEXTRENDERMODE_FILL && FPDFPageObj_CountMarks(object) == 0;
    NSString *value = TextValue(object,text);
    NSArray *bounds = Bounds(object), *color = @[@(r/255.),@(g/255.),@(b/255.),@(a/255.)];
    bool subset = fontName.length > 7 && [fontName characterAtIndex:6] == '+';
    if (subset) for (NSUInteger i = 0; i < 6; ++i) if ([fontName characterAtIndex:i] < 'A' || [fontName characterAtIndex:i] > 'Z') subset = false;
    NSString *fingerprint = HashValue(@[value,fontName,@(embedded),fontData ? Hash(fontData) : @"",matrix,bounds,color,@(size),@(supported)]);
    NSString *locator = [@"t033:" stringByAppendingString:HashValue(@[binding,@(pageIndex),@(slot),fingerprint])];
    NSMutableDictionary *row = [@{@"text":value,@"fontName":fontName,@"embedded":@(embedded),@"subset":@(subset),
        @"matrix":matrix,@"bounds":bounds,@"color":color,@"size":@(size),@"supported":@(supported),@"locator":locator} mutableCopy];
    if (fontData) row[@"fontData"] = fontData;
    #if DEBUG
    row[@"profileDiagnostics"] = [NSString stringWithFormat:@"clipPaths=%d transparent=%d alpha=%u renderMode=%d marks=%d",
        clip ? FPDFClipPath_CountPaths(clip) : 0, int(FPDFPageObj_HasTransparency(object)), a,
        int(FPDFTextObj_GetTextRenderMode(object)), FPDFPageObj_CountMarks(object)];
    #endif
    return row;
}
void PageProfile(FPDF_DOCUMENT doc, int index, Page& page) {
    Need(doc && index >= 0 && index < FPDF_GetPageCount(doc),10);
    page.value = FPDF_LoadPage(doc,index); Need(page.value,1);
    Need(FPDFPage_CountObjects(page.value) >= 0 && FPDFPage_CountObjects(page.value) <= 2048,2);
}
NSDictionary *Inspect(FPDF_DOCUMENT doc,int index,NSString *binding,NSArray *hit,BOOL (^safe)(void)) {
    Safe(safe); Need(binding.length == 64); Page page; PageProfile(doc,index,page);
    Text text(FPDFText_LoadPage(page.value)); Need(text.value,1);
    int count = FPDFText_CountChars(text.value); Need(count >= 0 && count <= 65536,2);
    FPDF_PAGEOBJECT chosen = nullptr;
    if (hit) {
        Numbers(hit,2);
        int character = FPDFText_GetCharIndexAtPos(text.value,Number(hit[0]),Number(hit[1]),0,0);
        if (character == -1) return @{@"objects":@[]};
        Need(character >= 0 && character < count,4);
        chosen = FPDFText_GetTextObject(text.value,character); Need(chosen,5);
    }
    NSMutableArray *objects = [NSMutableArray array]; size_t observedBytes = 0;
    for (int i = 0; i < FPDFPage_CountObjects(page.value); ++i) {
        Safe(safe); auto object = FPDFPage_GetObject(page.value,i); Need(object,4);
        if (FPDFPageObj_GetType(object) != FPDF_PAGEOBJ_TEXT || (chosen && object != chosen)) continue;
        NSDictionary *row = Observe(object,text.value,binding,index,i);
        observedBytes += [(NSData *)row[@"fontData"] length] + [(NSString *)row[@"text"] length]*2 + 512;
        Need(observedBytes <= 8*1024*1024,2);
        [objects addObject:row];
    }
    Need(!chosen || objects.count == 1,5); Safe(safe);
    return @{@"objects":objects};
}
NSInteger Apply(FPDF_DOCUMENT doc,int index,NSString *binding,NSDictionary *command,NSDictionary * __strong &authoredText,BOOL (^safe)(void)
#if DEBUG
    ,NSInteger qualificationLoss
#endif
) {
    authoredText = nil;
    Safe(safe); Need(binding.length == 64);
    NSString *mode = command[@"mode"];
    Need([@[@"add",@"change",@"format",@"remove"] containsObject:mode]);
    Font font; Page page; PageProfile(doc,index,page);
    Text text(FPDFText_LoadPage(page.value)); Need(text.value,1);
    Need(FPDFText_CountChars(text.value) >= 0 && FPDFText_CountChars(text.value) <= 65536,2);
    FPDF_PAGEOBJECT selected = nullptr; NSDictionary *observed = nil;
    if (![mode isEqualToString:@"add"]) {
        NSString *locator = command[@"locator"]; Need([locator isKindOfClass:NSString.class] && locator.length == 69,10);
        for (int i = 0; i < FPDFPage_CountObjects(page.value); ++i) {
            @autoreleasepool {
                Safe(safe); auto object = FPDFPage_GetObject(page.value,i); Need(object,4);
                if (FPDFPageObj_GetType(object) != FPDF_PAGEOBJ_TEXT) continue;
                NSDictionary *row = Observe(object,text.value,binding,index,i);
                if ([row[@"locator"] isEqualToString:locator]) { Need(!selected,10); selected = object; observed = row; }
            }
        }
        Need(selected,10); Need([observed[@"supported"] boolValue]);
    }
    NSDictionary *plan = nil;
    if (![mode isEqualToString:@"remove"]) {
        NSData *fontData = command[@"font"]; Need([fontData isKindOfClass:NSData.class]);
        plan = Layout(fontData,command[@"text"],command[@"style"],command[@"frame"],command[@"origin"],safe);
        auto map = (NSData *)plan[@"gidMap"]; NSString *cmap = plan[@"cmap"];
        #if DEBUG
        if (qualificationLoss == 4) {
            // Alter a real generated ToUnicode mapping, retaining all glyphs.
            NSRange start = [cmap rangeOfString:@"<0001> <"];
            Need(start.location != NSNotFound,4);
            NSMutableString *damaged = [cmap mutableCopy];
            [damaged replaceCharactersInRange:NSMakeRange(NSMaxRange(start),4) withString:@"0058"]; cmap=damaged;
        }
        #endif
        Safe(safe);
        font.value = FPDFText_LoadCidType2Font(doc,(const uint8_t *)fontData.bytes,(uint32_t)fontData.length,
            cmap.UTF8String,(const uint8_t *)map.bytes,(uint32_t)map.length); Need(font.value);
    }
    // No raw object/text cache survives removal. The selector table is local and
    // cannot be reused after mutation. Any failure discards the owning document.
    text.reset();
    if (selected) {
        Safe(safe); Need(FPDFPage_RemoveObject(page.value,selected),4);
        Object removed(selected); selected = nullptr; observed = nil;
    }
    if (plan) {
        NSArray *color = Numbers(command[@"style"][@"color"],4);
        double size = Number(command[@"style"][@"size"]);
        for (NSDictionary *line in plan[@"lines"]) {
            Safe(safe);
            Object object(FPDFPageObj_CreateTextObj(doc,font.value,(float)size)); Need(object.value,4);
            std::vector<uint32_t> codes; for (NSNumber *n in line[@"codes"]) codes.push_back(n.unsignedIntValue);
            #if DEBUG
            if (qualificationLoss == 5 && !codes.empty()) codes[0]=0; // absent CID/glyph; no font fallback
            #endif
            Need(!codes.empty() && FPDFText_SetCharcodes(object.value,codes.data(),codes.size()),4);
            std::vector<float> positions; for (NSNumber *n in line[@"positions"]) positions.push_back(n.floatValue);
            if (!positions.empty()) Need(FPDFText_SetPositions(object.value,positions.data(),positions.size()),4);
            auto component = [&](NSUInteger i) { double v = Number(color[i]); Need(v >= 0 && v <= 1); return (unsigned)std::lround(v*255); };
            Need(component(3) == 255); // Transparency/soft mask profile not qualified.
            Need(FPDFPageObj_SetFillColor(object.value,component(0),component(1),component(2),255),4);
            FS_MATRIX matrix{1,0,0,1,(float)Number(line[@"x"]),(float)Number(line[@"y"])};
            Need(FPDFPageObj_SetMatrix(object.value,&matrix),4);
            #if DEBUG
            if (qualificationLoss == 3) {
                // Inject an actual, mismatched logical replacement into the
                // real generated object. Ordinary output has no replacement;
                // the unchanged gate must reject this conflicting metadata.
                NSString *logical=line[@"logicalText"];
                Need([logical isKindOfClass:NSString.class] && logical.length>0 && logical.length<=4096);
                NSMutableData *actual=[NSMutableData dataWithBytes:"\xFE\xFF" length:2];
                NSData *unicode=[logical dataUsingEncoding:NSUTF16BigEndianStringEncoding allowLossyConversion:NO];Need(unicode);
                [actual appendData:unicode];
                Need(actual.length>=4,4); ((uint8_t *)actual.mutableBytes)[3]^=1;
                auto mark=FPDFPageObj_AddMark(object.value,"LDUPdfT033Logical");Need(mark,4);
                Need(FPDFPageObjMark_SetBlobParam(doc,object.value,mark,"ActualText",(const unsigned char *)actual.bytes,actual.length),4);
            }
            #endif
            // Preserve paint ordering conservatively: a replacement/new line may
            // not overlap another top-level object's bounds. No hidden overlays.
            NSArray *bounds = Bounds(object.value);
            for (int i = 0; i < FPDFPage_CountObjects(page.value); ++i) {
                Safe(safe); NSArray *other = Bounds(FPDFPage_GetObject(page.value,i));
                bool overlap = Number(bounds[0]) < Number(other[2]) && Number(other[0]) < Number(bounds[2]) &&
                    Number(bounds[1]) < Number(other[3]) && Number(other[1]) < Number(bounds[3]);
                Need(!overlap);
            }
            // Pinned InsertObject consumes and frees on failure as well as success.
            auto consumed = object.release(); Need(FPDFPage_InsertObject(page.value,consumed),4);
        }
    }
    Safe(safe); Need(FPDFPage_GenerateContent(page.value),4); Safe(safe);
    // Immutable memory-only handoff from THIS measured authoring call. The
    // existing qpdf producer completes W/TJ serialization after the sole save;
    // no native handle, second layout, font lookup or new owner escapes here.
    if (plan) authoredText = @{@"plan":plan,@"font":command[@"font"],@"size":command[@"style"][@"size"]};
    // Page/font/objects/text owners close before the caller performs the sole
    // FPDF_SaveAsCopy(..., FPDF_NO_INCREMENTAL) on the existing document owner.
    return 0;
}
}

@implementation LDUPdfT033Layout
+ (NSDictionary *)planFont:(NSData *)font text:(NSString *)text style:(NSDictionary *)style
    frame:(NSArray *)frame origin:(NSArray *)origin safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError **)error {
    @try { try { return Layout(font,text,style,frame,origin,safePoint); }
        catch (const Refusal& e) { if (error) *error = [NSError errorWithDomain:@"LDUPdf.Stage" code:e.code userInfo:nil]; }
        catch (...) { if (error) *error = [NSError errorWithDomain:@"LDUPdf.Stage" code:4 userInfo:nil]; }
    } @catch (NSException *exception) { if (error) *error = [NSError errorWithDomain:@"LDUPdf.Stage" code:4 userInfo:nil]; }
    return nil;
}
@end
NSDictionary *LDUPdfT033Inspect(FPDF_DOCUMENT document,int page,NSString *binding,NSArray<NSNumber *> *hit,BOOL (NS_NOESCAPE ^safePoint)(void),NSInteger& code) {
    code = 0;
    @try { try { return Inspect(document,page,binding,hit,safePoint); }
        catch (const Refusal& e) { code = e.code; } catch (...) { code = 4; }
    } @catch (NSException *exception) { code = 4; }
    return nil;
}
NSInteger LDUPdfT033Apply(FPDF_DOCUMENT document,int page,NSString *binding,NSDictionary<NSString *, id> *command,
    NSDictionary * __strong &authoredText,BOOL (NS_NOESCAPE ^safePoint)(void)
#if DEBUG
    ,NSInteger qualificationLoss
#endif
) {
    @try { try { return Apply(document,page,binding,command,authoredText,safePoint
#if DEBUG
        ,qualificationLoss
#endif
    ); }
        catch (const Refusal& e) { return e.code; } catch (...) { return 4; }
    } @catch (NSException *exception) { return 4; }
}
