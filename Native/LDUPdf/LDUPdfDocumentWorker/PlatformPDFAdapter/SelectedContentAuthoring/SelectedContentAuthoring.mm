#import "SelectedContentAuthoring.h"
#import "../../PDFiumBridge/PDFiumQualificationJob.h"
#import <CoreGraphics/CoreGraphics.h>
#import <CommonCrypto/CommonDigest.h>
#include <qpdf/QPDF.hh>
#include <qpdf/QPDFWriter.hh>
#include <qpdf/QPDFObjectHandle.hh>
#include <qpdf/QPDFPageDocumentHelper.hh>
#include <qpdf/QPDFLogger.hh>
#include <qpdf/QPDFTokenizer.hh>
#include <qpdf/BufferInputSource.hh>
#include <qpdf/Pipeline.hh>
#include <cmath>
#include <algorithm>
#include <array>
#include <cstdint>
#include <cstring>
#include <functional>
#include <map>
#include <set>
#include <string>
#include <vector>
#include <sstream>
#include <iomanip>
#include <locale>

@interface LDUPdfSDKLinkIDs ()
@property(nonatomic, copy, readonly, nullable) NSArray<NSData *> *sourceIDs;
@property(nonatomic, copy, readonly, nullable) NSArray<NSData *> *generatedIDs;
- (instancetype)initWithObservedSource:(nullable NSArray<NSData *> *)source generated:(nullable NSArray<NSData *> *)generated;
@end
@implementation LDUPdfSDKLinkIDs
- (instancetype)initWithObservedSource:(NSArray<NSData *> *)source generated:(NSArray<NSData *> *)generated {
    if((self=[super init])) {_sourceIDs=[source copy];_generatedIDs=[generated copy];}return self;
}
@end

@interface LDUPdfSDKReviewObservation ()
@property(nonatomic, copy, readonly) NSData *source;
@property(nonatomic, copy, readonly) NSData *candidate;
@property(nonatomic, copy, readonly) NSString *annotationID;
@property(nonatomic, copy, readonly) NSString *subtype;
@property(nonatomic, copy, readonly) NSArray<NSNumber *> *bounds;
@property(nonatomic, readonly) NSInteger page;
@property(nonatomic, strong, readonly, nullable) LDUPdfSDKReviewMetadata *metadata;
- (instancetype)initWithSource:(NSData *)source candidate:(NSData *)candidate page:(NSInteger)page
    annotationID:(NSString *)annotationID subtype:(NSString *)subtype bounds:(NSArray<NSNumber *> *)bounds
    metadata:(LDUPdfSDKReviewMetadata *)metadata ordinaryAppearance:(BOOL)ordinaryAppearance;
@end
@implementation LDUPdfSDKReviewObservation
- (instancetype)initWithSource:(NSData *)source candidate:(NSData *)candidate page:(NSInteger)page
    annotationID:(NSString *)annotationID subtype:(NSString *)subtype bounds:(NSArray<NSNumber *> *)bounds
    metadata:(LDUPdfSDKReviewMetadata *)metadata ordinaryAppearance:(BOOL)ordinaryAppearance {
    if((self=[super init])) {_source=[source copy];_candidate=[candidate copy];_page=page;
        _annotationID=[annotationID copy];_subtype=[subtype copy];_bounds=[bounds copy];_ordinaryAppearance=ordinaryAppearance;
        if(metadata.kind==LDUPdfSDKReviewMetadataKindOrdinaryText)_metadata=[[LDUPdfSDKReviewMetadata alloc] initWithOrdinaryText:metadata.text kind:metadata.ordinaryKind bounds:metadata.textBounds author:metadata.producerAuthor callout:metadata.callout trustedTables:metadata.trustedTables glyphPairs:metadata.glyphLayout];
        else if(metadata.kind==LDUPdfSDKReviewMetadataKindBoxGeometry || metadata.kind==LDUPdfSDKReviewMetadataKindLineGeometry)_metadata=[[LDUPdfSDKReviewMetadata alloc] initWithBoxKind:metadata.shapeKind points:metadata.shapePoints color:metadata.shapeColor width:metadata.shapeWidth producerAuthor:metadata.producerAuthor];
        else if(metadata.kind==LDUPdfSDKReviewMetadataKindTextBox)_metadata=[[LDUPdfSDKReviewMetadata alloc] initWithTextBoxText:metadata.text bounds:metadata.textBounds producerAuthor:metadata.producerAuthor trustedTables:metadata.trustedTables glyphLayout:metadata.glyphLayout];
        else if(metadata.kind==LDUPdfSDKReviewMetadataKindPracticalText)_metadata=[[LDUPdfSDKReviewMetadata alloc] initWithPracticalText:metadata.text fontSize:metadata.fontSize bounds:metadata.textBounds producerAuthor:metadata.producerAuthor trustedTables:metadata.trustedTables glyphLayout:metadata.glyphLayout];
        else if(metadata.kind==LDUPdfSDKReviewMetadataKindInkOpacity)_metadata=[[LDUPdfSDKReviewMetadata alloc] initWithInkOpacity:metadata.opacity];
        else if(metadata.producerAuthor)_metadata=[[LDUPdfSDKReviewMetadata alloc] initWithSingleLineText:metadata.text fontName:metadata.fontName fontSize:metadata.fontSize producerAuthor:metadata.producerAuthor];
        else if(metadata)_metadata=[[LDUPdfSDKReviewMetadata alloc] initWithText:metadata.text fontName:metadata.fontName fontSize:metadata.fontSize];}return self;
}
@end

@interface LDUPdfSDKInkObservation ()
@property(nonatomic,copy,readonly) NSData *source;
@property(nonatomic,copy,readonly) NSData *candidate;
@property(nonatomic,copy,readonly) NSArray<NSNumber *> *indices;
@property(nonatomic,copy,readonly) NSArray<NSArray<NSNumber *> *> *path;
@property(nonatomic,readonly) NSInteger page;
@property(nonatomic,readonly) double radius;
- (instancetype)initWithSource:(NSData *)source candidate:(NSData *)candidate page:(NSInteger)page
    indices:(NSArray<NSNumber *> *)indices path:(NSArray<NSArray<NSNumber *> *> *)path radius:(double)radius;
@end
@implementation LDUPdfSDKInkObservation
- (instancetype)initWithSource:(NSData *)source candidate:(NSData *)candidate page:(NSInteger)page
    indices:(NSArray<NSNumber *> *)indices path:(NSArray<NSArray<NSNumber *> *> *)path radius:(double)radius {
    if((self=[super init])) {_source=[source copy];_candidate=[candidate copy];_page=page;_indices=[indices copy];_radius=radius;
        NSMutableArray *p=[NSMutableArray arrayWithCapacity:path.count];for(NSArray *row in path)[p addObject:[row copy]];_path=[p copy];}return self;
}
@end

// An inert parsed UID, distinguished from an attacker-supplied plist dictionary.
@interface LDUPdfReviewArchiveUID : NSObject
@property(nonatomic,readonly) NSUInteger index;
- (instancetype)initWithIndex:(NSUInteger)index;
@end
@implementation LDUPdfReviewArchiveUID
- (instancetype)initWithIndex:(NSUInteger)index {if((self=[super init]))_index=index;return self;}
@end

namespace {
using H = QPDFObjectHandle;
constexpr size_t InputLimit = 16u*1024u*1024u, OutputLimit = 32u*1024u*1024u;
struct Refusal { NSInteger code; };
#if DEBUG && defined(LDUPDF_HEAD21_JOIN_TEST_TU)
// Definitions live only in ReviewSelectedContentCompilation.mm. The normal
// app/worker TU has neither these calls nor any fault state/implementation.
void Head21JoinRecordRefusal(unsigned line,NSInteger code);
#endif
void Need(bool ok, NSInteger code=5, [[maybe_unused]] unsigned line=__builtin_LINE()) {
    if (!ok) {
#if DEBUG && defined(LDUPDF_HEAD21_JOIN_TEST_TU)
        Head21JoinRecordRefusal(line,code);
#endif
#if DEBUG
        NSLog(@"T041-selected-proof-gate:%u/code:%ld",line,(long)code);
#endif
        throw Refusal{code};
    }
}
void Safe(BOOL (^checkpoint)(void)) { Need(checkpoint && checkpoint(),3); }
bool EqualIDs(NSArray<NSData *> *a,NSArray<NSData *> *b) {return (!a && !b) || [a isEqualToArray:b];}
NSArray<NSData *> *CGIDs(NSData *data,BOOL (^checkpoint)(void)) {
    Safe(checkpoint);Need(data.length>0 && data.length<=OutputLimit,2);
    struct Input {
        CGDataProviderRef provider=nullptr;CGPDFDocumentRef document=nullptr;
        ~Input() {if(document) CGPDFDocumentRelease(document);if(provider) CGDataProviderRelease(provider);}
    } input;
    input.provider=CGDataProviderCreateWithCFData((__bridge CFDataRef)data);Need(input.provider,9);
    input.document=CGPDFDocumentCreateWithProvider(input.provider);Need(input.document && !CGPDFDocumentIsEncrypted(input.document),9);
    CGPDFArrayRef id=CGPDFDocumentGetID(input.document);if(!id) return nil;
    Need(CGPDFArrayGetCount(id)==2,9);NSMutableArray<NSData *> *result=[NSMutableArray arrayWithCapacity:2];
    for(size_t i=0;i<2;++i) {
        Safe(checkpoint);CGPDFStringRef value=nullptr;Need(CGPDFArrayGetString(id,i,&value) && value,9);
        size_t count=CGPDFStringGetLength(value);Need(count<=4096,2);
        const unsigned char *bytes=CGPDFStringGetBytePtr(value);Need(bytes || count==0,9);
        [result addObject:[NSData dataWithBytes:bytes length:count]];
    }
    Safe(checkpoint);return [result copy];
}
NSArray<NSData *> *IDs(QPDF& pdf) {
    H trailer=pdf.getTrailer();if(!trailer.hasKey("/ID")) return nil;
    H id=trailer.getKey("/ID");Need(id.isArray() && id.getArrayNItems()==2,9);
    NSMutableArray<NSData *> *result=[NSMutableArray arrayWithCapacity:2];
    for(H value:id.getArrayAsVector()) {Need(value.isString(),9);auto bytes=value.getStringValue();Need(bytes.size()<=4096,2);[result addObject:[NSData dataWithBytes:bytes.data() length:bytes.size()]];}
    return [result copy];
}
void MeasuredIDs(NSArray<NSData *> *source,NSArray<NSData *> *generated) {
    if(EqualIDs(source,generated)) return;
    // Actual PDFKit link serialization replaces BOTH IDs, including when the
    // source pair exists. Shape alone never approves a raw candidate: below it
    // must also equal the genuine pre-fault observation from this operation.
    Need(generated.count==2 && generated[0].length==16 && generated[1].length==16 && [generated[0] isEqualToData:generated[1]],9);
}
class QPDF_DLL_CLASS Bytes final : public Pipeline {
    size_t cap;
public:
    std::string bytes;
    explicit Bytes(size_t cap):Pipeline("selected-content-memory",nullptr),cap(cap) {}
    void write(unsigned char const *p,size_t n) override {
        Need(n<=cap-bytes.size(),2); bytes.append(reinterpret_cast<char const *>(p),n);
    }
    void finish() override {}
};
std::string Stream(H h,bool decoded=false) {
    // Refuse external stream specifications BEFORE any stream provider is asked
    // for bytes. No selected appearance may confer path or file authority.
    H dictionary=h.getDict();Need(!dictionary.hasKey("/F") && !dictionary.hasKey("/FFilter") && !dictionary.hasKey("/FDecodeParms"),9);
    Bytes sink(InputLimit); bool attempted=false;
    Need(h.pipeStreamData(&sink,&attempted,0,decoded?qpdf_dl_generalized:qpdf_dl_none,false,false));
    return std::move(sink.bytes);
}
// Same declared-extent check as the read-only T016 precedent. No search for a
// convenient later endstream, recovery, trimming or missing-payload creation.
class QPDF_DLL_CLASS SourceScan final:public BufferInputSource {
    size_t remaining=64u*1024u*1024u;
public:
    explicit SourceScan(std::string const& bytes):BufferInputSource("selected-content-memory",bytes) {}
    size_t read(char *buffer,size_t length) override {
        Need(length<=remaining,2);size_t n=BufferInputSource::read(buffer,length);remaining-=n;return n;
    }
};
// Only sdkReview can request this deferred extraction. These objects must
// subsequently be reached as FontDescriptor/FontFile2 in the selected AP;
// until then they are opaque references, never resolved by qpdf's stream reader.
struct SelectedFontPrograms {
    std::map<QPDFObjGen,std::string> bytes;
    std::set<QPDFObjGen> used;
};
// Temporary observation only. Do not consume/reset QPDF's warnings or guess
// their text/category. The fixed category is accumulated-warning, and the
// actual first accessor still requires parent execution of one captured case.
void ReviewFontBoundary(QPDF& pdf,char const *stage,SelectedFontPrograms *fonts) {
#if DEBUG
    if(fonts && !fonts->bytes.empty()) {
        bool warning=pdf.anyWarnings();
        for(auto const& entry:fonts->bytes)NSLog(@"T041-font-boundary:%s/obj:%d/gen:%d/role:FontFile2/category:%s",stage,entry.first.getObj(),entry.first.getGen(),warning?"accumulated-warning":"no-warning");
        Need(!warning,9);
    }
#else
    (void)pdf;(void)stage;(void)fonts;
#endif
}
void Extents(QPDF& pdf,NSData *data,BOOL (^checkpoint)(void),SelectedFontPrograms *selectedFonts=nullptr) {
    std::string bytes(static_cast<char const *>(data.bytes),data.length);
    SourceScan input(bytes); size_t tokens=0;
    auto xref=pdf.getXRefTable(); Need(xref.size()<=20000,2);
    std::set<size_t> offsets;
    for(auto const& e:xref) {
        Need(e.second.getType()==0 || e.second.getType()==1,9);
        if(e.second.getType()==1){Need(e.second.getOffset()>0 && size_t(e.second.getOffset())<bytes.size(),9);Need(offsets.insert(size_t(e.second.getOffset())).second,9);}
    }
    for (auto const& entry:xref) {
        Safe(checkpoint);
        Need(entry.second.getType()==0 || entry.second.getType()==1);
        if (entry.second.getType()!=1) continue;
        Need(entry.second.getOffset()>0 && size_t(entry.second.getOffset())<bytes.size());
        input.seek(entry.second.getOffset(),SEEK_SET); QPDFTokenizer lexer;
        auto next=[&]() {
            Need(++tokens<=200000,2); if(tokens%64==0) Safe(checkpoint);
            auto t=lexer.readToken(input,"selected-content-memory",false,InputLimit);
            Need(t.getType()!=QPDFTokenizer::tt_bad); return t;
        };
        auto obj=next(),gen=next();
        Need(obj.isInteger() && obj.getValue()==std::to_string(entry.first.getObj()) &&
             gen.isInteger() && gen.getValue()==std::to_string(entry.first.getGen()) && next().isWord("obj"));
        if (next().getType()!=QPDFTokenizer::tt_dict_open) continue;
        auto start=input.getLastOffset(); unsigned depth=1;size_t dictionaryTokens=0;
        while (depth) {
            auto t=next();++dictionaryTokens;
            if(t.getType()==QPDFTokenizer::tt_dict_open) Need(++depth<=64,2);
            if(t.getType()==QPDFTokenizer::tt_dict_close) --depth;
        }
        auto end=input.tell(); if(!next().isWord("stream")) continue;
        H d=H::parse(&pdf,bytes.substr(size_t(start),size_t(end-start))),n=d.getKey("/Length");
        if(!d.hasKey("/Length") && selectedFonts) {
            // The measured dictionary is exactly << /Length1 positive-int >>.
            // No indirect length, duplicate key, filter or external stream is
            // admitted, and no search for a later delimiter is performed.
            H length=d.getKey("/Length1");
            Need(dictionaryTokens==3 && d.getKeys()==std::set<std::string>{"/Length1"} &&
                 !length.isIndirect() && length.isInteger() && length.getIntValue()>0 && length.getIntValue()<=4u*1024u*1024u,9);
            size_t at=size_t(input.tell()),count=size_t(length.getIntValue());
            Need(at<bytes.size() && bytes[at]=='\n',9);++at;
            Need(count<=bytes.size()-at && bytes.compare(at+count,18,"\nendstream\nendobj\n")==0,9);
            size_t finish=at+count+18;auto following=offsets.upper_bound(size_t(entry.second.getOffset()));
            Need(following!=offsets.end() && finish<=*following,9);
            for(size_t i=finish;i<*following;++i){if(i%64==0)Safe(checkpoint);Need(bytes[i]==' ' || bytes[i]=='\n' || bytes[i]=='\r' || bytes[i]=='\t',9);}
            Need(selectedFonts->bytes.size()<4,2);
            Need(selectedFonts->bytes.emplace(entry.first,bytes.substr(at,count)).second,9);
            continue;
        }
        Need(n.isInteger() && n.getIntValue()>=0 && n.getIntValue()<=InputLimit);
        size_t at=size_t(input.tell());
        auto eol=[&]() {
            if(at<bytes.size() && bytes[at]=='\r') { ++at; if(at<bytes.size() && bytes[at]=='\n') ++at; return true; }
            if(at<bytes.size() && bytes[at]=='\n') { ++at; return true; } return false;
        };
        Need(eol() && size_t(n.getIntValue())<=bytes.size()-at); at+=size_t(n.getIntValue());
        if(bytes.compare(at,9,"endstream")!=0) eol();
        Need(bytes.compare(at,9,"endstream")==0); input.seek(at,SEEK_SET);
        Need(next().isWord("endstream") && next().isWord("endobj"));
    }
}
void ReadChecked(QPDF& pdf,NSData *bytes,BOOL (^checkpoint)(void),SelectedFontPrograms *selectedFonts) {
    Safe(checkpoint); Need(bytes.length>0 && bytes.length<=OutputLimit,2);
    auto logger=QPDFLogger::create(); logger->setInfo(logger->discard()); logger->setWarn(logger->discard()); logger->setError(logger->discard());
    pdf.setLogger(logger); pdf.setSuppressWarnings(true); pdf.setAttemptRecovery(false); pdf.setMaxWarnings(1);
    pdf.processMemoryFile("selected-content-memory",static_cast<char const *>(bytes.bytes),bytes.length);
    Need(!pdf.isEncrypted(),8); Extents(pdf,bytes,checkpoint,selectedFonts);
    auto xref=pdf.getXRefTable(); std::set<QPDFObjGen> visited; size_t nodes=0,budget=64u*1024u*1024u;
    std::function<void(H,unsigned)> visit=[&](H h,unsigned depth) {
        Safe(checkpoint); Need(++nodes<=200000 && depth<=96,2);
        if(h.isIndirect()) { auto entry=xref.find(h.getObjGen()); Need(entry!=xref.end() && entry->second.getType()==1); if(!visited.insert(h.getObjGen()).second) return;
            if(selectedFonts && selectedFonts->bytes.count(h.getObjGen()))return; }
        if(h.isStream()) {
            auto raw=Stream(h); Need(raw.size()<=budget,2); budget-=raw.size();
            auto length=h.getDict().getKey("/Length"); Need(length.isInteger() && length.getIntValue()==raw.size()); visit(h.getDict(),depth+1);
        } else if(h.isDictionary()) {
            if(selectedFonts) {
                // getKeys filters null values and can resolve an indirect
                // FontFile2 merely to decide whether its key is present.
                // Raw map entries keep that reference opaque until visit's
                // exact selected-font guard. Warnings still always refuse.
                auto entries=h.getDictAsMap();Need(entries.size()<=4096,2);
                for(auto const& entry:entries)visit(entry.second,depth+1);
            } else {
                Need(h.getKeys().size()<=4096,2);
                for(auto const& key:h.getKeys())visit(h.getKey(key),depth+1);
            }
        } else if(h.isArray()) { Need(h.getArrayNItems()<=20000,2); for(auto item:h.getArrayAsVector()) visit(item,depth+1); }
        else Need(!h.isReserved() && !h.isOperator() && !h.isInlineImage());
        Need(!pdf.anyWarnings());
    };
    visit(pdf.getTrailer(),0);
    for(auto const& entry:xref) if(entry.second.getType()!=0) {
        // Do not even fetch a deferred program through a resolving accessor.
        // Every such exact extent must still be consumed by the selected
        // FontDescriptor/FontFile2 closure before any result can be returned.
        if(selectedFonts && selectedFonts->bytes.count(entry.first))continue;
        visit(pdf.getObject(entry.first),0);
    }
    Need(!pdf.anyWarnings()); Safe(checkpoint);
}
void Read(QPDF& pdf,NSData *bytes,BOOL (^checkpoint)(void)) {
    ReadChecked(pdf,bytes,checkpoint,nullptr); // ORIGINAL and every general route remain strict.
}
struct Exact {
    BOOL (^checkpoint)(void);
    std::map<QPDFObjGen,QPDFObjGen> forward,reverse; size_t nodes=0;
    std::function<bool(H,H,unsigned)> special;
    bool transport=false,opaqueSelectedFonts=false;
    explicit Exact(BOOL (^checkpoint)(void)):checkpoint(checkpoint) {}
    void compare(H a,H b,unsigned depth=0) {
        Safe(checkpoint); Need(++nodes<=200000 && depth<=96,2);
        Need(a.isIndirect()==b.isIndirect(),9);
        if(a.isIndirect()) {
            auto found=forward.find(a.getObjGen());
            if(found!=forward.end()) { Need(found->second==b.getObjGen(),9); return; }
            Need(!reverse.count(b.getObjGen()),9); forward[a.getObjGen()]=b.getObjGen(); reverse[b.getObjGen()]=a.getObjGen();
        }
        if(special && special(a,b,depth)) return;
        // qpdf newReal may emit an integral token. Permit only byte-identical
        // resolved numeric tokens across that internal type distinction; no
        // floating point tolerance or decimal-value normalization is used.
        if(a.isNumber() && b.isNumber() && a.unparseResolved()==b.unparseResolved()) return;
        Need(a.getTypeCode()==b.getTypeCode(),9);
        if(a.isStream()) {
            const bool sameEncoded = Stream(a)==Stream(b);
            if (sameEncoded) dict(a.getDict(),b.getDict(),depth+1,{});
            else {
                // Only the measured native raw -> Flate transport change.
                // Existing encoded/filtered streams cannot use a broad decoded
                // equality waiver; the published graph retains ORIGINAL bytes.
                Need(transport && a.getDict().getKey("/Filter").isNull() && a.getDict().getKey("/DecodeParms").isNull() &&
                    b.getDict().getKey("/Filter").isNameAndEquals("/FlateDecode") && b.getDict().getKey("/DecodeParms").isNull() &&
                    Stream(a,true)==Stream(b,true),9);
                dict(a.getDict(),b.getDict(),depth+1,{"/Length","/Filter"});
            }
        } else if(a.isDictionary()) dict(a,b,depth+1,{});
        else if(a.isArray()) {
            Need(a.getArrayNItems()==b.getArrayNItems(),9);
            for(int i=0;i<a.getArrayNItems();++i) compare(a.getArrayItem(i),b.getArrayItem(i),depth+1);
        } else Need(a.unparseResolved()==b.unparseResolved(),9);
    }
    void dict(H a,H b,unsigned depth,std::set<std::string> skip) {
        Need(a.isDictionary() && b.isDictionary(),9);
        if(opaqueSelectedFonts) {
            auto left=a.getDictAsMap(),right=b.getDictAsMap();
            for(auto const& key:skip){left.erase(key);right.erase(key);}
            Need(left.size()==right.size(),9);
            for(auto const& entry:left){auto found=right.find(entry.first);Need(found!=right.end(),9);compare(entry.second,found->second,depth+1);}
            return;
        }
        auto keys=a.getKeys(),other=b.getKeys(); for(auto const& key:skip) {keys.erase(key);other.erase(key);}
        Need(keys==other,9); for(auto const& key:keys) compare(a.getKey(key),b.getKey(key),depth+1);
    }
};
// qpdf 12.4.2 always synthesizes/updates /ID. Its public writer has no
// preserve-absence control. Only its OWN classic-xref trailer is rewritten here.
// The suffix is outside every stream/object/xref offset. Reparse + exact graph
// and encoded-stream proof follows; no regex/search through PDF payload bytes.
#if DEBUG && defined(LDUPDF_HEAD21_JOIN_TEST_TU)
void Head21JoinBeforeCopyProof(H selected,H imported,BOOL (^checkpoint)(void));
void Head21JoinAfterCopyProof();
void Head21JoinSerializedFault(std::string& bytes);
void Head21JoinBeforeWriteProof(QPDF& expected,QPDF& checked,BOOL (^checkpoint)(void));
void Head21JoinAfterWriteProof();
#endif
NSData *Write(QPDF& pdf,BOOL (^checkpoint)(void)) {
    H oldID=pdf.getTrailer().getKey("/ID"); bool hasID=pdf.getTrailer().hasKey("/ID");
    if(hasID) { Need(oldID.isArray() && oldID.getArrayNItems()==2); for(auto h:oldID.getArrayAsVector()) Need(h.isString()); }
    Safe(checkpoint); Bytes output(OutputLimit);
    { QPDFWriter writer(pdf); writer.setOutputPipeline(&output); writer.setObjectStreamMode(qpdf_o_disable);
      writer.setStreamDataMode(qpdf_s_preserve); writer.setDecodeLevel(qpdf_dl_none); writer.setCompressStreams(false); writer.setContentNormalization(false); writer.setPreserveUnreferencedObjects(false); writer.write(); }
    Safe(checkpoint); Need(!pdf.anyWarnings());
    std::string& s=output.bytes; const std::string marker="\nstartxref\n";
    auto pos=s.rfind(marker); Need(pos!=std::string::npos && s.size()-pos<128,4);
    auto number=pos+marker.size(),end=s.find('\n',number); Need(end!=std::string::npos && end>number,4);
    size_t xref=0; for(size_t i=number;i<end;++i) { Need(s[i]>='0' && s[i]<='9',4); Need(xref<=OutputLimit/10,4); xref=xref*10+size_t(s[i]-'0'); }
    Need(xref<pos && s.compare(xref,5,"xref\n")==0 && s.substr(end)=="\n%%EOF\n",4);
    BufferInputSource table("known-writer-xref",s.substr(xref));QPDFTokenizer lexer;size_t tokenCount=0;
    auto next=[&]() {Need(++tokenCount<=100000,2);return lexer.readToken(table,"known-writer-xref",false,128);};
    Need(next().isWord("xref"),4);size_t trailer=0;
    while(true) {
        auto first=next();if(first.isWord("trailer")) {trailer=xref+size_t(table.getLastOffset());break;}
        Need(first.isInteger(),4);auto countToken=next();Need(countToken.isInteger(),4);
        auto value=countToken.getValue();Need(!value.empty() && value.size()<=5,4);size_t count=0;
        for(char c:value) {Need(c>='0' && c<='9',4);count=count*10+size_t(c-'0');}Need(count>0 && count<=20000,2);
        for(size_t i=0;i<count;++i) {Need(next().isInteger() && next().isInteger(),4);auto flag=next();Need(flag.isWord("n") || flag.isWord("f"),4);}
    }
    Need(trailer>0 && trailer<pos,4);
    NSData *raw=[NSData dataWithBytes:s.data() length:s.size()]; QPDF written; Read(written,raw,checkpoint);
    H t=written.getTrailer(); Need(t.isDictionary() && !t.hasKey("/Prev") && !t.hasKey("/XRefStm"),4);
    if(hasID) t.replaceKey("/ID",H::parse(oldID.unparseResolved())); else t.removeKey("/ID");
    auto suffix="trailer\n"+t.unparseResolved()+s.substr(pos);
    Need(trailer+suffix.size()<=OutputLimit,2); s.replace(trailer,s.size()-trailer,suffix);
#if DEBUG && defined(LDUPDF_HEAD21_JOIN_TEST_TU)
    Head21JoinSerializedFault(s);
#endif
    NSData *result=[NSData dataWithBytes:s.data() length:s.size()]; QPDF checked; Read(checked,result,checkpoint);
#if DEBUG && defined(LDUPDF_HEAD21_JOIN_TEST_TU)
    Head21JoinBeforeWriteProof(pdf,checked,checkpoint);
#endif
    Exact proof(checkpoint); proof.dict(pdf.getTrailer(),checked.getTrailer(),0,{"/Size"});
#if DEBUG && defined(LDUPDF_HEAD21_JOIN_TEST_TU)
    Head21JoinAfterWriteProof();
#endif
    return result;
}
int Integer(id value,int low,int high) {
    Need([value isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)value)!=CFBooleanGetTypeID());
    double n=[value doubleValue]; Need(std::isfinite(n) && n==std::floor(n) && n>=low && n<=high); return int(n);
}
void Keys(NSDictionary *d,NSArray *names) {
    Need([d isKindOfClass:NSDictionary.class] && d.count==names.count);
    for(id key in d) Need([names containsObject:key]);
}
// Import only closed link payload containers. Resolve page references before
// copying any action/array; never copy a foreign page graph via an indirect /A.
H Import(QPDF& base,H h,std::vector<QPDFPageObjectHelper>& from,std::vector<QPDFPageObjectHelper>& to,unsigned depth=0) {
    Need(depth<=32 && !h.isStream(),2);
    const bool indirect=h.isIndirect();
    if(indirect) for(size_t i=0;i<from.size();++i) if(h.isSameObjectAs(from[i].getObjectHandle())) return to[i].getObjectHandle();
    H result;
    if(h.isArray()) {
        std::vector<H> values;for(auto child:h.getArrayAsVector()) values.push_back(Import(base,child,from,to,depth+1));result=H::newArray(values);
    } else if(h.isDictionary()) {
        result=H::newDictionary();for(auto const& key:h.getKeys()) result.replaceKey(key,Import(base,h.getKey(key),from,to,depth+1));
    } else {Need(!h.isReserved() && !h.isOperator());result=H::parse(h.unparseResolved());}
    return indirect?base.makeIndirectObject(result):result;
}
H Annotations(H page) { auto a=page.getKey("/Annots"); if(a.isNull()) return H::newArray(); Need(a.isArray() && a.getArrayNItems()<=10000,2);return a; }
H Rect(NSArray *values) {
    Need([values isKindOfClass:NSArray.class] && values.count==4); std::vector<H> result;
    double n[4]; for(int i=0;i<4;++i) { Need([values[i] isKindOfClass:NSNumber.class]); n[i]=[values[i] doubleValue];Need(std::isfinite(n[i]) && std::abs(n[i])<=1000000);result.push_back(H::newReal(n[i],17)); }
    Need(n[2]>n[0] && n[3]>n[1]); return H::newArray(result);
}
// Defense in depth at the private typed entry. Swift validatedTarget remains
// authoritative. These checks mirror its finite HTTP(S), credential/control,
// nested-percent and exact NSURL representation admission; no URL is opened.
std::string URIText(id value) {
    Need([value isKindOfClass:NSString.class]); NSString *uri=value;
    const NSUInteger length=[uri lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    Need(length<=2048,2);Need(length>0);
    Need([uri rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location==NSNotFound &&
         [uri rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location==NSNotFound);
    NSURLComponents *parts=[NSURLComponents componentsWithString:uri];
    NSString *scheme=parts.scheme.lowercaseString;
    Need(parts && ([scheme isEqual:@"http"] || [scheme isEqual:@"https"]) && parts.host.length>0 &&
         parts.user==nil && parts.password==nil && parts.URL && [[NSURL URLWithString:uri].absoluteString isEqual:uri]);
    NSString *current=uri;
    for(unsigned i=0;i<4;++i) {
        NSString *decoded=current.stringByRemovingPercentEncoding;
        Need(decoded && [decoded rangeOfString:@"\\"].location==NSNotFound &&
             [decoded rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location==NSNotFound);
        if([decoded isEqual:current] || [decoded rangeOfString:@"%"].location==NSNotFound) break;
        Need(i<3);current=decoded;
    }
    NSData *utf8=[uri dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];Need(utf8 && utf8.length==length);
    return std::string(static_cast<char const *>(utf8.bytes),utf8.length);
}
void ExistingURI(H value) {
    Need(value.isString());auto raw=value.getStringValue();Need(raw.size()<=8192,2);
    auto utf8=value.getUTF8Value();Need(utf8.size()<=2048,2);
    NSString *uri=[[NSString alloc] initWithBytes:utf8.data() length:utf8.size() encoding:NSUTF8StringEncoding];
    (void)URIText(uri);
}
void PageBounds(QPDFPageObjectHelper& page,H bounds) {
    H media=page.getAttribute("/MediaBox",false);Need(media.isArray() && media.getArrayNItems()==4);
    double box[4],rect[4];
    for(int i=0;i<4;++i) {
        H n=media.getArrayItem(i);Need(n.isNumber());box[i]=n.getNumericValue();
        Need(std::isfinite(box[i]) && std::abs(box[i])<=1000000);
        rect[i]=bounds.getArrayItem(i).getNumericValue();
    }
    Need(box[2]>box[0] && box[3]>box[1] && rect[0]>=box[0] && rect[1]>=box[1] && rect[2]<=box[2] && rect[3]<=box[3]);
}
// Returns a direct, detached action container. Only admitted URI or local
// Fit/XYZ targets can be replaced. Keep optional /Type while dropping exactly
// the old target-specific /D or /URI, never a blanket action dictionary loss.
H SelectedAction(H link,std::vector<QPDFPageObjectHelper>& pages,bool webOnly) {
    H action=H::newDictionary(),destination;
    if(link.hasKey("/A")) {
        Need(!link.hasKey("/Dest"));H old=link.getKey("/A");Need(old.isDictionary());
        Need(!old.hasKey("/Next"));
        if(old.hasKey("/Type")) Need(!old.getKey("/Type").isIndirect() && old.getKey("/Type").isNameAndEquals("/Action"));
        H kind=old.getKey("/S");Need(!kind.isIndirect());
        const bool web=kind.isNameAndEquals("/URI");
        Need(web || (!webOnly && kind.isNameAndEquals("/GoTo")));
        std::set<std::string> allowed=web?std::set<std::string>{"/Type","/S","/URI"}:std::set<std::string>{"/Type","/S","/D"};
        for(auto const& key:old.getKeys()) Need(allowed.count(key));
        action=old.shallowCopy();
        if(web) {ExistingURI(old.getKey("/URI"));return action;}
        Need(old.hasKey("/D"));destination=old.getKey("/D");
    } else {Need(!webOnly && link.hasKey("/Dest"));destination=link.getKey("/Dest");}
    Need(destination.isArray());auto items=destination.getArrayAsVector();Need(items.size()==2 || items.size()==5);
    Need(items[0].isIndirect());int ordinal=-1;
    for(size_t i=0;i<pages.size();++i) if(items[0].isSameObjectAs(pages[i].getObjectHandle())) {ordinal=int(i);break;}
    Need(ordinal>=0 && !items[1].isIndirect());
    if(items.size()==2) Need(items[1].isNameAndEquals("/Fit"));
    else {
        Need(items[1].isNameAndEquals("/XYZ") && items[4].isNull() && !items[4].isIndirect());
        H media=pages[ordinal].getAttribute("/MediaBox",false);Need(media.isArray() && media.getArrayNItems()==4);
        double box[4];for(int i=0;i<4;++i) {H n=media.getArrayItem(i);Need(n.isNumber());box[i]=n.getNumericValue();Need(std::isfinite(box[i]) && std::abs(box[i])<=1000000);}
        Need(box[2]>box[0] && box[3]>box[1]);
        for(int i=0;i<2;++i) {Need(items[i+2].isNumber() && !items[i+2].isIndirect());double n=items[i+2].getNumericValue();Need(std::isfinite(n) && n>=box[i] && n<=box[i+2]);}
    }
    action.removeKey("/D");return action;
}
H SelectedLink(std::vector<QPDFPageObjectHelper>& pages,int pageIndex,std::vector<H> const& annotations,int index,H bounds,BOOL (^checkpoint)(void)) {
    H selected=annotations[index];Need(selected.isIndirect() && selected.isDictionary());
    Need(selected.getKey("/Subtype").isNameAndEquals("/Link"));
    for(auto key:{"/QuadPoints","/IRT","/Popup","/Parent"}) Need(!selected.hasKey(key));
    if(selected.hasKey("/P")) Need(selected.getKey("/P").isSameObjectAs(pages[pageIndex].getObjectHandle()));
    if(selected.hasKey("/F")) {
        H flag=selected.getKey("/F");Need(flag.isInteger());auto n=flag.getIntValue();
        Need(n>=0 && n<=1023 && (n&(64|128|512))==0);
    }
    H rect=selected.getKey("/Rect");Need(rect.isArray() && rect.getArrayNItems()==4);
    for(int i=0;i<4;++i) {H n=rect.getArrayItem(i);Need(n.isNumber() && n.getNumericValue()==bounds.getArrayItem(i).getNumericValue());}
    // Mirror the current-token inventory's single-occurrence rule. Copying a
    // selected array/action never mutates a shared original container.
    size_t count=0,total=0;
    for(auto& page:pages) {
        Safe(checkpoint);auto values=Annotations(page.getObjectHandle()).getArrayAsVector();total+=values.size();Need(total<=4096,2);
        for(auto value:values) if(value.isSameObjectAs(selected)) ++count;
    }
    Need(count==1);return selected;
}
bool ReviewSubtype(NSString *subtype) {
    return [@[@"Highlight",@"Underline",@"Squiggly",@"StrikeOut",@"Text",@"FreeText",@"Ink",@"Line",@"Square",@"Circle",@"Polygon",@"PolyLine",@"Stamp"] containsObject:subtype];
}
void ReviewIdentity(NSString *identity) {
    Need([identity isKindOfClass:NSString.class] && identity.length==36);
    NSUUID *uuid=[[NSUUID alloc] initWithUUIDString:identity];Need(uuid && [uuid.UUIDString isEqual:identity]);
}
H ReviewBounds(NSArray<NSNumber *> *values) {
    H bounds=Rect(values);
    for(NSNumber *n in values)Need(CFGetTypeID((__bridge CFTypeRef)n)!=CFBooleanGetTypeID());
    return bounds;
}
void ReviewCGSelection(NSData *data,NSInteger selectedPage,NSString *identity,NSString *subtype,
                       NSArray<NSNumber *> *bounds,bool generated,BOOL (^checkpoint)(void)) {
    struct Input {CGDataProviderRef p=nullptr;CGPDFDocumentRef d=nullptr;
        ~Input(){if(d)CGPDFDocumentRelease(d);if(p)CGDataProviderRelease(p);}} input;
    Safe(checkpoint);Need(data.length>0 && data.length<=OutputLimit,2);
    input.p=CGDataProviderCreateWithCFData((__bridge CFDataRef)data);Need(input.p,9);
    input.d=CGPDFDocumentCreateWithProvider(input.p);Need(input.d && !CGPDFDocumentIsEncrypted(input.d),9);
    size_t pages=CGPDFDocumentGetNumberOfPages(input.d);Need(pages>0 && pages<=1000 && selectedPage>=0 && selectedPage<pages,9);
    size_t hits=0,total=0;
    for(size_t p=0;p<pages;++p) {
        Safe(checkpoint);CGPDFDictionaryRef page=CGPDFPageGetDictionary(CGPDFDocumentGetPage(input.d,p+1));CGPDFArrayRef annotations=nullptr;
        if(!CGPDFDictionaryGetArray(page,"Annots",&annotations)) continue;
        size_t count=CGPDFArrayGetCount(annotations);total+=count;Need(total<=4096,2);
        for(size_t i=0;i<count;++i) {
            CGPDFDictionaryRef a=nullptr;Need(CGPDFArrayGetDictionary(annotations,i,&a),9);
            CGPDFStringRef nm=nullptr;if(!CGPDFDictionaryGetString(a,"NM",&nm)) continue;
            CFStringRef text=CGPDFStringCopyTextString(nm);Need(text,9);
            NSString *name=(__bridge NSString *)text;NSUUID *uuid=[[NSUUID alloc] initWithUUIDString:name];
            bool match=[name isEqual:identity] || (uuid && [uuid.UUIDString isEqual:identity]);CFRelease(text);if(!match)continue;
            ++hits;Need(generated && p==size_t(selectedPage) && i+1==count,9);
            const char *type=nullptr;CGPDFArrayRef box=nullptr;CGPDFDictionaryRef ap=nullptr;CGPDFStreamRef normal=nullptr;
            Need(CGPDFDictionaryGetName(a,"Subtype",&type) && type && [subtype isEqual:[NSString stringWithUTF8String:type]],9);
            Need(CGPDFDictionaryGetArray(a,"Rect",&box) && CGPDFArrayGetCount(box)==4,9);
            for(size_t j=0;j<4;++j) {CGPDFReal n=0;Need(CGPDFArrayGetNumber(box,j,&n) && std::isfinite(n) && n==bounds[j].doubleValue,9);}
            Need(CGPDFDictionaryGetDictionary(a,"AP",&ap) && CGPDFDictionaryGetStream(ap,"N",&normal) && normal,9);
        }
    }
    Need(hits==(generated?1:0),9);Safe(checkpoint);
}
// A finite import grammar. Only the selected annotation's AP, fonts, images,
// color spaces and graphics states are reachable. Page/annotation relationships,
// actions, external streams, metadata and arbitrary helper dictionaries refuse.
// No candidate root/trailer/page resource is ever copied or reconstructed.
void ReviewUsedResources(H form,std::string const& program,BOOL (^checkpoint)(void)) {
    H resources=form.getKey("/Resources");Need(resources.isNull() || resources.isDictionary(),9);
    std::map<std::string,std::set<std::string>> used;
    struct Operand {bool name=false,number=false;std::string value;};Operand prior,last;
    BufferInputSource input("selected-review-appearance",program);QPDFTokenizer lexer;lexer.allowEOF();size_t count=0;
    auto use=[&](std::string const& category,Operand const& operand){Need(operand.name && resources.isDictionary(),9);H dict=resources.getKey(category);Need(dict.isDictionary() && dict.hasKey(operand.value),9);used[category].insert(operand.value);};
    while(true){Safe(checkpoint);Need(++count<=100000,2);auto token=lexer.readToken(input,"selected-review-appearance",false,InputLimit);
        Need(token.getType()!=QPDFTokenizer::tt_bad,9);if(token.getType()==QPDFTokenizer::tt_eof)break;
        if(token.getType()==QPDFTokenizer::tt_word){auto op=token.getValue();
            Need(op!="BI" && op!="ID" && op!="EI" && op!="sh",9);
            if(op=="Do")use("/XObject",last);
            else if(op=="Tf"){Need(last.number,9);use("/Font",prior);}
            else if(op=="gs")use("/ExtGState",last);
            else if(op=="CS" || op=="cs"){
                Need(last.name,9);if(last.value!="/DeviceRGB" && last.value!="/DeviceGray" && last.value!="/DeviceCMYK" && last.value!="/Pattern")use("/ColorSpace",last);
            }
            if(op=="rg" || op=="RG" || op=="g" || op=="G" || op=="k" || op=="K"){
                std::string name=(op=="rg" || op=="RG")?"/DefaultRGB":(op=="g" || op=="G")?"/DefaultGray":"/DefaultCMYK";
                H spaces=resources.isDictionary()?resources.getKey("/ColorSpace"):H::newNull();if(spaces.isDictionary() && spaces.hasKey(name))used["/ColorSpace"].insert(name);
            }
            prior={};last={};
        }else{Operand operand;
            if(token.getType()==QPDFTokenizer::tt_name){H name=H::parse(token.getRawValue());Need(name.isName(),9);operand.name=true;operand.value=name.getName();}
            operand.number=token.isInteger() || token.getType()==QPDFTokenizer::tt_real;prior=last;last=operand;
        }
    }
    if(resources.isDictionary())for(auto const& category:resources.getKeys())if(category!="/ProcSet"){
        H entries=resources.getKey(category);Need(entries.isDictionary() && entries.getKeys()==used[category],9);
    }
}
class ReviewClosure {
    BOOL (^checkpoint)(void);size_t nodes=0,streamBytes=0;
    std::set<QPDFObjGen> active,done;
    std::map<QPDFObjGen,std::string> roles;
    std::vector<QPDFPageObjectHelper>& pages;
    SelectedFontPrograms *fonts;
public:
    ReviewClosure(BOOL (^checkpoint)(void),std::vector<QPDFPageObjectHelper>& pages,SelectedFontPrograms *fonts=nullptr):checkpoint(checkpoint),pages(pages),fonts(fonts){}
    void visit(H value,unsigned depth=0,std::string role="value") {
        Safe(checkpoint);Need(++nodes<=8192 && depth<=48,2);
        if(fonts && value.isIndirect() && fonts->bytes.count(value.getObjGen())) {
            Need(role=="/FontFile2",9);
            if(fonts->used.insert(value.getObjGen()).second){streamBytes+=fonts->bytes.at(value.getObjGen()).size();Need(streamBytes<=InputLimit,2);}
            return;
        }
        if(value.isIndirect()) {
            for(auto& page:pages) Need(!value.isSameObjectAs(page.getObjectHandle()),9);
            auto id=value.getObjGen();Need(!active.count(id),9);if(done.count(id)){Need(roles[id]==role,9);return;}active.insert(id);roles[id]=role;
        }
        if(value.isStream()) {
            Need(role=="/N" || role=="/XObjectValue" || role=="/FontFile" || role=="/FontFile2" || role=="/FontFile3" || role=="/ToUnicode" || role=="/CIDToGIDMap" || role=="/CIDSet" || role=="/ColorSpaceValue",9);
            H d=value.getDict();
            if(role=="/N") Need(d.getKey("/Subtype").isNameAndEquals("/Form"),9);
            if(role=="/XObjectValue") Need(d.getKey("/Subtype").isNameAndEquals("/Form") || d.getKey("/Subtype").isNameAndEquals("/Image"),9);
            auto raw=Stream(value);streamBytes+=raw.size();Need(streamBytes<=InputLimit,2);
            auto decoded=Stream(value,true);
            if(role=="/ColorSpaceValue") {
                H channels=d.getKey("/N");Need(channels.isInteger(),9);auto n=channels.getIntValue();Need(n==1 || n==3 || n==4,9);
                Need(decoded.size()>=132 && decoded.size()<=4u*1024u*1024u && decoded.compare(36,4,"acsp")==0,9);
                auto be=[&](size_t i){Need(i+4<=decoded.size(),9);uint32_t v=0;for(size_t j=0;j<4;++j)v=(v<<8)|static_cast<unsigned char>(decoded[i+j]);return v;};
                Need(be(0)==decoded.size() && decoded.compare(16,4,n==3?"RGB ":n==1?"GRAY":"CMYK")==0,9);
                auto tags=be(128);Need(tags<=128 && 132u+12u*tags<=decoded.size(),2);
                for(uint32_t i=0;i<tags;++i){size_t at=132u+12u*i;uint32_t offset=be(at+4),length=be(at+8);Need(offset<=decoded.size() && length<=decoded.size()-offset,9);}
            }
            if(d.getKey("/Subtype").isNameAndEquals("/Form"))ReviewUsedResources(d,decoded,checkpoint);
            dictionary(d,depth+1,role);
        } else if(value.isDictionary()) dictionary(value,depth+1,role);
        else if(value.isArray()) {Need(value.getArrayNItems()<=65536,2);for(H item:value.getArrayAsVector())visit(item,depth+1,role);}
        else {Need(value.isNull() || value.isBool() || value.isNumber() || value.isName() || value.isString(),9);
            if(value.isNumber())Need(std::isfinite(value.getNumericValue()),9);
            if(value.isString())Need(value.getStringValue().size()<=InputLimit,2);}
        if(value.isIndirect()){active.erase(value.getObjGen());done.insert(value.getObjGen());}
    }
    void dictionary(H value,unsigned depth,std::string const& role) {
        static const std::set<std::string> keys={
            "/Type","/Subtype","/FormType","/BBox","/Matrix","/Resources","/Length","/Filter","/DecodeParms",
            "/Font","/XObject","/ExtGState","/ColorSpace","/ProcSet","/BaseFont","/Encoding","/FirstChar","/LastChar",
            "/Widths","/FontDescriptor","/FontName","/Flags","/FontBBox","/ItalicAngle","/Ascent","/Descent","/CapHeight",
            "/XHeight","/StemV","/StemH","/AvgWidth","/MaxWidth","/MissingWidth","/FontFile","/FontFile2","/FontFile3",
            "/Length1","/Length2","/Length3","/ToUnicode","/DescendantFonts","/CIDSystemInfo","/Registry","/Ordering","/CharSet","/FontFamily","/FontStretch","/FontWeight",
            "/Supplement","/CIDToGIDMap","/CIDSet","/DW","/W","/DW2","/W2","/BaseEncoding","/Differences",
            "/Width","/Height","/BitsPerComponent","/ImageMask","/Decode","/Interpolate","/SMask","/Mask","/Intent",
            "/Predictor","/Colors","/Columns","/EarlyChange","/N","/Alternate","/Range","/WhitePoint","/BlackPoint","/Gamma",
            "/ca","/CA","/BM","/AIS","/TK","/SA","/SM","/OP","/op","/OPM","/LW","/LC","/LJ","/ML","/D","/RI","/S","/I","/Name"};
        H type=value.getKey("/Type");
        if(!type.isNull())Need(type.isNameAndEquals("/XObject") || type.isNameAndEquals("/Font") || type.isNameAndEquals("/FontDescriptor") || type.isNameAndEquals("/ExtGState") || type.isNameAndEquals("/Encoding") || (role=="/BS" && type.isNameAndEquals("/Border")),9);
        const bool names=role=="/Font" || role=="/XObject" || role=="/ExtGState" || role=="/ColorSpace";
        std::set<std::string> allowed;
        if(names) {} // Only these four containers admit resource-name keys.
        else if(role=="/Resources")allowed={"/Font","/XObject","/ExtGState","/ColorSpace","/ProcSet"};
        else if(role=="/N" || role=="/XObjectValue") {
            allowed={"/Type","/Subtype","/FormType","/BBox","/Matrix","/Resources","/Length","/Filter","/DecodeParms"};
            if(value.getKey("/Subtype").isNameAndEquals("/Image"))allowed={"/Type","/Subtype","/Width","/Height","/ColorSpace","/BitsPerComponent","/ImageMask","/Decode","/Interpolate","/SMask","/Mask","/Intent","/Length","/Filter","/DecodeParms"};
        } else if(role=="/FontValue" || role=="/DescendantFonts")allowed={"/Type","/Subtype","/BaseFont","/Name","/FirstChar","/LastChar","/Widths","/FontDescriptor","/Encoding","/ToUnicode","/DescendantFonts","/CIDSystemInfo","/CIDToGIDMap","/DW","/W","/DW2","/W2"};
        else if(role=="/FontDescriptor")allowed={"/Type","/FontName","/FontFamily","/FontStretch","/FontWeight","/Flags","/FontBBox","/ItalicAngle","/Ascent","/Descent","/CapHeight","/XHeight","/StemV","/StemH","/AvgWidth","/MaxWidth","/MissingWidth","/FontFile","/FontFile2","/FontFile3","/CIDSet","/CharSet"};
        else if(role=="/Encoding")allowed={"/Type","/BaseEncoding","/Differences"};
        else if(role=="/CIDSystemInfo")allowed={"/Registry","/Ordering","/Supplement"};
        else if(role=="/GStateValue")allowed={"/Type","/ca","/CA","/BM","/AIS","/TK","/SA","/SM","/OP","/op","/OPM","/LW","/LC","/LJ","/ML","/D","/RI"};
        else if(role=="/BS")allowed={"/Type","/W","/S","/D"};
        else if(role=="/BE")allowed={"/S","/I"};
        else if(role=="/DecodeParms")allowed={"/Predictor","/Colors","/BitsPerComponent","/Columns","/EarlyChange"};
        else if(role=="/ColorSpaceValue")allowed={"/Length","/Filter","/DecodeParms","/N","/Alternate","/Range","/WhitePoint","/BlackPoint","/Gamma","/Matrix"};
        else if(role=="/FontFile" || role=="/FontFile2" || role=="/FontFile3" || role=="/ToUnicode" || role=="/CIDToGIDMap" || role=="/CIDSet")allowed={"/Length","/Length1","/Length2","/Length3","/Filter","/DecodeParms","/Subtype"};
        else Need(false,9);
        // Raw entries are essential for the selected FontDescriptor edge:
        // key enumeration must not null-filter/resolve its opaque program.
        for(auto const& entry:value.getDictAsMap()) {
            auto const& key=entry.first;
            Need(names || (keys.count(key) && allowed.count(key)),9);
            std::string next=names?(role=="/XObject"?"/XObjectValue":role=="/Font"?"/FontValue":role=="/ExtGState"?"/GStateValue":"/ColorSpaceValue"):key;
            // Image masks are selected image dependencies, never an arbitrary
            // stream escape. Font programs have their own explicit edge roles.
            if(key=="/SMask" || key=="/Mask")next="/XObjectValue";
            if(key=="/Alternate" || (role=="/XObjectValue" && key=="/ColorSpace"))next="/ColorSpaceValue";
            visit(entry.second,depth+1,next);
        }
    }
};
// Copy only an already validated selected closure. Missing-Length FontFile2
// references are transferred directly from their exact captured payload into
// destination streams, without resolving or rewriting the SDK document.
H CopyReview(QPDF& destination,H value,SelectedFontPrograms& fonts,
             std::map<QPDFObjGen,H>& aliases,size_t& nodes,BOOL (^checkpoint)(void),unsigned depth=0) {
    Safe(checkpoint);Need(++nodes<=8192 && depth<=48,2);
    if(value.isIndirect()) {
        auto found=aliases.find(value.getObjGen());if(found!=aliases.end())return found->second;
        auto font=fonts.bytes.find(value.getObjGen());
        if(font!=fonts.bytes.end()) {
            Need(fonts.used.count(font->first),9);H copied=destination.newStream(font->second);
            copied.getDict().replaceKey("/Length1",H::newInteger(font->second.size()));aliases.emplace(font->first,copied);return copied;
        }
    }
    H result;
    if(value.isStream()) {
        result=destination.newStream(Stream(value));
        if(value.isIndirect())aliases.emplace(value.getObjGen(),result);
        H d=value.getDict();for(auto const& entry:d.getDictAsMap())if(entry.first!="/Length")result.getDict().replaceKey(entry.first,CopyReview(destination,entry.second,fonts,aliases,nodes,checkpoint,depth+1));
        return result;
    }
    if(value.isDictionary()) {
        result=H::newDictionary();if(value.isIndirect()){result=destination.makeIndirectObject(result);aliases.emplace(value.getObjGen(),result);}
        for(auto const& entry:value.getDictAsMap())result.replaceKey(entry.first,CopyReview(destination,entry.second,fonts,aliases,nodes,checkpoint,depth+1));
    } else if(value.isArray()) {
        result=H::newArray();if(value.isIndirect()){result=destination.makeIndirectObject(result);aliases.emplace(value.getObjGen(),result);}
        for(H item:value.getArrayAsVector())result.appendItem(CopyReview(destination,item,fonts,aliases,nodes,checkpoint,depth+1));
    } else {
        result=H::parse(value.unparseResolved());
        if(value.isIndirect()){result=destination.makeIndirectObject(result);aliases.emplace(value.getObjGen(),result);}
    }
    return result;
}
// Data-only reader for the measured binary-plist scalar/container vocabulary.
// UID is represented by our inert value object; archived class names never
// resolve to executable classes and NSKeyedUnarchiver is never called.
class ReviewArchive {
    NSData *data;std::vector<size_t> offsets,ends;std::vector<id> values;std::set<size_t> active;
    size_t refWidth=0,table=0,work=0,unusedPhysical=0;BOOL (^checkpoint)(void);
    uint64_t integer(size_t& at,size_t count) {
        Need(count>0 && count<=8 && at<=table && count<=table-at,9);uint64_t n=0;
        for(size_t i=0;i<count;++i)n=(n<<8)|static_cast<unsigned char const *>(data.bytes)[at++];return n;
    }
    id object(size_t index,unsigned depth=0) {
        Safe(checkpoint);Need(index<offsets.size() && depth<=16 && ++work<=4096,2);
        if(values[index])return values[index];Need(active.insert(index).second,9);
        size_t at=offsets[index];unsigned marker=unsigned(integer(at,1)),kind=marker>>4,info=marker&15;id value=nil;
        auto count=[&](){if(info<15)return size_t(info);auto type=integer(at,1);Need((type>>4)==1 && (type&15)<=2,9);auto n=integer(at,size_t(1)<<(type&15));Need(n<=65536,2);return size_t(n);};
        if(marker==8 || marker==9)value=@(marker==9);
        else if(kind==1){Need(info<=3,9);value=@(integer(at,size_t(1)<<info));}
        else if(kind==2){Need(info==3,9);uint64_t bits=integer(at,8);double n=0;std::memcpy(&n,&bits,8);Need(std::isfinite(n),9);value=@(n);}
        else if(kind==8){Need(info<=3,9);auto n=integer(at,info+1);Need(n<512,9);value=[[LDUPdfReviewArchiveUID alloc] initWithIndex:NSUInteger(n)];}
        else if(kind==4 || kind==5 || kind==6) {
            size_t n=count(),bytes=n*(kind==6?2:1);Need(at<=table && bytes<=table-at,9);
            NSData *raw=[data subdataWithRange:NSMakeRange(at,bytes)];at+=bytes;
            if(kind==4)value=raw;
            else {value=[[NSString alloc] initWithData:raw encoding:kind==6?NSUTF16BigEndianStringEncoding:NSASCIIStringEncoding];Need(value,9);}
        } else if(kind==10 || kind==13) {
            size_t n=count();Need(n<=128 && at<=table && n*(kind==13?2:1)<=((table-at)/refWidth),2);
            std::vector<size_t> refs;for(size_t i=0;i<n*(kind==13?2:1);++i)refs.push_back(size_t(integer(at,refWidth)));
            if(kind==10){NSMutableArray *array=[NSMutableArray arrayWithCapacity:n];for(size_t r:refs)[array addObject:object(r,depth+1)];value=[array copy];}
            else {NSMutableDictionary *dict=[NSMutableDictionary dictionaryWithCapacity:n];for(size_t i=0;i<n;++i){id key=object(refs[i],depth+1);Need([key isKindOfClass:NSString.class] && !dict[key],9);dict[key]=object(refs[i+n],depth+1);}value=[dict copy];}
        } else Need(false,9);
        auto next=std::upper_bound(sorted.begin(),sorted.end(),offsets[index]);Need(at<=(next==sorted.end()?table:*next),9);
        values[index]=value;ends[index]=at;active.erase(index);return value;
    }
    std::vector<size_t> sorted;
public:
    ReviewArchive(NSData *data,BOOL (^checkpoint)(void)):data(data),checkpoint(checkpoint){}
    NSDictionary *read() {
        Need(data.length>=40 && data.length<=65536 && std::memcmp(data.bytes,"bplist00",8)==0,9);
        // Read the fixed trailer with the same checked integer primitive.
        table=data.length;size_t at=data.length-32;for(int i=0;i<6;++i)Need(integer(at,1)==0,9);
        size_t offsetWidth=size_t(integer(at,1));refWidth=size_t(integer(at,1));
        Need(offsetWidth>=1 && offsetWidth<=4 && refWidth>=1 && refWidth<=2,9);
        size_t count=size_t(integer(at,8)),root=size_t(integer(at,8)),start=size_t(integer(at,8));
        Need(count>0 && count<=512 && root<count && start>=8 && start<data.length-32 && count*offsetWidth==data.length-32-start,9);
        table=start;at=start;
        // Offset entries themselves live immediately after the object area.
        for(size_t i=0;i<count;++i){size_t limit=table;table=data.length-32;size_t n=size_t(integer(at,offsetWidth));table=limit;Need(n>=8 && n<start,9);offsets.push_back(n);}
        sorted=offsets;std::sort(sorted.begin(),sorted.end());Need(std::adjacent_find(sorted.begin(),sorted.end())==sorted.end(),9);
        values.resize(count);ends.resize(count);id result=object(root);Need([result isKindOfClass:NSDictionary.class],9);
        // Cocoa's measured physical table contains duplicate Boolean and UID
        // encodings that are not referenced by the binary root. They are NOT
        // additional NSKeyedArchiver semantic $objects. Admit only exact bytes
        // already represented by a reachable Boolean or one-byte UID; never
        // deserialize an unused container, string or arbitrary scalar.
        std::set<std::string> reachablePrimitives;auto raw=static_cast<char const *>(data.bytes);
        for(size_t i=0;i<count;++i)if(values[i]) {
            Safe(checkpoint);auto next=std::upper_bound(sorted.begin(),sorted.end(),offsets[i]);size_t end=next==sorted.end()?table:*next;
            Need(ends[i]==end,9);unsigned marker=static_cast<unsigned char>(raw[offsets[i]]);
            if((marker==8 || marker==9) && end-offsets[i]==1)reachablePrimitives.insert(std::string(raw+offsets[i],1));
            if(marker==0x80 && end-offsets[i]==2)reachablePrimitives.insert(std::string(raw+offsets[i],2));
        }
        for(size_t i=0;i<count;++i)if(!values[i]) {
            Safe(checkpoint);++unusedPhysical;auto next=std::upper_bound(sorted.begin(),sorted.end(),offsets[i]);size_t end=next==sorted.end()?table:*next;
            unsigned marker=static_cast<unsigned char>(raw[offsets[i]]);size_t size=(marker==8 || marker==9)?1:marker==0x80?2:0;
            Need(size>0 && end-offsets[i]==size && reachablePrimitives.count(std::string(raw+offsets[i],size)),9);
        }
        return result;
    }
    void requireMeasuredTokens(std::vector<std::string> const& tokens,size_t unused) {
        // A closed physical recipe, not a global parser/budget exception. Every
        // slot (including the exact unused Bool/one-byte-UID multiset) matches;
        // physical and semantic reference sharing cannot collapse or split.
        auto raw=static_cast<char const *>(data.bytes);
        #if DEBUG
        if(offsets.size()!=tokens.size() || unusedPhysical!=unused || refWidth!=1 ||
           static_cast<unsigned char>(raw[data.length-26])!=2 || offsets!=sorted || offsets.front()!=8)
            NSLog(@"T042-private-exact-header actualCount=%zu expectedCount=%zu actualUnused=%zu expectedUnused=%zu refWidth=%zu offsetWidth=%u sorted=%d first=%zu",
                offsets.size(),tokens.size(),unusedPhysical,unused,size_t(refWidth),unsigned(static_cast<unsigned char>(raw[data.length-26])),offsets==sorted,offsets.front());
        #endif
        Need(offsets.size()==tokens.size() && unusedPhysical==unused && refWidth==1 &&
             static_cast<unsigned char>(raw[data.length-26])==2 && offsets==sorted && offsets.front()==8,9);
        for(size_t i=data.length-16;i<data.length-8;++i)Need(raw[i]==0,9); // physical root zero
        for(size_t i=0;i<tokens.size();++i) {
            Safe(checkpoint);size_t end=i+1<offsets.size()?offsets[i+1]:table;
            #if DEBUG
            if(end-offsets[i]!=tokens[i].size() || std::memcmp(raw+offsets[i],tokens[i].data(),std::min(end-offsets[i],tokens[i].size()))!=0)
                NSLog(@"T042-private-exact-slot index=%zu actualSize=%zu expectedSize=%zu actualMarker=%u expectedMarker=%u",
                    i,end-offsets[i],tokens[i].size(),unsigned(static_cast<unsigned char>(raw[offsets[i]])),unsigned(uint8_t(tokens[i][0])));
            #endif
            Need(end-offsets[i]==tokens[i].size() && std::memcmp(raw+offsets[i],tokens[i].data(),tokens[i].size())==0,9);
        }
    }
    void requireUnusedBudget(bool ordinarySharedText) {
        // Budget selection occurs only AFTER complete semantic/profile proof.
        // No other archive can borrow the measured ordinary-FreeText limit.
        Need(unusedPhysical<=(ordinarySharedText?17u:16u),2);
        if(ordinarySharedText)Need(offsets.size()==165 && unusedPhysical==17,9);
    }
};
bool ReviewStringEqual(NSString *a,NSString *b) {
    return a && b && [[a dataUsingEncoding:NSUTF16BigEndianStringEncoding] isEqualToData:[b dataUsingEncoding:NSUTF16BigEndianStringEncoding]];
}
NSString *ReviewRTFPrefix() {
    return @"{\\rtf1\\ansi\\ansicpg1252\\cocoartf2908\n\\cocoatextscaling0\\cocoaplatform0{\\fonttbl\\f0\\fswiss\\fcharset0 Helvetica;}\n{\\colortbl;\\red255\\green255\\blue255;}\n{\\*\\expandedcolortbl;;}\n\\pard\\tx560\\tx1120\\tx1680\\tx2240\\tx2800\\tx3360\\tx3920\\tx4480\\tx5040\\tx5600\\tx6160\\tx6720\\pardirnatural\\partightenfactor0\n\n";
}
// Comparison tokens ONLY for the two captured inert data trees below. Class
// names are literal strings. No class lookup, keyed unarchive, RTF parser,
// generic graph reflection or output/archive writer is involved.
template<size_t N> std::string ReviewProfileToken(char const (&bytes)[N]) {return std::string(bytes,N-1);}
std::string ReviewProfileASCII(NSString *value) {
    NSData *bytes=[value dataUsingEncoding:NSASCIIStringEncoding allowLossyConversion:NO];
    Need(bytes && bytes.length<=128,9);std::string token;
    if(bytes.length<15)token.push_back(char(0x50+bytes.length));
    else {token.push_back(char(0x5f));token.push_back(char(0x10));token.push_back(char(bytes.length));}
    token.append(static_cast<char const *>(bytes.bytes),bytes.length);return token;
}
void ReviewMeasuredTextBoxSquare(H annotation,ReviewArchive& reader,NSArray *objects,bool textBox) {
    Need(objects.count==(textBox?30:20),9);
    // Semantic UID2 is independently valid and distinct from operation-bound
    // public NM. Author/T binds exactly; no fixture-specific UUID is trusted.
    NSString *uuid=objects[2],*author=objects[3];
    Need([uuid isKindOfClass:NSString.class] && uuid.length==36 && [author isKindOfClass:NSString.class],9);
    NSUUID *privateID=[[NSUUID alloc] initWithUUIDString:uuid];
    H nm=annotation.getKey("/NM"),t=annotation.getKey("/T");
    Need(nm.isString() && !nm.isIndirect() && t.isString() && !t.isIndirect(),9);
    auto publicUTF8=nm.getUTF8Value(),authorUTF8=t.getUTF8Value();
    NSString *publicName=[[NSString alloc] initWithBytes:publicUTF8.data() length:publicUTF8.size() encoding:NSUTF8StringEncoding];
    NSString *publicAuthor=[[NSString alloc] initWithBytes:authorUTF8.data() length:authorUTF8.size() encoding:NSUTF8StringEncoding];
    NSUUID *publicID=[[NSUUID alloc] initWithUUIDString:publicName];
    Need(privateID && publicID && ![privateID isEqual:publicID] &&
         ReviewStringEqual(author,publicAuthor),9);
    // Fixed geometry/style/content are the measured finite domain. Exact
    // scalar kinds and all semantic UID edges/classes are pinned by the
    // physical recipes, including Height=Y=X UID11 and reverse typing refs.
    auto rawKeys=[](H dictionary){Need(dictionary.isDictionary(),9);std::set<std::string> keys;
        for(auto const& entry:dictionary.getDictAsMap())keys.insert(entry.first);return keys;};
    std::set<std::string> standard=rawKeys(annotation);
    if(standard.count("/Type"))Need(!annotation.getKey("/Type").isIndirect() && annotation.getKey("/Type").isNameAndEquals("/Annot"),9);
    if(standard.count("/P"))Need(annotation.getKey("/P").isIndirect() && annotation.getKey("/P").isDictionary(),9); // ownership still checked by ReviewSelected
    for(auto key:{"/Type","/P","/AP","/AAPL:AKExtras"})standard.erase(key);
    Need(standard==(textBox?std::set<std::string>{"/BS","/C","/Contents","/DA","/F","/NM","/Rect","/Subtype","/T"}:
                           std::set<std::string>{"/BS","/C","/F","/NM","/RD","/Rect","/Subtype","/T"}),9);
    H extras=annotation.getKey("/AAPL:AKExtras");
    Need(rawKeys(extras)==std::set<std::string>{"/AAPL:AKPDFAnnotationDictionary","/AAPL:AKAnnotationObject"} &&
         rawKeys(extras.getKey("/AAPL:AKPDFAnnotationDictionary"))==standard,9);
    for(auto const& key:standard)Need(!annotation.getKey(key).isIndirect(),9);
    auto integers=[&](H value,std::vector<int> const& expected){Need(!value.isIndirect() && value.isArray() && value.getArrayNItems()==int(expected.size()),9);
        for(size_t i=0;i<expected.size();++i){H n=value.getArrayItem(int(i));Need(!n.isIndirect() && n.isInteger() && n.getIntValue()==expected[i],9);}};
    integers(annotation.getKey("/Rect"),textBox?std::vector<int>{40,40,140,80}:std::vector<int>{38,78,162,142});
    integers(annotation.getKey("/C"),textBox?std::vector<int>{1}:std::vector<int>{1,0,0});
    H border=annotation.getKey("/BS"),flags=annotation.getKey("/F");
    Need(!border.isIndirect() && border.isDictionary() && flags.isInteger() && flags.getIntValue()==4,9);
    if(textBox) {
        Need(rawKeys(border).empty() && annotation.getKey("/Contents").isString() &&
             !annotation.getKey("/Contents").isIndirect() && annotation.getKey("/Contents").getStringValue()=="T041 visible" &&
             annotation.getKey("/DA").isNameAndEquals("/Helvetica#2012#20Tf#200#20g"),9);
    } else {
        Need(rawKeys(border)==std::set<std::string>{"/W"} && border.getKey("/W").isInteger() && !border.getKey("/W").isIndirect() && border.getKey("/W").getIntValue()==2,9);
        integers(annotation.getKey("/RD"),{2,2,2,2});
    }
    std::string typing=[[ReviewRTFPrefix() stringByAppendingString:@"\\f0\\fs24 \\cf0 a}"] UTF8String];
    std::string annotationRTF=[[ReviewRTFPrefix() stringByAppendingString:@"\\f0\\fs24 \\cf0 T041 visible}"] UTF8String];
    auto R=[](auto const& literal){return ReviewProfileToken(literal);};
    auto S=[](NSString *literal){return ReviewProfileASCII(literal);};
    if(textBox) {
        // TextBox30: top.root UID1; all 30 semantic rows reachable.
        std::vector<std::string> tokens={
            /*0*/ R("\xd4\x01\x02\x03\x04\x05\x06\x07\x0a"), /*1*/ S(@"$version"), /*2*/ S(@"$archiver"),
            /*3*/ S(@"$top"), /*4*/ S(@"$objects"), /*5*/ R("\x12\x00\x01\x86\xa0"),
            /*6*/ S(@"NSKeyedArchiver"), /*7*/ R("\xd1\x08\x09"), /*8*/ S(@"root"),
            /*9*/ R("\x80\x01"), /*10*/ R("\xaf\x10\x1e\x0b\x0c\x42\x43\x44\x45\x53\x54\x55\x56\x57\x58\x59\x60\x64\x68\x6e\x6f\x77\x78\x79\x81\x82\x85\x8b\x8e\x90\x94\x97\x9f"), /*11*/ S(@"$null"),
            /*12*/ R("\xdf\x10\x1c\x0d\x0e\x0f\x10\x11\x12\x13\x14\x15\x16\x17\x18\x19\x1a\x1b\x1c\x1d\x1e\x1f\x20\x21\x22\x23\x24\x25\x26\x27\x28\x29\x2a\x2b\x2a\x2d\x2e\x2f\x2e\x30\x2a\x32\x33\x2d\x2a\x35\x36\x37\x2f\x2d\x39\x2a\x29\x2a\x2f\x3e\x3f\x40\x41"), /*13*/ S(@"shouldUsePlaceholderText"), /*14*/ S(@"textIsFixedHeight"),
            /*15*/ S(@"typingAttributesRTF"), /*16*/ S(@"textIsFixedWidth"), /*17*/ S(@"originalExifOrientation"),
            /*18*/ S(@"originalModelBaseScaleFactor"), /*19*/ S(@"foregroundColorSDR"), /*20*/ S(@"rotationAngle"),
            /*21*/ S(@"akVers"), /*22*/ S(@"AKIsFormFieldKey"), /*23*/ S(@"$class"),
            /*24*/ S(@"strokeWidth"), /*25*/ S(@"brushStyle"), /*26*/ S(@"textIsClipped"),
            /*27*/ S(@"akPlat"), /*28*/ S(@"fillColorString"), /*29*/ S(@"rectangle"),
            /*30*/ S(@"strokeColorString"), /*31*/ S(@"formContentType"), /*32*/ S(@"UUID"),
            /*33*/ S(@"hasShadow"), /*34*/ S(@"editsDisableAppearanceOverride"), /*35*/ S(@"dashed"),
            /*36*/ S(@"customPlaceholderText"), /*37*/ S(@"attributedString"), /*38*/ S(@"typingAttributes"),
            /*39*/ S(@"author"), /*40*/ S(@"annotationTextRTF"), /*41*/ R("\x09"),
            /*42*/ R("\x08"), /*43*/ R("\x80\x1b"), /*44*/ R("\x08"),
            /*45*/ R("\x10\x00"), /*46*/ R("\x23\x00\x00\x00\x00\x00\x00\x00\x00"), /*47*/ R("\x80\x00"),
            /*48*/ R("\x10\x02"), /*49*/ R("\x08"), /*50*/ R("\x80\x1d"),
            /*51*/ R("\x23\x3f\xf0\x00\x00\x00\x00\x00\x00"), /*52*/ R("\x08"), /*53*/ R("\x10\x01"),
            /*54*/ R("\x80\x04"), /*55*/ R("\x80\x05"), /*56*/ R("\x80\x00"),
            /*57*/ R("\x80\x02"), /*58*/ R("\x08"), /*59*/ R("\x09"),
            /*60*/ R("\x08"), /*61*/ R("\x80\x00"), /*62*/ R("\x80\x0f"),
            /*63*/ R("\x80\x1c"), /*64*/ R("\x80\x03"), /*65*/ R("\x80\x0d"),
            /*66*/ S(uuid), /*67*/ S(author), /*68*/ S(@"1.000000 1.000000 kCGColorSpaceGenericGrayGamma2_2 1.000000"),
            /*69*/ R("\xd3\x46\x47\x17\x48\x4d\x52"), /*70*/ S(@"NS.keys"), /*71*/ S(@"NS.objects"),
            /*72*/ R("\xa4\x49\x4a\x4b\x4c"), /*73*/ R("\x80\x06"), /*74*/ R("\x80\x07"),
            /*75*/ R("\x80\x08"), /*76*/ R("\x80\x09"), /*77*/ R("\xa4\x4e\x4f\x4f\x4f"),
            /*78*/ R("\x80\x0a"), /*79*/ R("\x80\x0b"), /*80*/ R("\x80\x0b"),
            /*81*/ R("\x80\x0b"), /*82*/ R("\x80\x0c"), /*83*/ S(@"Width"),
            /*84*/ S(@"Height"), /*85*/ S(@"Y"), /*86*/ S(@"X"),
            /*87*/ R("\x23\x40\x59\x00\x00\x00\x00\x00\x00"), /*88*/ R("\x23\x40\x44\x00\x00\x00\x00\x00\x00"), /*89*/ R("\xd2\x5a\x5b\x5c\x5d"),
            /*90*/ S(@"$classname"), /*91*/ S(@"$classes"), /*92*/ S(@"NSMutableDictionary"),
            /*93*/ R("\xa3\x5c\x5e\x5f"), /*94*/ S(@"NSDictionary"), /*95*/ S(@"NSObject"),
            /*96*/ R("\xd2\x61\x17\x62\x63"), /*97*/ S(@"NS.data"), /*98*/ R("\x4f\x11\x01\x43")+annotationRTF,
            /*99*/ R("\x80\x0e"), /*100*/ R("\xd2\x5a\x5b\x65\x66"), /*101*/ S(@"NSMutableData"),
            /*102*/ R("\xa3\x65\x67\x5f"), /*103*/ S(@"NSData"), /*104*/ R("\xd3\x69\x17\x6a\x6b\x6c\x6d"),
            /*105*/ S(@"NSString"), /*106*/ S(@"NSAttributes"), /*107*/ R("\x80\x10"),
            /*108*/ R("\x80\x1a"), /*109*/ R("\x80\x11"), /*110*/ S(@"T041 visible"),
            /*111*/ R("\xd3\x46\x47\x17\x70\x73\x76"), /*112*/ R("\xa2\x71\x72"), /*113*/ R("\x80\x12"),
            /*114*/ R("\x80\x13"), /*115*/ R("\xa2\x74\x75"), /*116*/ R("\x80\x14"),
            /*117*/ R("\x80\x17"), /*118*/ R("\x80\x19"), /*119*/ S(@"NSFont"),
            /*120*/ S(@"NSColor"), /*121*/ R("\xd4\x7a\x7b\x7c\x17\x7d\x7e\x7f\x80"), /*122*/ S(@"NSSize"),
            /*123*/ S(@"NSfFlags"), /*124*/ S(@"NSName"), /*125*/ R("\x23\x40\x28\x00\x00\x00\x00\x00\x00"),
            /*126*/ R("\x10\x10"), /*127*/ R("\x80\x15"), /*128*/ R("\x80\x16"),
            /*129*/ S(@"Helvetica"), /*130*/ R("\xd2\x5a\x5b\x83\x84"), /*131*/ S(@"NSFont"),
            /*132*/ R("\xa2\x83\x5f"), /*133*/ R("\xd3\x86\x87\x17\x88\x89\x8a"), /*134*/ S(@"NSWhite"),
            /*135*/ S(@"NSColorSpace"), /*136*/ R("\x42\x30\x00"), /*137*/ R("\x10\x03"),
            /*138*/ R("\x80\x18"), /*139*/ R("\xd2\x5a\x5b\x8c\x8d"), /*140*/ S(@"NSColor"),
            /*141*/ R("\xa2\x8c\x5f"), /*142*/ R("\xd2\x5a\x5b\x5e\x8f"), /*143*/ R("\xa2\x5e\x5f"),
            /*144*/ R("\xd2\x5a\x5b\x91\x92"), /*145*/ S(@"NSAttributedString"), /*146*/ R("\xa2\x93\x5f"),
            /*147*/ S(@"NSAttributedString"), /*148*/ R("\xd2\x61\x17\x95\x63"), /*149*/ R("\x4f\x11\x01\x38")+typing,
            /*150*/ R("\x80\x0e"), /*151*/ R("\xd3\x46\x47\x17\x98\x9b\x76"), /*152*/ R("\xa2\x72\x71"),
            /*153*/ R("\x80\x13"), /*154*/ R("\x80\x12"), /*155*/ R("\xa2\x75\x74"),
            /*156*/ R("\x80\x17"), /*157*/ R("\x80\x14"), /*158*/ R("\x80\x19"),
            /*159*/ R("\xd2\x5a\x5b\xa0\xa1"), /*160*/ S(@"AKTextBoxAnnotation"), /*161*/ R("\xa6\xa2\xa3\xa4\xa5\xa6\x5f"),
            /*162*/ S(@"AKTextBoxAnnotation"), /*163*/ S(@"AKRectangularShapeAnnotation"), /*164*/ S(@"AKShapeAnnotation"),
            /*165*/ S(@"AKStrokedAnnotation"), /*166*/ S(@"AKAnnotation")
        };
        reader.requireMeasuredTokens(tokens,16);
    }
    else {
        // Square20: top.root UID1; all 20 semantic rows reachable.
        std::vector<std::string> tokens={
            /*0*/ R("\xd4\x01\x02\x03\x04\x05\x06\x07\x0a"), /*1*/ S(@"$version"), /*2*/ S(@"$archiver"),
            /*3*/ S(@"$top"), /*4*/ S(@"$objects"), /*5*/ R("\x12\x00\x01\x86\xa0"),
            /*6*/ S(@"NSKeyedArchiver"), /*7*/ R("\xd1\x08\x09"), /*8*/ S(@"root"),
            /*9*/ R("\x80\x01"), /*10*/ R("\xaf\x10\x14\x0b\x0c\x3f\x40\x41\x42\x50\x51\x52\x53\x54\x55\x56\x57\x58\x5f\x63\x67\x6b\x6d"), /*11*/ S(@"$null"),
            /*12*/ R("\xdf\x10\x1b\x0d\x0e\x0f\x10\x11\x12\x13\x14\x15\x16\x17\x18\x19\x1a\x1b\x1c\x1d\x1e\x1f\x20\x21\x22\x23\x24\x25\x26\x27\x28\x28\x2a\x28\x2c\x2d\x2e\x2d\x2f\x30\x31\x32\x2c\x30\x34\x2e\x36\x37\x2c\x38\x30\x28\x30\x2e\x3d\x2d\x3e"), /*13*/ S(@"shouldUsePlaceholderText"), /*14*/ S(@"textIsFixedHeight"),
            /*15*/ S(@"typingAttributesRTF"), /*16*/ S(@"textIsFixedWidth"), /*17*/ S(@"originalExifOrientation"),
            /*18*/ S(@"originalModelBaseScaleFactor"), /*19*/ S(@"foregroundColorSDR"), /*20*/ S(@"rotationAngle"),
            /*21*/ S(@"akVers"), /*22*/ S(@"AKIsFormFieldKey"), /*23*/ S(@"$class"),
            /*24*/ S(@"strokeWidth"), /*25*/ S(@"brushStyle"), /*26*/ S(@"textIsClipped"),
            /*27*/ S(@"akPlat"), /*28*/ S(@"fillColorString"), /*29*/ S(@"rectangle"),
            /*30*/ S(@"strokeColorString"), /*31*/ S(@"formContentType"), /*32*/ S(@"UUID"),
            /*33*/ S(@"hasShadow"), /*34*/ S(@"editsDisableAppearanceOverride"), /*35*/ S(@"dashed"),
            /*36*/ S(@"customPlaceholderText"), /*37*/ S(@"typingAttributes"), /*38*/ S(@"cornerRadius"),
            /*39*/ S(@"author"), /*40*/ R("\x09"), /*41*/ R("\x09"),
            /*42*/ R("\x80\x0f"), /*43*/ R("\x09"), /*44*/ R("\x10\x00"),
            /*45*/ R("\x23\x00\x00\x00\x00\x00\x00\x00\x00"), /*46*/ R("\x80\x00"), /*47*/ R("\x10\x02"),
            /*48*/ R("\x08"), /*49*/ R("\x80\x13"), /*50*/ R("\x23\x40\x00\x00\x00\x00\x00\x00\x00"),
            /*51*/ R("\x08"), /*52*/ R("\x10\x01"), /*53*/ R("\x80\x00"),
            /*54*/ R("\x80\x05"), /*55*/ R("\x80\x04"), /*56*/ R("\x80\x02"),
            /*57*/ R("\x08"), /*58*/ R("\x09"), /*59*/ R("\x08"),
            /*60*/ R("\x80\x00"), /*61*/ R("\x80\x11"), /*62*/ R("\x80\x03"),
            /*63*/ S(uuid), /*64*/ S(author), /*65*/ S(@"1.000000 0.000000 0.000000 1.000000 kCGColorSpaceSRGB 1.000000"),
            /*66*/ R("\xd3\x43\x44\x17\x45\x4a\x4f"), /*67*/ S(@"NS.keys"), /*68*/ S(@"NS.objects"),
            /*69*/ R("\xa4\x46\x47\x48\x49"), /*70*/ R("\x80\x06"), /*71*/ R("\x80\x07"),
            /*72*/ R("\x80\x08"), /*73*/ R("\x80\x09"), /*74*/ R("\xa4\x4b\x4c\x4d\x4e"),
            /*75*/ R("\x80\x0a"), /*76*/ R("\x80\x0b"), /*77*/ R("\x80\x0c"),
            /*78*/ R("\x80\x0d"), /*79*/ R("\x80\x0e"), /*80*/ S(@"Width"),
            /*81*/ S(@"Height"), /*82*/ S(@"Y"), /*83*/ S(@"X"),
            /*84*/ R("\x23\x40\x5f\x00\x00\x00\x00\x00\x00"), /*85*/ R("\x23\x40\x50\x00\x00\x00\x00\x00\x00"), /*86*/ R("\x23\x40\x53\x80\x00\x00\x00\x00\x00"),
            /*87*/ R("\x23\x40\x43\x00\x00\x00\x00\x00\x00"), /*88*/ R("\xd2\x59\x5a\x5b\x5c"), /*89*/ S(@"$classname"),
            /*90*/ S(@"$classes"), /*91*/ S(@"NSMutableDictionary"), /*92*/ R("\xa3\x5b\x5d\x5e"),
            /*93*/ S(@"NSDictionary"), /*94*/ S(@"NSObject"), /*95*/ R("\xd2\x60\x17\x61\x62"),
            /*96*/ S(@"NS.data"), /*97*/ R("\x4f\x11\x01\x38")+typing, /*98*/ R("\x80\x10"),
            /*99*/ R("\xd2\x59\x5a\x64\x65"), /*100*/ S(@"NSMutableData"), /*101*/ R("\xa3\x64\x66\x5e"),
            /*102*/ S(@"NSData"), /*103*/ R("\xd3\x43\x44\x17\x68\x69\x6a"), /*104*/ R("\xa0"),
            /*105*/ R("\xa0"), /*106*/ R("\x80\x12"), /*107*/ R("\xd2\x59\x5a\x5d\x6c"),
            /*108*/ R("\xa2\x5d\x5e"), /*109*/ R("\xd2\x59\x5a\x6e\x6f"), /*110*/ S(@"AKRectAnnotation"),
            /*111*/ R("\xa6\x70\x71\x72\x73\x74\x5e"), /*112*/ S(@"AKRectAnnotation"), /*113*/ S(@"AKRectangularShapeAnnotation"),
            /*114*/ S(@"AKShapeAnnotation"), /*115*/ S(@"AKStrokedAnnotation"), /*116*/ S(@"AKAnnotation")
        };
        reader.requireMeasuredTokens(tokens,8);
    }
    // The exact normal AP program is an additional finite relation, NOT a
    // substitute for downstream dependency/font-payload, saved-consumer and
    // independent glyph/color/geometry proof. No AP is generated or changed.
    H ap=annotation.getKey("/AP");Need(!ap.isIndirect() && ap.isDictionary() && rawKeys(ap)==std::set<std::string>{"/N"},9);
    H normal=ap.getKey("/N");Need(normal.isIndirect() && normal.isStream(),9);
    H d=normal.getDict();
    Need(rawKeys(d)==std::set<std::string>{"/BBox","/Filter","/Length","/Resources","/Subtype","/Type"} &&
         d.getKey("/Type").isNameAndEquals("/XObject") && d.getKey("/Subtype").isNameAndEquals("/Form") &&
         d.getKey("/Filter").isNameAndEquals("/FlateDecode"),9);
    integers(d.getKey("/BBox"),textBox?std::vector<int>{0,0,100,40}:std::vector<int>{0,0,124,64});
    H resources=d.getKey("/Resources");Need(resources.isDictionary() && !resources.isIndirect() &&
        rawKeys(resources)==(textBox?std::set<std::string>{"/ColorSpace","/Font"}:std::set<std::string>{"/ColorSpace"}),9);
    H spaces=resources.getKey("/ColorSpace");Need(spaces.isDictionary() && !spaces.isIndirect() &&
        rawKeys(spaces)==(textBox?std::set<std::string>{"/CS1","/CS2"}:std::set<std::string>{"/CS1"}),9);
    for(auto const& key:spaces.getKeys()) {
        H space=spaces.getKey(key);Need(!space.isIndirect() && space.isArray() && space.getArrayNItems()==2 &&
            space.getArrayItem(0).isNameAndEquals("/ICCBased"),9);
        H icc=space.getArrayItem(1);Need(icc.isIndirect() && icc.isStream(),9);
        H channels=icc.getDict().getKey("/N");Need(channels.isInteger() && channels.getIntValue()==(textBox?1:3) &&
            icc.getDict().getKey("/Alternate").isNameAndEquals(textBox?"/DeviceGray":"/DeviceRGB"),9);
    }
    if(textBox) {
        Need(!spaces.getKey("/CS1").getArrayItem(1).isSameObjectAs(spaces.getKey("/CS2").getArrayItem(1)),9);
        H fonts=resources.getKey("/Font");Need(fonts.isDictionary() && !fonts.isIndirect() && rawKeys(fonts)==std::set<std::string>{"/TT1"},9);
        H font=fonts.getKey("/TT1");Need(font.isIndirect() && font.isDictionary() &&
            font.getKey("/Type").isNameAndEquals("/Font") && font.getKey("/Subtype").isNameAndEquals("/TrueType") &&
            font.getKey("/BaseFont").isNameAndEquals("/AAAAAA+Helvetica") && font.getKey("/Encoding").isNameAndEquals("/MacRomanEncoding"),9);
        H descriptor=font.getKey("/FontDescriptor");Need(descriptor.isIndirect() && descriptor.isDictionary() &&
            descriptor.getKey("/FontName").isNameAndEquals("/AAAAAA+Helvetica"),9);
        // Do not resolve the captured missing-Length FontFile2 here. The
        // existing deferred payload/role/use proof must still consume it.
    }
    if(textBox) Need(Stream(normal,true)=="q Q q 0 0 100 40 re W n /CS1 cs 1 sc 0 0 100 40 re f Q q 2 2 96 36 re W n\n/CS2 cs 0 sc q 0 1 -1 0 2 2 cm BT -0.0002 Tc 12 0 0 12 0 -11 Tm /TT1 1 Tf\n(T041 ) Tj ET Q q 0 1 -1 0 2 2 cm BT 12 0 0 12 0 -24 Tm /TT1 1 Tf [ (vi) -0.2\n(si) -0.2 (b) -0.2 (l) -0.2 (e) ] TJ ET Q Q q 0 0 100 40 re W n /CS1 CS 0\nSC 0.5 0.5 99 39 re S Q",9);
    else Need(Stream(normal,true)=="q Q q 0 0 124 64 re W n 2 w /CS1 CS 1 0 0 SC q 1 0 0 1 -38 -78 cm 40 80 120 60\nre S Q Q",9);
}
// Circle20 is its own measured inert recipe, never the Square count/profile.
// This gate runs only for a NEW selected Circle before extras omission. Every
// private key/type/UID edge/class/alias/unused token is pinned below; no class
// is resolved and the placeholder RTF is not interpreted as visible text.
void ReviewMeasuredCircle20(H annotation,ReviewArchive& reader,NSArray *objects,BOOL (^checkpoint)(void)) {
    Need(objects.count==20,9);
    NSString *uuid=objects[2],*author=objects[3];
    Need([uuid isKindOfClass:NSString.class] && uuid.length==36 && [author isKindOfClass:NSString.class],9);
    NSUUID *privateID=[[NSUUID alloc] initWithUUIDString:uuid];
    H nm=annotation.getKey("/NM"),t=annotation.getKey("/T");
    Need(nm.isString() && !nm.isIndirect() && t.isString() && !t.isIndirect(),9);
    auto publicUTF8=nm.getUTF8Value(),authorUTF8=t.getUTF8Value();
    NSString *publicName=[[NSString alloc] initWithBytes:publicUTF8.data() length:publicUTF8.size() encoding:NSUTF8StringEncoding];
    NSString *publicAuthor=[[NSString alloc] initWithBytes:authorUTF8.data() length:authorUTF8.size() encoding:NSUTF8StringEncoding];
    NSUUID *publicID=[[NSUUID alloc] initWithUUIDString:publicName];
    Need(privateID && publicID && ![privateID isEqual:publicID] && ReviewStringEqual(author,publicAuthor),9);
    NSData *authorBytes=[author dataUsingEncoding:NSASCIIStringEncoding allowLossyConversion:NO];
    Need(authorBytes && authorBytes.length<=128 && t.getStringValue()==std::string(static_cast<char const *>(authorBytes.bytes),authorBytes.length),9);
    for(unsigned char c:t.getStringValue())Need(c!=0,9); // no truncated public/private author binding
    auto rawKeys=[](H dictionary){Need(dictionary.isDictionary(),9);std::set<std::string> keys;
        for(auto const& entry:dictionary.getDictAsMap())keys.insert(entry.first);return keys;};
    auto standard=rawKeys(annotation);
    if(standard.count("/Type"))Need(!annotation.getKey("/Type").isIndirect() && annotation.getKey("/Type").isNameAndEquals("/Annot"),9);
    if(standard.count("/P"))Need(annotation.getKey("/P").isIndirect() && annotation.getKey("/P").isDictionary(),9); // ReviewSelected proves actual owning page
    for(auto key:{"/Type","/P","/AP","/AAPL:AKExtras"})standard.erase(key);
    Need(standard==std::set<std::string>{"/BS","/C","/F","/NM","/RD","/Rect","/Subtype","/T"} &&
         annotation.getKey("/Subtype").isNameAndEquals("/Circle"),9);
    H extras=annotation.getKey("/AAPL:AKExtras"),duplicate=extras.getKey("/AAPL:AKPDFAnnotationDictionary");
    Need(rawKeys(extras)==std::set<std::string>{"/AAPL:AKPDFAnnotationDictionary","/AAPL:AKAnnotationObject"} && rawKeys(duplicate)==standard,9);
    Exact duplicateProof(checkpoint);duplicateProof.opaqueSelectedFonts=true; // raw including-null dictionaries, local proof only
    for(auto const& key:standard){Need(!annotation.getKey(key).isIndirect(),9);duplicateProof.compare(duplicate.getKey(key),annotation.getKey(key));}
    auto integers=[&](H value,std::vector<int> const& expected){Need(!value.isIndirect() && value.isArray() && value.getArrayNItems()==int(expected.size()),9);
        for(size_t i=0;i<expected.size();++i){H n=value.getArrayItem(int(i));Need(!n.isIndirect() && n.isInteger() && n.getIntValue()==expected[i],9);}};
    integers(annotation.getKey("/Rect"),{38,78,162,142});integers(annotation.getKey("/RD"),{2,2,2,2});integers(annotation.getKey("/C"),{1,0,0});
    H border=annotation.getKey("/BS"),flags=annotation.getKey("/F");
    Need(rawKeys(border)==std::set<std::string>{"/W"} && !border.getKey("/W").isIndirect() && border.getKey("/W").isInteger() && border.getKey("/W").getIntValue()==2 && flags.isInteger() && flags.getIntValue()==4,9);
    std::string typing=[[ReviewRTFPrefix() stringByAppendingString:@"\\f0\\fs24 \\cf0 a}"] UTF8String];
    auto R=[](auto const& literal){return ReviewProfileToken(literal);};
    auto S=[](NSString *literal){return ReviewProfileASCII(literal);};
    // 116 physical = 108 reachable + 8 unused; semantic UID1 is slot12.
    // Exact26-key root, cornerRadius ABSENT; exact six-string oval class chain.
    std::vector<std::string> tokens={
        /*0*/ R("\xd4\x01\x02\x03\x04\x05\x06\x07\x0a"), /*1*/ S(@"$version"), /*2*/ S(@"$archiver"),
        /*3*/ S(@"$top"), /*4*/ S(@"$objects"), /*5*/ R("\x12\x00\x01\x86\xa0"),
        /*6*/ S(@"NSKeyedArchiver"), /*7*/ R("\xd1\x08\x09"), /*8*/ S(@"root"),
        /*9*/ R("\x80\x01"), /*10*/ R("\xaf\x10\x14\x0b\x0c\x3e\x3f\x40\x41\x4f\x50\x51\x52\x53\x54\x55\x56\x57\x5e\x62\x66\x6a\x6c"), /*11*/ S(@"$null"),
        /*12*/ R("\xdf\x10\x1a\x0d\x0e\x0f\x10\x11\x12\x13\x14\x15\x16\x17\x18\x19\x1a\x1b\x1c\x1d\x1e\x1f\x20\x21\x22\x23\x24\x25\x26\x27\x27\x29\x27\x2b\x2c\x2d\x2c\x2e\x2f\x30\x31\x2b\x2f\x33\x2d\x35\x36\x2b\x37\x2f\x27\x2f\x2d\x3c\x3d"), /*13*/ S(@"shouldUsePlaceholderText"), /*14*/ S(@"textIsFixedHeight"),
        /*15*/ S(@"typingAttributesRTF"), /*16*/ S(@"textIsFixedWidth"), /*17*/ S(@"originalExifOrientation"),
        /*18*/ S(@"originalModelBaseScaleFactor"), /*19*/ S(@"foregroundColorSDR"), /*20*/ S(@"rotationAngle"),
        /*21*/ S(@"akVers"), /*22*/ S(@"AKIsFormFieldKey"), /*23*/ S(@"$class"),
        /*24*/ S(@"strokeWidth"), /*25*/ S(@"brushStyle"), /*26*/ S(@"textIsClipped"),
        /*27*/ S(@"akPlat"), /*28*/ S(@"fillColorString"), /*29*/ S(@"rectangle"),
        /*30*/ S(@"strokeColorString"), /*31*/ S(@"formContentType"), /*32*/ S(@"UUID"),
        /*33*/ S(@"hasShadow"), /*34*/ S(@"editsDisableAppearanceOverride"), /*35*/ S(@"dashed"),
        /*36*/ S(@"customPlaceholderText"), /*37*/ S(@"typingAttributes"), /*38*/ S(@"author"),
        /*39*/ R("\x09"), /*40*/ R("\x09"), /*41*/ R("\x80\x0f"),
        /*42*/ R("\x09"), /*43*/ R("\x10\x00"), /*44*/ R("\x23\x00\x00\x00\x00\x00\x00\x00\x00"),
        /*45*/ R("\x80\x00"), /*46*/ R("\x10\x02"), /*47*/ R("\x08"),
        /*48*/ R("\x80\x13"), /*49*/ R("\x23\x40\x00\x00\x00\x00\x00\x00\x00"), /*50*/ R("\x08"),
        /*51*/ R("\x10\x01"), /*52*/ R("\x80\x00"), /*53*/ R("\x80\x05"),
        /*54*/ R("\x80\x04"), /*55*/ R("\x80\x02"), /*56*/ R("\x08"),
        /*57*/ R("\x09"), /*58*/ R("\x08"), /*59*/ R("\x80\x00"),
        /*60*/ R("\x80\x11"), /*61*/ R("\x80\x03"), /*62*/ S(uuid),
        /*63*/ S(author), /*64*/ S(@"1.000000 0.000000 0.000000 1.000000 kCGColorSpaceSRGB 1.000000"), /*65*/ R("\xd3\x42\x43\x17\x44\x49\x4e"),
        /*66*/ S(@"NS.keys"), /*67*/ S(@"NS.objects"), /*68*/ R("\xa4\x45\x46\x47\x48"),
        /*69*/ R("\x80\x06"), /*70*/ R("\x80\x07"), /*71*/ R("\x80\x08"),
        /*72*/ R("\x80\x09"), /*73*/ R("\xa4\x4a\x4b\x4c\x4d"), /*74*/ R("\x80\x0a"),
        /*75*/ R("\x80\x0b"), /*76*/ R("\x80\x0c"), /*77*/ R("\x80\x0d"),
        /*78*/ R("\x80\x0e"), /*79*/ S(@"Width"), /*80*/ S(@"Height"),
        /*81*/ S(@"Y"), /*82*/ S(@"X"), /*83*/ R("\x23\x40\x5f\x00\x00\x00\x00\x00\x00"),
        /*84*/ R("\x23\x40\x50\x00\x00\x00\x00\x00\x00"), /*85*/ R("\x23\x40\x53\x80\x00\x00\x00\x00\x00"), /*86*/ R("\x23\x40\x43\x00\x00\x00\x00\x00\x00"),
        /*87*/ R("\xd2\x58\x59\x5a\x5b"), /*88*/ S(@"$classname"), /*89*/ S(@"$classes"),
        /*90*/ S(@"NSMutableDictionary"), /*91*/ R("\xa3\x5a\x5c\x5d"), /*92*/ S(@"NSDictionary"),
        /*93*/ S(@"NSObject"), /*94*/ R("\xd2\x5f\x17\x60\x61"), /*95*/ S(@"NS.data"),
        /*96*/ R("\x4f\x11\x01\x38")+typing, /*97*/ R("\x80\x10"), /*98*/ R("\xd2\x58\x59\x63\x64"),
        /*99*/ S(@"NSMutableData"), /*100*/ R("\xa3\x63\x65\x5d"), /*101*/ S(@"NSData"),
        /*102*/ R("\xd3\x42\x43\x17\x67\x68\x69"), /*103*/ R("\xa0"), /*104*/ R("\xa0"),
        /*105*/ R("\x80\x12"), /*106*/ R("\xd2\x58\x59\x5c\x6b"), /*107*/ R("\xa2\x5c\x5d"),
        /*108*/ R("\xd2\x58\x59\x6d\x6e"), /*109*/ S(@"AKOvalAnnotation"), /*110*/ R("\xa6\x6f\x70\x71\x72\x73\x5d"),
        /*111*/ S(@"AKOvalAnnotation"), /*112*/ S(@"AKRectangularShapeAnnotation"), /*113*/ S(@"AKShapeAnnotation"),
        /*114*/ S(@"AKStrokedAnnotation"), /*115*/ S(@"AKAnnotation")
    };
    reader.requireMeasuredTokens(tokens,8);
    H ap=annotation.getKey("/AP");Need(!ap.isIndirect() && rawKeys(ap)==std::set<std::string>{"/N"},9);
    H normal=ap.getKey("/N");Need(normal.isIndirect() && normal.isStream(),9);H d=normal.getDict();
    Need(rawKeys(d)==std::set<std::string>{"/BBox","/Filter","/Length","/Resources","/Subtype","/Type"},9);
    for(auto key:{"/Type","/Subtype","/Filter","/Length"})Need(!d.getKey(key).isIndirect(),9);
    Need(d.getKey("/Type").isNameAndEquals("/XObject") && d.getKey("/Subtype").isNameAndEquals("/Form") && d.getKey("/Filter").isNameAndEquals("/FlateDecode") && d.getKey("/Length").isInteger() && d.getKey("/Length").getIntValue()==140,9);
    integers(d.getKey("/BBox"),{0,0,124,64});
    H resources=d.getKey("/Resources");Need(!resources.isIndirect() && rawKeys(resources)==std::set<std::string>{"/ColorSpace"},9);
    H spaces=resources.getKey("/ColorSpace");Need(!spaces.isIndirect() && rawKeys(spaces)==std::set<std::string>{"/CS1"},9);
    H space=spaces.getKey("/CS1");Need(!space.isIndirect() && space.isArray() && space.getArrayNItems()==2 && !space.getArrayItem(0).isIndirect() && space.getArrayItem(0).isNameAndEquals("/ICCBased"),9);
    H icc=space.getArrayItem(1);Need(icc.isIndirect() && icc.isStream() && !icc.isSameObjectAs(normal),9);H profile=icc.getDict();
    Need(rawKeys(profile)==std::set<std::string>{"/Alternate","/Filter","/Length","/N"},9);
    for(auto const& key:rawKeys(profile))Need(!profile.getKey(key).isIndirect(),9);
    Need(profile.getKey("/Alternate").isNameAndEquals("/DeviceRGB") && profile.getKey("/Filter").isNameAndEquals("/FlateDecode") && profile.getKey("/N").isInteger() && profile.getKey("/N").getIntValue()==3 && profile.getKey("/Length").isInteger() && profile.getKey("/Length").getIntValue()==2612,9);
    // Literal clip re W n is NOT the shape. The exact paint is one move,
    // FOUR cubic quadrants, h S, no fill/font/XObject/GS/Matrix. The existing
    // closure still proves resource roles/uses, ICC extents and no page edges.
    Need(Stream(normal,true)=="q Q q 0 0 124 64 re W n 2 w /CS1 CS 1 0 0 SC q 1 0 0 1 -38 -78 cm 160 110\nm 160 126.5685 133.1371 140 100 140 c 66.86292 140 40 126.5685 40 110 c 40\n93.43146 66.86292 80 100 80 c 133.1371 80 160 93.43146 160 110 c h S Q Q",9);
    auto pinned=[&](std::string const& bytes,size_t count,std::string const& expected){
        Safe(checkpoint);Need(bytes.size()==count,9);unsigned char digest[CC_SHA256_DIGEST_LENGTH];
        CC_SHA256(bytes.data(),CC_LONG(bytes.size()),digest);Need(std::string(reinterpret_cast<char const *>(digest),sizeof(digest))==expected,9);
    };
    pinned(Stream(normal),140,R("\x4f\xe7\x13\xb2\xd7\xc4\x5b\xd4\x38\x8e\xc7\xa0\xb8\x58\xf0\xf1\x36\xd9\x65\x00\x03\x21\x4f\x2a\xfa\x65\x96\x69\xd2\x28\x15\x22"));
    pinned(Stream(icc),2612,R("\x80\xe7\x9e\xcf\x6f\x2f\xbc\xc7\x64\x1c\x08\xa0\x03\xc5\xa2\x33\x1c\x0e\x70\x32\x81\xd8\xd9\x34\xbe\x56\x43\xea\xa5\x58\xbb\xdb"));
    pinned(Stream(icc,true),3144,R("\x2b\x3a\xa1\x64\x57\x79\xa9\xe6\x34\x74\x4f\xaf\x9b\x01\xe9\x10\x2b\x0c\x9b\x88\xfd\x6d\xec\xed\x79\x34\xdf\x86\xb9\x49\xaf\x7e"));
}
// Two named finite recipes. AKArrowAnnotation below is inert family data,
// never proof of a head. All21 semantic rows, their scalar kinds,
// root/class vocabularies, and BOTH levels of UID sharing are pinned by every
// physical token, including the exact15 unused tokens and their witnesses.
enum class ReviewSharedStart21Recipe { PlainLine21, OpenHead21 };
void ReviewMeasuredSharedStart21(H annotation,ReviewArchive& reader,NSArray *objects,
                                ReviewSharedStart21Recipe recipe,BOOL (^checkpoint)(void)) {
    // Recipe choice alone grants nothing: every branch-specific public field,
    // root reference/alias, AP and resource predicate below must also return.
    const bool head=recipe==ReviewSharedStart21Recipe::OpenHead21;
    Need(objects.count==21,9);
    NSString *uuid=objects[2],*author=objects[3];
    Need([uuid isKindOfClass:NSString.class] && uuid.length==36 && [author isKindOfClass:NSString.class],9);
    NSUUID *privateID=[[NSUUID alloc] initWithUUIDString:uuid];
    H nm=annotation.getKey("/NM"),t=annotation.getKey("/T");
    Need(!nm.isIndirect() && nm.isString() && !t.isIndirect() && t.isString(),9);
    auto publicBytes=nm.getStringValue();
    NSString *publicName=[[NSString alloc] initWithBytes:publicBytes.data() length:publicBytes.size() encoding:NSASCIIStringEncoding];
    NSUUID *publicID=[[NSUUID alloc] initWithUUIDString:publicName];
    Need(privateID && publicID && ReviewStringEqual(uuid,privateID.UUIDString) &&
         ReviewStringEqual(publicName,publicID.UUIDString) && ![privateID isEqual:publicID],9);
    NSData *authorBytes=[author dataUsingEncoding:NSASCIIStringEncoding allowLossyConversion:NO];
    Need(authorBytes && authorBytes.length<=128 && t.getStringValue()==std::string(static_cast<char const *>(authorBytes.bytes),authorBytes.length),9);
    for(unsigned char c:t.getStringValue())Need(c>=32 && c<=126,9);
    // Shape requests have no author parameter. Bind private author to actual
    // public T, never invent Reviewer or grant a new author policy.
    auto rawKeys=[](H dictionary){Need(dictionary.isDictionary(),9);std::set<std::string> keys;
        for(auto const& entry:dictionary.getDictAsMap())keys.insert(entry.first);return keys;};
    const std::set<std::string> standard={"/BS","/C","/F","/L","/LE","/NM","/Rect","/Subtype","/T"};
    auto expectedKeys=standard;expectedKeys.insert("/AP");expectedKeys.insert("/AAPL:AKExtras");
    Need(rawKeys(annotation)==expectedKeys,9); // Type/P/DA/CA etc ABSENT, including nulls
    H extras=annotation.getKey("/AAPL:AKExtras"),duplicate=extras.getKey("/AAPL:AKPDFAnnotationDictionary");
    Need(!extras.isIndirect() && rawKeys(extras)==std::set<std::string>{"/AAPL:AKPDFAnnotationDictionary","/AAPL:AKAnnotationObject"} &&
         !duplicate.isIndirect() && rawKeys(duplicate)==standard,9);
    Exact duplicateProof(checkpoint);duplicateProof.opaqueSelectedFonts=true; // local raw including-null dictionary comparison
    for(auto const& key:standard){Need(!annotation.getKey(key).isIndirect(),9);duplicateProof.compare(duplicate.getKey(key),annotation.getKey(key));}
    auto integers=[&](H value,std::vector<int> const& expected){Need(!value.isIndirect() && value.isArray() && value.getArrayNItems()==int(expected.size()),9);
        for(size_t i=0;i<expected.size();++i){H n=value.getArrayItem(int(i));Need(!n.isIndirect() && n.isInteger() && n.getIntValue()==expected[i],9);}};
    integers(annotation.getKey("/L"),{40,40,140,80});
    integers(annotation.getKey("/Rect"),head?std::vector<int>{32,32,148,88}:std::vector<int>{38,38,142,82});
    integers(annotation.getKey("/C"),{1,0,0});
    H border=annotation.getKey("/BS"),weight=border.getKey("/W"),flags=annotation.getKey("/F"),ends=annotation.getKey("/LE");
    Need(rawKeys(border)==std::set<std::string>{"/W"} && !weight.isIndirect() && weight.isInteger() && weight.getIntValue()==2 &&
         flags.isInteger() && flags.getIntValue()==4 && annotation.getKey("/Subtype").isNameAndEquals("/Line"),9);
    Need(!ends.isIndirect() && ends.isArray() && ends.getArrayNItems()==2,9);
    Need(!ends.getArrayItem(0).isIndirect() && ends.getArrayItem(0).isNameAndEquals("/None") &&
         !ends.getArrayItem(1).isIndirect() && ends.getArrayItem(1).isNameAndEquals(head?"/OpenArrow":"/None"),9);
    // Relations derive from the bound public L/Rect, in the FIXED measured
    // integer domain above. ReviewSelected binds actual page/NM/request bounds;
    // the unchanged Swift caller proves requested kind/style/L and sRGB paint.
    H geometry=annotation.getKey("/L"),rect=annotation.getKey("/Rect");
    double x0=geometry.getArrayItem(0).getIntValue(),y0=geometry.getArrayItem(1).getIntValue(),
           x1=geometry.getArrayItem(2).getIntValue(),y1=geometry.getArrayItem(3).getIntValue(),w=weight.getIntValue();
    const double padding=head?std::max(w,8.0):w;
    Need(x0==y0 && rect.getArrayItem(0).getIntValue()==std::min(x0,x1)-padding && rect.getArrayItem(1).getIntValue()==std::min(y0,y1)-padding &&
         rect.getArrayItem(2).getIntValue()==std::max(x0,x1)+padding && rect.getArrayItem(3).getIntValue()==std::max(y0,y1)+padding,9);
    for(auto pair:std::vector<std::pair<NSUInteger,double>>{{8,x0},{11,x1},{12,y1},{14,(x0+x1)/2},{15,(y0+y1)/2}}) {
        id n=objects[pair.first];Need([n isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)n)!=CFBooleanGetTypeID() && [n doubleValue]==pair.second,9);
    }
    std::string typing=[[ReviewRTFPrefix() stringByAppendingString:@"\\f0\\fs24 \\cf0 a}"] UTF8String];
    auto R=[](auto const& literal){return ReviewProfileToken(literal);};
    auto S=[](NSString *literal){return ReviewProfileASCII(literal);};
    // 130 physical =115 reachable +15 unused; slot75 references slot76 TWICE,
    // while equal-byte slot77 is unused. No semantic-equality alias shortcut.
    std::vector<std::string> tokens={
        /*0*/ R("\xd4\x01\x02\x03\x04\x05\x06\x07\x0a"),        /*1*/ S(@"$version"),        /*2*/ S(@"$archiver"),
        /*3*/ S(@"$top"),        /*4*/ S(@"$objects"),        /*5*/ R("\x12\x00\x01\x86\xa0"),
        /*6*/ S(@"NSKeyedArchiver"),        /*7*/ R("\xd1\x08\x09"),        /*8*/ S(@"root"),
        /*9*/ R("\x80\x01"),        /*10*/ R("\xaf\x10\x15\x0b\x0c\x42\x43\x44\x45\x4f\x50\x51\x52\x59\x61\x62\x63\x6b\x6c\x6d\x71\x75\x79\x7b"),        /*11*/ S(@"$null"),
        /*12*/ R("\xdf\x10\x1c\x0d\x0e\x0f\x10\x11\x12\x13\x14\x15\x16\x17\x18\x19\x1a\x1b\x1c\x1d\x1e\x1f\x20\x21\x22\x23\x24\x25\x26\x27\x28\x29\x2a\x2b\x2a\x2d\x2e\x2f\x30\x31\x2a\x33\x2d\x34\x2f\x2d\x36\x2a\x38\x2d\x39\x2a\x29\x2a\x2f\x3e\x3f\x40\x41"),        /*13*/ S(@"shouldUsePlaceholderText"),        /*14*/ S(@"textIsFixedHeight"),
        /*15*/ S(@"endPoint"),        /*16*/ S(@"textIsFixedWidth"),        /*17*/ S(@"originalExifOrientation"),
        /*18*/ S(@"originalModelBaseScaleFactor"),        /*19*/ S(@"foregroundColorSDR"),        /*20*/ S(@"typingAttributesRTF"),
        /*21*/ S(@"akVers"),        /*22*/ S(@"AKIsFormFieldKey"),        /*23*/ S(@"$class"),
        /*24*/ S(@"arrowHeadStyle"),        /*25*/ S(@"strokeWidth"),        /*26*/ S(@"fillColorString"),
        /*27*/ S(@"brushStyle"),        /*28*/ S(@"akPlat"),        /*29*/ S(@"textIsClipped"),
        /*30*/ S(@"strokeColorString"),        /*31*/ S(@"formContentType"),        /*32*/ S(@"UUID"),
        /*33*/ S(@"hasShadow"),        /*34*/ S(@"editsDisableAppearanceOverride"),        /*35*/ S(@"dashed"),
        /*36*/ S(@"customPlaceholderText"),        /*37*/ S(@"typingAttributes"),        /*38*/ S(@"startPoint"),
        /*39*/ S(@"midPoint"),        /*40*/ S(@"author"),        /*41*/ R("\x09"),
        /*42*/ R("\x08"),        /*43*/ R("\x80\x0a"),        /*44*/ R("\x08"),
        /*45*/ R("\x10\x00"),        /*46*/ R("\x23\x00\x00\x00\x00\x00\x00\x00\x00"),        /*47*/ R("\x80\x00"),
        /*48*/ R("\x80\x10"),        /*49*/ R("\x10\x02"),        /*50*/ R("\x08"),
        /*51*/ R("\x80\x14"),        /*52*/ R("\x23\x40\x00\x00\x00\x00\x00\x00\x00"),        /*53*/ R("\x80\x00"),
        /*54*/ R("\x10\x01"),        /*55*/ R("\x08"),        /*56*/ R("\x80\x04"),
        /*57*/ R("\x80\x02"),        /*58*/ R("\x08"),        /*59*/ R("\x09"),
        /*60*/ R("\x08"),        /*61*/ R("\x80\x00"),        /*62*/ R("\x80\x12"),
        /*63*/ R("\x80\x05"),        /*64*/ R("\x80\x0d"),        /*65*/ R("\x80\x03"),
        /*66*/ S(uuid),        /*67*/ S(author),        /*68*/ S(@"1.000000 0.000000 0.000000 1.000000 kCGColorSpaceSRGB 1.000000"),
        /*69*/ R("\xd3\x46\x47\x17\x48\x4b\x4e"),        /*70*/ S(@"NS.keys"),        /*71*/ S(@"NS.objects"),
        /*72*/ R("\xa2\x49\x4a"),        /*73*/ R("\x80\x06"),        /*74*/ R("\x80\x07"),
        /*75*/ R("\xa2\x4c\x4c"),        /*76*/ R("\x80\x08"),        /*77*/ R("\x80\x08"),
        /*78*/ R("\x80\x09"),        /*79*/ S(@"X"),        /*80*/ S(@"Y"),
        /*81*/ R("\x23\x40\x44\x00\x00\x00\x00\x00\x00"),        /*82*/ R("\xd2\x53\x54\x55\x56"),        /*83*/ S(@"$classname"),
        /*84*/ S(@"$classes"),        /*85*/ S(@"NSMutableDictionary"),        /*86*/ R("\xa3\x55\x57\x58"),
        /*87*/ S(@"NSDictionary"),        /*88*/ S(@"NSObject"),        /*89*/ R("\xd3\x46\x47\x17\x5a\x5d\x4e"),
        /*90*/ R("\xa2\x49\x4a"),        /*91*/ R("\x80\x06"),        /*92*/ R("\x80\x07"),
        /*93*/ R("\xa2\x5e\x5f"),        /*94*/ R("\x80\x0b"),        /*95*/ R("\x80\x0c"),
        /*96*/ R("\x80\x09"),        /*97*/ R("\x23\x40\x61\x80\x00\x00\x00\x00\x00"),        /*98*/ R("\x23\x40\x54\x00\x00\x00\x00\x00\x00"),
        /*99*/ R("\xd3\x46\x47\x17\x64\x67\x4e"),        /*100*/ R("\xa2\x49\x4a"),        /*101*/ R("\x80\x06"),
        /*102*/ R("\x80\x07"),        /*103*/ R("\xa2\x68\x69"),        /*104*/ R("\x80\x0e"),
        /*105*/ R("\x80\x0f"),        /*106*/ R("\x80\x09"),        /*107*/ R("\x23\x40\x56\x80\x00\x00\x00\x00\x00"),
        /*108*/ R("\x23\x40\x4e\x00\x00\x00\x00\x00\x00"),        /*109*/ R("\xd2\x6e\x17\x6f\x70"),        /*110*/ S(@"NS.data"),
        /*111*/ R("\x4f\x11\x01\x38")+typing,        /*112*/ R("\x80\x11"),        /*113*/ R("\xd2\x53\x54\x72\x73"),
        /*114*/ S(@"NSMutableData"),        /*115*/ R("\xa3\x72\x74\x58"),        /*116*/ S(@"NSData"),
        /*117*/ R("\xd3\x46\x47\x17\x76\x77\x78"),        /*118*/ R("\xa0"),        /*119*/ R("\xa0"),
        /*120*/ R("\x80\x13"),        /*121*/ R("\xd2\x53\x54\x57\x7a"),        /*122*/ R("\xa2\x57\x58"),
        /*123*/ R("\xd2\x53\x54\x7c\x7d"),        /*124*/ S(@"AKArrowAnnotation"),        /*125*/ R("\xa5\x7e\x7f\x80\x81\x58"),
        /*126*/ S(@"AKArrowAnnotation"),        /*127*/ S(@"AKShapeAnnotation"),        /*128*/ S(@"AKStrokedAnnotation"),
        /*129*/ S(@"AKAnnotation")
    };
    if(head) {
        // Absolute archive byte155 is root token12's value-reference at42.
        // HeadCode2 MUST share existing integer2 token49 with akVers2; change
        // the expected edge only. Scalar45/49 and every other token stay exact.
        Need(tokens[12].size()==59 && static_cast<unsigned char>(tokens[12][42])==45,9);
        tokens[12][42]=49;
    }
    reader.requireMeasuredTokens(tokens,15);
    reader.requireUnusedBudget(false); // existing16 ceiling, never increased
    H ap=annotation.getKey("/AP");Need(!ap.isIndirect() && rawKeys(ap)==std::set<std::string>{"/N"},9);
    H normal=ap.getKey("/N");Need(normal.isIndirect() && normal.isStream(),9);H d=normal.getDict();
    Need(rawKeys(d)==std::set<std::string>{"/BBox","/Filter","/Length","/Resources","/Subtype","/Type"},9);
    for(auto key:{"/Type","/Subtype","/Filter","/Length"})Need(!d.getKey(key).isIndirect(),9);
    Need(d.getKey("/Type").isNameAndEquals("/XObject") && d.getKey("/Subtype").isNameAndEquals("/Form") &&
         d.getKey("/Filter").isNameAndEquals("/FlateDecode") && d.getKey("/Length").isInteger() && d.getKey("/Length").getIntValue()==(head?119:84),9);
    integers(d.getKey("/BBox"),head?std::vector<int>{0,0,116,56}:std::vector<int>{0,0,104,44});
    H resources=d.getKey("/Resources");Need(!resources.isIndirect() && rawKeys(resources)==std::set<std::string>{"/ColorSpace"},9);
    H spaces=resources.getKey("/ColorSpace");Need(!spaces.isIndirect() && rawKeys(spaces)==std::set<std::string>{"/CS1"},9);
    H space=spaces.getKey("/CS1");Need(!space.isIndirect() && space.isArray() && space.getArrayNItems()==2 &&
        !space.getArrayItem(0).isIndirect() && space.getArrayItem(0).isNameAndEquals("/ICCBased"),9);
    H icc=space.getArrayItem(1);Need(icc.isIndirect() && icc.isStream() && !icc.isSameObjectAs(normal),9);H profile=icc.getDict();
    Need(rawKeys(profile)==std::set<std::string>{"/Alternate","/Filter","/Length","/N"},9);
    for(auto const& key:rawKeys(profile))Need(!profile.getKey(key).isIndirect(),9);
    Need(profile.getKey("/Alternate").isNameAndEquals("/DeviceRGB") && profile.getKey("/Filter").isNameAndEquals("/FlateDecode") &&
         profile.getKey("/N").isInteger() && profile.getKey("/N").getIntValue()==3 &&
         profile.getKey("/Length").isInteger() && profile.getKey("/Length").getIntValue()==2612,9);
    // Plain literal is clip + ONE shaft; Head21 adds the measured open wing.
    // Neither permits fill/close/text/font/GS/XObject/Matrix. Public decimal
    // head serialization is pinned here; expected paint remains request math.
    // Existing ReviewClosure independently validates roles/uses/cycles/pages
    // and ICC extents. Exact ICC bytes pin all17 tags and shared TRC aliases.
    Need(Stream(normal,true)==(head?
        "q Q q 0 0 116 56 re W n 2 w 1 J 1 j /CS1 CS 1 0 0 SC q 1 0 0 1 -32 -32 cm\n40 40 m 140 80 l S Q q 1 0 0 1 -32 -32 cm 131.0866 80.74278 m 140 80 l 134.0577\n73.31497 l S Q Q":
        "q Q q 0 0 104 44 re W n 2 w 1 J 1 j /CS1 CS 1 0 0 SC q 1 0 0 1 -38 -38 cm\n40 40 m 140 80 l S Q Q"),9);
    auto pinned=[&](std::string const& bytes,size_t count,std::string const& expected){
        Safe(checkpoint);Need(bytes.size()==count,9);unsigned char digest[CC_SHA256_DIGEST_LENGTH];
        CC_SHA256(bytes.data(),CC_LONG(bytes.size()),digest);Need(std::string(reinterpret_cast<char const *>(digest),sizeof(digest))==expected,9);
    };
    if(head) {
        pinned(Stream(normal),119,R("\xd1\x80\xcc\xec\xd9\x6a\x6f\xba\x0c\xce\xa5\x76\x6f\xab\x7a\xbb\x16\x76\xea\xe8\x60\x30\xa6\x02\x0a\x7f\x1a\xf6\x19\xf5\x95\x82"));
        pinned(Stream(normal,true),170,R("\xbc\x2e\xc4\x15\x9d\x99\xc4\xdb\x9e\xa2\x02\xca\x9b\xd1\x40\x2b\x9e\x12\xcf\x73\x04\xd7\x70\xa2\x1e\x99\xec\xdb\x66\xb4\xd3\x1a"));
    } else {
        pinned(Stream(normal),84,R("\x76\xd4\x8d\x70\xf9\x9f\x4f\xa6\x43\xa8\xd9\xbb\x4a\x80\x96\xda\xdf\xa8\x01\x95\x1a\xd0\xf3\xce\x23\x06\xe1\xab\xbf\x8b\x90\xe8"));
        pinned(Stream(normal,true),96,R("\xc9\xc3\x07\x39\x00\x95\x60\xd8\xfc\x42\xe1\x2e\x02\x90\x8b\xf2\xd5\xa5\xdf\x36\xdf\x0b\x13\x20\xf5\x38\x84\x3a\xbc\x0a\xb2\x69"));
    }
    pinned(Stream(icc),2612,R("\x80\xe7\x9e\xcf\x6f\x2f\xbc\xc7\x64\x1c\x08\xa0\x03\xc5\xa2\x33\x1c\x0e\x70\x32\x81\xd8\xd9\x34\xbe\x56\x43\xea\xa5\x58\xbb\xdb"));
    pinned(Stream(icc,true),3144,R("\x2b\x3a\xa1\x64\x57\x79\xa9\xe6\x34\x74\x4f\xaf\x9b\x01\xe9\x10\x2b\x0c\x9b\x88\xfd\x6d\xec\xed\x79\x34\xdf\x86\xb9\x49\xaf\x7e"));
}
void ReviewMeasuredSharedStartLine21(H annotation,ReviewArchive& reader,NSArray *objects,BOOL (^checkpoint)(void)) {
    ReviewMeasuredSharedStart21(annotation,reader,objects,ReviewSharedStart21Recipe::PlainLine21,checkpoint);
}
void ReviewMeasuredSharedStartHead21(H annotation,ReviewArchive& reader,NSArray *objects,BOOL (^checkpoint)(void)) {
    ReviewMeasuredSharedStart21(annotation,reader,objects,ReviewSharedStart21Recipe::OpenHead21,checkpoint);
}
// Single-line36 is a request-keyed finite recipe, not a new archive grammar.
// Every physical token fixes semantic UID/class/type/alias/RTF/paragraph edges;
// ONLY private UUID and the immutable producer's ASCII author are dynamic.
// Read-only, source-derived subset witness. No font loader, writer, execution,
// candidate hash certificate or source-file lookup. The closed table sequence
// originates in a fresh public CTFont selected before candidate serialization.
struct ReviewFontBytes {
    std::string b;
    explicit ReviewFontBytes(NSData *d) {Need([d isKindOfClass:NSData.class] && d.length>0 && d.length<=1048576,9);b.assign(static_cast<char const *>(d.bytes),d.length);}
    explicit ReviewFontBytes(std::string s):b(std::move(s)) {}
    unsigned u16(size_t i) const {Need(i<=b.size() && b.size()-i>=2,9);return (uint8_t(b[i])<<8)|uint8_t(b[i+1]);}
    uint32_t u32(size_t i) const {return (uint32_t(u16(i))<<16)|u16(i+2);}
    int s16(size_t i) const {return int16_t(u16(i));}
    std::string part(size_t i,size_t n)const {Need(i<=b.size() && n<=b.size()-i,9);return b.substr(i,n);}
};
void ReviewPut16(std::string& s,size_t at,unsigned n) {Need(n<=65535 && at<=s.size() && s.size()-at>=2,9);s[at]=char(n>>8);s[at+1]=char(n);}
void ReviewAppend16(std::string& s,unsigned n) {Need(n<=65535,9);s+=char(n>>8);s+=char(n);}
void ReviewAppend32(std::string& s,uint32_t n) {s+=char(n>>24);s+=char(n>>16);s+=char(n>>8);s+=char(n);}
struct ReviewTrustedSubset {
    std::map<unsigned,unsigned> codeGlyph,codeWidth;
    size_t end=0;
};
ReviewTrustedSubset ReviewProveTrustedSubset(std::string const& payload,NSArray<NSData *> *tables,
                                           NSArray<NSNumber *> *usedPairs,BOOL (^checkpoint)(void)) {
    Safe(checkpoint);Need([tables isKindOfClass:NSArray.class] && tables.count==13 &&
        [usedPairs isKindOfClass:NSArray.class] && usedPairs.count>0 && usedPairs.count<=8192 && usedPairs.count%2==0,9);
    std::vector<ReviewFontBytes> src;size_t total=0;
    for(id t in tables){ReviewFontBytes b(t);total+=b.b.size();Need(total<=InputLimit,2);src.push_back(std::move(b));}
    auto const& head=src[0];auto const& hhea=src[1];auto const& maxp=src[2];auto const& cmap=src[3];
    auto const& glyf=src[4];auto const& hmtx=src[5];auto const& loca=src[6];auto const& post=src[11];auto const& zapf=src[12];
    Need(head.b.size()==54 && head.u32(0)==0x10000 && head.u32(12)==0x5f0f3cf5 && head.u16(18)==2048 && head.s16(50)==1 &&
         hhea.b.size()==36 && hhea.u32(0)==0x10000 && maxp.b.size()==32 && maxp.u32(0)==0x10000,9);
    unsigned sourceCount=maxp.u16(4);Need(sourceCount>0 && sourceCount<=65535 && hhea.u16(34)==sourceCount &&
        hmtx.b.size()==4*sourceCount && loca.b.size()==4*(sourceCount+1) && post.u32(0)==0x20000 && post.u16(32)==sourceCount &&
        post.b.size()>=34+2*sourceCount && zapf.u32(0)==0x10000 && zapf.b.size()>=8+4*sourceCount,9);
    for(unsigned g=0;g<sourceCount;++g){Safe(checkpoint);Need(loca.u32(4*g)<=loca.u32(4*(g+1)) && loca.u32(4*(g+1))<=glyf.b.size(),9);}
    Need(cmap.u16(0)==0 && cmap.u16(2)>0 && cmap.u16(2)<=32,9);size_t macAt=0;
    for(unsigned i=0;i<cmap.u16(2);++i){size_t p=4+8*i;unsigned off=cmap.u32(p+4);
        if(cmap.u16(p)==1 && cmap.u16(p+2)==0 && cmap.u16(off)==6 && cmap.u16(off+4)==0){Need(macAt==0,9);macAt=off;}}
    Need(macAt && cmap.u16(macAt+2)==522 && cmap.u16(macAt+6)==0 && cmap.u16(macAt+8)==256,9);
    std::vector<unsigned> mac(256);for(unsigned c=0;c<256;++c){mac[c]=cmap.u16(macAt+10+2*c);Need(mac[c]<sourceCount,9);}
    auto value=[](id n)->double {Need([n isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)n)!=CFBooleanGetTypeID() && std::isfinite([n doubleValue]),9);return [n doubleValue];};
    std::set<unsigned> required={0};ReviewTrustedSubset proof;
    for(NSUInteger i=0;i<usedPairs.count;i+=2){double c=value(usedPairs[i]),g=value(usedPairs[i+1]);Need(c>=0 && c<=255 && c==std::floor(c) && g>0 && g<sourceCount && g==std::floor(g) && mac[unsigned(c)]==unsigned(g),9);
        required.insert(unsigned(g));proof.codeGlyph[unsigned(c)]=unsigned(g);
        proof.codeWidth[unsigned(c)]=unsigned(std::floor(hmtx.u16(4*unsigned(g))*1000.0/2048+0.5));}
    struct Glyph {std::string bytes;unsigned points=0,contours=0,depth=0;std::vector<unsigned> children;std::vector<size_t> patches;};
    std::map<unsigned,Glyph> facts;std::set<unsigned> active;
    std::function<Glyph const&(unsigned)> visit=[&](unsigned g)->Glyph const& {
        Safe(checkpoint);Need(g<sourceCount && active.size()<16 && !active.count(g),9);
        auto known=facts.find(g);if(known!=facts.end())return known->second;
        active.insert(g);Glyph f;size_t from=loca.u32(4*g),to=loca.u32(4*(g+1));f.bytes=glyf.part(from,to-from);
        if(!f.bytes.empty()) {
            ReviewFontBytes b(f.bytes);Need(b.b.size()>=10 && b.b.size()%4==0,9);int co=b.s16(0);
            if(co>=0){Need(co<=32767,9);f.contours=unsigned(co);if(co)f.points=b.u16(10+2*(co-1))+1;}
            else {
                Need(co == -1,9);size_t at=10;unsigned flags=0;
                do {Need(f.children.size()<128,2);flags=b.u16(at);Need((flags&~0x1fff)==0,9);unsigned child=b.u16(at+2);
                    f.children.push_back(child);f.patches.push_back(at+2);at+=4+(flags&1?4:2)+(flags&8?2:flags&64?4:flags&128?8:0);Need(at<=b.b.size(),9);
                    auto const& nested=visit(child);Need(f.points<=65535-nested.points && f.contours<=65535-nested.contours,9);
                    f.points+=nested.points;f.contours+=nested.contours;f.depth=std::max(f.depth,nested.depth+1);required.insert(child);
                }while(flags&32);
                if(flags&256){unsigned n=b.u16(at);at+=2;Need(n<=b.b.size()-at,9);at+=n;}
                Need(at<=b.b.size(),9);
            }
        }
        active.erase(g);return facts.emplace(g,std::move(f)).first->second;
    };
    std::vector<unsigned> seeds(required.begin(),required.end());for(unsigned g:seeds)visit(g);
    // One source MacRoman code for each selected/component glyph. A new source
    // alias/encoding profile is refused, never selected from the candidate cmap.
    std::map<unsigned,unsigned> codes;for(unsigned g:required)if(g) {
        unsigned matches=0,code=0;for(unsigned c=0;c<256;++c)if(mac[c]==g){++matches;code=c;}Need(matches==1,9);codes[code]=g;
    }
    Need(!codes.empty() && required.size()==codes.size()+1 && required.size()<=256,9);
    std::vector<unsigned> order={0};for(auto const& c:codes)order.push_back(c.second);unsigned count=unsigned(order.size());
    std::map<unsigned,unsigned> remap;for(unsigned i=0;i<count;++i)Need(remap.emplace(order[i],i).second,9);
    std::map<std::string,std::string> expected;
    expected["head"]=head.b;ReviewPut16(expected["head"],50,0);
    expected["hhea"]=hhea.b;ReviewPut16(expected["hhea"],34,count);
    expected["maxp"]=maxp.b;unsigned simpleP=0,simpleC=0,compoundP=0,compoundC=0,elements=0,depth=0;
    std::string glyphBytes,locationBytes,metrics;ReviewAppend16(locationBytes,0);
    for(unsigned g:order){auto const& f=visit(g);std::string b=f.bytes;
        for(size_t i=0;i<f.children.size();++i){auto child=remap.find(f.children[i]);Need(child!=remap.end(),9);ReviewPut16(b,f.patches[i],child->second);}
        glyphBytes+=b;Need(glyphBytes.size()<=131070 && glyphBytes.size()%2==0,9);ReviewAppend16(locationBytes,unsigned(glyphBytes.size()/2));
        metrics+=hmtx.part(4*g,4);
        if(f.depth){compoundP=std::max(compoundP,f.points);compoundC=std::max(compoundC,f.contours);}else{simpleP=std::max(simpleP,f.points);simpleC=std::max(simpleC,f.contours);}
        elements=std::max(elements,unsigned(f.children.size()));depth=std::max(depth,f.depth);
    }
    for(auto pair:std::vector<std::pair<size_t,unsigned>>{{4,count},{6,simpleP},{8,simpleC},{10,compoundP},{12,compoundC},{28,elements},{30,depth}})ReviewPut16(expected["maxp"],pair.first,pair.second);
    expected["glyf"]=std::move(glyphBytes);expected["loca"]=std::move(locationBytes);expected["hmtx"]=std::move(metrics);
    expected["cvt "]=src[7].b;expected["fpgm"]=src[8].b;expected["prep"]=src[9].b;
    std::string p=post.part(0,32);ReviewAppend16(p,count);
    for(unsigned g:order){unsigned name=post.u16(34+2*g);Need(name<258,9);ReviewAppend16(p,name);}while(p.size()%4)p+=char(0);expected["post"]=std::move(p);
    auto const& names=src[10];Need(names.u16(0)==0 && names.u16(2)<=128,9);size_t nameStorage=names.u16(4);unsigned psNames=0;
    for(unsigned i=0;i<names.u16(2);++i){size_t at=6+12*i;if(names.u16(at)==1 && names.u16(at+2)==0 && names.u16(at+4)==0 && names.u16(at+6)==6){++psNames;Need(names.part(nameStorage+names.u16(at+10),names.u16(at+8))=="Helvetica",9);}}
    Need(psNames==1,9);std::string name;for(unsigned n:{0,1,18,1,0,0,6,16,0})ReviewAppend16(name,n);name+="AAAAAA+Helvetica";while(name.size()%4)name+=char(0);expected["name"]=std::move(name);
    std::vector<std::string> records;size_t zSize=8+4*count;
    for(unsigned g:order){size_t at=zapf.u32(8+4*g),end=g+1<sourceCount?zapf.u32(8+4*(g+1)):zapf.u32(4);Need(end>=at,9);
        ReviewFontBytes record(zapf.part(at,end-at));Need(record.part(0,8)==std::string(8,char(255)),9);
        unsigned unicodeCount=record.u16(8);Need(unicodeCount<=32 && record.u16(10+2*unicodeCount)==0,9);size_t used=12+2*unicodeCount;
        Need(record.b.size()==((used+3)&~size_t(3)),9);for(size_t i=used;i<record.b.size();++i)Need(record.b[i]==0,9);
        zSize+=record.b.size();records.push_back(std::move(record.b));
    }
    std::string z;ReviewAppend32(z,0x10000);ReviewAppend32(z,0);unsigned offset=8+4*count;
    for(auto const& record:records){ReviewAppend32(z,offset);offset+=unsigned(record.size());}for(auto const& record:records)z+=record;Need(z.size()==zSize,9);expected["Zapf"]=std::move(z);
    unsigned low=codes.begin()->first,high=codes.rbegin()->first;std::string c;ReviewAppend16(c,0);ReviewAppend16(c,1);ReviewAppend16(c,1);ReviewAppend16(c,0);ReviewAppend32(c,12);
    for(unsigned n:std::vector<unsigned>{6,10+2*(high-low+1),0,low,high-low+1})ReviewAppend16(c,n);
    for(unsigned code=low;code<=high;++code){auto f=codes.find(code);ReviewAppend16(c,f==codes.end()?0:remap.at(f->second));}c+=std::string(2,char(0));expected["cmap"]=std::move(c);
    ReviewFontBytes actual(payload);Need(actual.part(0,12)==std::string("true\0\x0d\0\x80\0\x03\0\x50",12),9);
    std::vector<std::string> tags={"Zapf","cmap","cvt ","fpgm","glyf","head","hhea","hmtx","loca","maxp","name","post","prep"};
    std::map<std::string,std::pair<size_t,size_t>> directory;
    for(size_t i=0;i<tags.size();++i){size_t at=12+16*i;Need(actual.part(at,4)==tags[i] && actual.u32(at+4)==0,9);directory[tags[i]]={actual.u32(at+8),actual.u32(at+12)};}
    size_t cursor=12+16*13;
    for(auto const& tag:std::vector<std::string>{"maxp","head","hhea","prep","cvt ","fpgm","hmtx","cmap","loca","glyf","post","name","Zapf"}) {
        Safe(checkpoint);while(cursor%4){Need(actual.part(cursor,1)==std::string(1,char(0)),9);++cursor;}
        auto const& d=directory.at(tag);auto const& wanted=expected.at(tag);Need(d.first==cursor && d.second==wanted.size() && actual.part(cursor,wanted.size())==wanted,9);cursor+=wanted.size();
    }
    Need(cursor==payload.size(),9);proof.end=cursor;Safe(checkpoint);return proof;
}

bool ReviewPracticalIntent(LDUPdfSDKReviewMetadata *m) {return m && (m.kind==LDUPdfSDKReviewMetadataKindPracticalText || m.kind==LDUPdfSDKReviewMetadataKindTextBox);}
bool ReviewSingleLineIntent(LDUPdfSDKReviewMetadata *m) {
    return m && m.kind==LDUPdfSDKReviewMetadataKindTypedText && m.producerAuthor &&
        ReviewStringEqual(m.fontName,@"Helvetica") && m.fontSize==66 &&
        (ReviewStringEqual(m.text,@"Ada") || ReviewStringEqual(m.text,@"Ada e\u0301"));
}
// New profile source-read gate ONLY: compare a finite literal at the EXISTING
// classic-xref offset. This is not a parser/search/repair or a change to Read,
// ReadChecked, Extents or CopyReview. Exact payload pin + max-table-end witness
// in the measurement closes the owned FontFile2's length and delimiter role.
void ReviewSingleLineFontSource(QPDF& pdf,NSData *candidate,SelectedFontPrograms const& fonts,
                               LDUPdfSDKReviewMetadata *metadata,BOOL (^checkpoint)(void)) {
    Need(ReviewSingleLineIntent(metadata) || ReviewPracticalIntent(metadata),9);Safe(checkpoint);
#if DEBUG
    NSLog(@"T042-single-line-source-read-enter");
#endif
    Need(fonts.bytes.size()==1,9);
    auto const& captured=*fonts.bytes.begin();const bool canary=ReviewStringEqual(metadata.text,@"Ada e\u0301");
    if(ReviewPracticalIntent(metadata)) {
        NSMutableArray<NSNumber *> *pairs=[NSMutableArray array];for(NSUInteger i=0;i<metadata.text.length*8;i+=8){[pairs addObject:metadata.glyphLayout[i+1]];[pairs addObject:metadata.glyphLayout[i]];}
        auto proof=ReviewProveTrustedSubset(captured.second,metadata.trustedTables,pairs,checkpoint);Need(proof.end==captured.second.size(),9);
    } else {
    Need(captured.second.size()==(canary?7284u:6488u),9);
    // No qpdf stream resolution: the actual captured payload remains opaque.
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];CC_SHA256(captured.second.data(),CC_LONG(captured.second.size()),digest);
    auto hex=[](unsigned char const *bytes){static char const alphabet[]="0123456789abcdef";std::string s;
        for(size_t i=0;i<CC_SHA256_DIGEST_LENGTH;++i){s.push_back(alphabet[bytes[i]>>4]);s.push_back(alphabet[bytes[i]&15]);}return s;};
    Need(hex(digest)==(canary?"e4fb53056ebe3bd360b121785c477b186fc23b497c07b0adb3660d746b04e74e":"d732c70c6f2022facf2fd2bf02478f136566a4349bbbeb5dfb78899d2ddd99a7"),9);
    }
    auto xref=pdf.getXRefTable();auto found=xref.find(captured.first);Need(found!=xref.end() && found->second.getType()==1,9);
    const auto offset=found->second.getOffset();Need(offset>0 && size_t(offset)<candidate.length,9);
    const std::string header=std::to_string(captured.first.getObj())+" "+std::to_string(captured.first.getGen())+
        " obj\n<< /Length1 "+std::to_string(captured.second.size())+" >> \nstream\n";
    const std::string suffix="\nendstream\nendobj\n";
    auto raw=static_cast<char const *>(candidate.bytes);size_t at=size_t(offset);
    Need(header.size()+captured.second.size()+suffix.size()<=candidate.length-at,9);
    Need(std::memcmp(raw+at,header.data(),header.size())==0,9);at+=header.size();
    Need(std::memcmp(raw+at,captured.second.data(),captured.second.size())==0,9);at+=captured.second.size();
    Need(std::memcmp(raw+at,suffix.data(),suffix.size())==0,9);at+=suffix.size();
    size_t following=candidate.length;QPDFObjGen nextID(0,0);
    for(auto const& e:xref)if(e.second.getType()==1 && e.second.getOffset()>offset && size_t(e.second.getOffset())<following) {
        following=size_t(e.second.getOffset());nextID=e.first;
    }
    Need(at==following && following<candidate.length,9);
    const auto nextHeader=std::to_string(nextID.getObj())+" "+std::to_string(nextID.getGen())+" obj\n";
    Need(nextHeader.size()<=candidate.length-following && std::memcmp(raw+following,nextHeader.data(),nextHeader.size())==0,9);
#if DEBUG
    NSLog(@"T042-single-line-source-read-passed");
#endif
    Safe(checkpoint);
}
std::string ReviewTypedRealToken(double value) {
    Need(std::isfinite(value),9);uint64_t bits;std::memcpy(&bits,&value,8);std::string t(1,char(0x23));for(int i=7;i>=0;--i)t+=char(bits>>(8*i));return t;
}
std::string ReviewCountToken(unsigned kind,size_t count) {
    Need(count<=65535,9);std::string s;
    if(count<15)s+=char(kind|count);
    else {s+=char(kind|15);if(count<=255){s+=char(0x10);s+=char(count);}else{s+=char(0x11);s+=char(count>>8);s+=char(count);}}
    return s;
}
std::string ReviewStringToken(NSString *s) {
    bool sevenBit=true;for(NSUInteger i=0;i<s.length;++i)if([s characterAtIndex:i]>127){sevenBit=false;break;}
    NSData *ascii=sevenBit?[s dataUsingEncoding:NSASCIIStringEncoding allowLossyConversion:NO]:nil;
    if(ascii){auto t=ReviewCountToken(0x50,ascii.length);t.append(static_cast<char const *>(ascii.bytes),ascii.length);return t;}
    NSData *utf16=[s dataUsingEncoding:NSUTF16BigEndianStringEncoding allowLossyConversion:NO];Need(utf16,9);
    auto t=ReviewCountToken(0x60,s.length);t.append(static_cast<char const *>(utf16.bytes),utf16.length);return t;
}
std::string ReviewDataToken(std::string const& value) {auto t=ReviewCountToken(0x40,value.size());t+=value;return t;}
std::string ReviewTypedRTF(NSString *text,double size) {
    Need(size>0 && size<=72 && size==std::floor(size),9);
    NSData *data=[text dataUsingEncoding:NSWindowsCP1252StringEncoding allowLossyConversion:NO];Need(data,9);
    std::string s="{\\rtf1\\ansi\\ansicpg1252\\cocoartf2908\n\\cocoatextscaling0\\cocoaplatform0{\\fonttbl\\f0\\fswiss\\fcharset0 Helvetica;}\n{\\colortbl;\\red255\\green255\\blue255;}\n{\\*\\expandedcolortbl;;}\n\\pard\\pardirnatural\\partightenfactor0\n\n";s+="\\f0\\fs"+std::to_string(unsigned(size*2))+" \\cf0 ";
    auto bytes=static_cast<uint8_t const *>(data.bytes);static char const hex[]="0123456789abcdef";
    for(NSUInteger i=0;i<data.length;++i){unsigned b=bytes[i];Need(b>=32 && b!=127,9);
        if(b>=128){s+="\\'";s+=hex[b>>4];s+=hex[b&15];}else {if(b=='\\' || b=='{' || b=='}')s+='\\';s+=char(b);}}
    s+='}';return s;
}
// A value collision does not establish NSString object sharing. Independently
// allocated long strings remain distinct producer roles (including author vs
// attributed text). Ask the public immutable string constructor whether this
// exact UTF16 value has canonical object identity. Both objects stay alive;
// there is no pointer-tag/class inspection, archive decode or candidate input.
// The complete physical recipe below must still match, including unused UIDs.
bool ReviewCanonicalStringPrimitive(std::string const& token) {
    Need(!token.empty(),9);unsigned kind=uint8_t(token[0])>>4;Need(kind==5 || kind==6,9);
    size_t count=uint8_t(token[0])&15,header=1;
    if(count==15){Need(token.size()>=3 && (uint8_t(token[1])==0x10 || uint8_t(token[1])==0x11),9);
        size_t width=uint8_t(token[1])==0x10?1:2;Need(token.size()>=2+width,9);count=0;
        for(size_t i=0;i<width;++i)count=(count<<8)|uint8_t(token[2+i]);header=2+width;}
    Need(count<=4096 && token.size()==header+count*(kind==6?2:1),9);
    std::vector<unichar> units;units.reserve(count);
    for(size_t i=0;i<count;++i){unsigned u=kind==6?(uint8_t(token[header+2*i])<<8)|uint8_t(token[header+2*i+1]):uint8_t(token[header+i]);
        Need(kind==6 || u<128,9);units.push_back(unichar(u));}
    NSString *first=[[NSString alloc] initWithCharacters:units.data() length:count];
    NSString *second=[[NSString alloc] initWithCharacters:units.data() length:count];
    Need(first && second && first.length==count && second.length==count,9);
    for(size_t i=0;i<count;++i)Need([first characterAtIndex:i]==units[i] && [second characterAtIndex:i]==units[i],9);
    return first==second;
}
// Constructs the complete expected physical graph from the 36-role producer
// schema. Candidate classes, counts, scalar aliases and unused slots choose
// nothing. Only canonical immutable string identity and real geometry values
// share semantic roles. Distinct heap strings and separately created RTF data
// retain their own roles. Physical canonical primitives share, with measured
// fresh class occurrences and exact unused bool/UID allocation order retained.
std::pair<std::vector<std::string>,size_t> ReviewNormalizeTokens(std::vector<std::string> input,std::set<size_t> const& fresh,
                                                             std::set<size_t> const& valueStrings) {
    auto type=[](std::string const& t){Need(!t.empty(),9);return uint8_t(t[0])>>4;};
    auto count=[](std::string const& t)->std::pair<size_t,size_t>{unsigned n=uint8_t(t[0])&15;if(n<15)return {n,1};
        Need(t.size()>=3 && (uint8_t(t[1])==0x10 || uint8_t(t[1])==0x11),9);size_t width=uint8_t(t[1])==0x10?1:2,n2=0;
        Need(t.size()>=2+width,9);for(size_t j=0;j<width;++j)n2=(n2<<8)|uint8_t(t[2+j]);return {n2,2+width};};
    auto originalObjects=count(input[10]);Need(originalObjects.first>0 && originalObjects.first<=36,9);
    // The owned schema distinguishes CF keys/class/sentinel strings from
    // object value strings (UUID, public author, text, public font name).
    // Equal UTF16 alone cannot cross that provenance boundary: e.g. Width
    // as an NS.keys geometry field is distinct from attributed text Width.
    // Within value roles, the independently constructed canonical identity
    // rule still models text/font-name sharing. No candidate selects a role.
    auto key=[&](size_t node,std::string const& token){unsigned k=type(token);
        return std::make_pair(unsigned((k==5 || k==6) && valueStrings.count(node)),token);};
    for(size_t node:valueStrings)Need(node<input.size() && (type(input[node])==5 || type(input[node])==6),9);
    std::vector<unsigned> semMap(originalObjects.first),semNodes;std::map<std::pair<unsigned,std::string>,unsigned> semanticValues;
    for(unsigned i=0;i<originalObjects.first;++i){unsigned node=uint8_t(input[10][originalObjects.second+i]);Need(node<input.size(),9);unsigned k=type(input[node]);
        bool primitive=k==2 || ((k==5 || k==6) && ReviewCanonicalStringPrimitive(input[node]));
        auto identity=key(node,input[node]);auto f=semanticValues.find(identity);if(primitive && f!=semanticValues.end()){semMap[i]=f->second;continue;}
        semMap[i]=unsigned(semNodes.size());semNodes.push_back(node);if(primitive)semanticValues[identity]=semMap[i];
    }
    input[10]=ReviewCountToken(0xa0,semNodes.size());for(unsigned n:semNodes)input[10]+=char(n);
    for(auto& t:input)if(type(t)==8){Need(t.size()==2 && uint8_t(t[1])<semMap.size(),9);t[1]=char(semMap[uint8_t(t[1])]);}
    std::vector<std::string> output;std::vector<size_t> map(input.size());std::map<std::pair<unsigned,std::string>,size_t> primitives;
    for(size_t i=0;i<input.size();++i){unsigned k=type(input[i]);bool scalar=k==0 || k==1 || k==2 || k==8 ||
            ((k==5 || k==6) && ReviewCanonicalStringPrimitive(input[i]));
        auto identity=key(i,input[i]);auto found=primitives.find(identity);bool duplicate=scalar && !fresh.count(i) && found!=primitives.end();
        if(duplicate)map[i]=found->second;else {map[i]=output.size();if(scalar && !fresh.count(i))primitives[identity]=map[i];}
        // bplist's bool/UID writer allocates the observed unused primitive on
        // every duplicate encode; canonical strings/reals use the earlier
        // object. Independently constructed RTF NSData roles never coalesce.
        if(!duplicate || k==0 || k==8)output.push_back(input[i]);
        Need(output.size()<256,9);
    }
    // Actual output slots, including orphan duplicates, keep discovery order.
    size_t out=0;
    for(size_t i=0;i<input.size();++i){unsigned k=type(input[i]);if(map[i]!=out && k!=0 && k!=8)continue;
        std::string t=input[i];if(k==0xa || k==0xd){auto c=count(t);size_t refs=c.first*(k==0xd?2:1);Need(t.size()==c.second+refs,9);
            for(size_t j=0;j<refs;++j){unsigned old=uint8_t(t[c.second+j]);Need(old<map.size() && map[old]<256,9);t[c.second+j]=char(map[old]);}}
        Need(out<output.size(),9);output[out++]=std::move(t);
    }
    Need(out==output.size(),9);std::set<size_t> reachable;
    std::function<void(size_t)> walk=[&](size_t at){Need(at<output.size(),9);if(!reachable.insert(at).second)return;unsigned k=type(output[at]);
        if(k==0xa || k==0xd){auto c=count(output[at]);for(size_t j=0;j<c.first*(k==0xd?2:1);++j)walk(uint8_t(output[at][c.second+j]));}};
    walk(0);size_t unused=0;for(size_t i=0;i<output.size();++i)if(!reachable.count(i)){unsigned k=type(output[i]);Need(k==0 || k==8,9);++unused;}
    return {std::move(output),unused};
}

std::pair<std::vector<std::string>,size_t> ReviewPracticalTokens(std::vector<std::string> input,LDUPdfSDKReviewMetadata *m) {
    Need(input.size()==186 && ReviewPracticalIntent(m),9);
    auto type=[](std::string const& t){Need(!t.empty(),9);return uint8_t(t[0])>>4;};
    std::set<size_t> fresh;std::set<std::string> priorStrings;
    for(size_t i=0;i<input.size();++i)if(type(input[i])==5 || type(input[i])==6)if(!priorStrings.insert(input[i]).second)fresh.insert(i);
    input[85]=ReviewTypedRealToken(m.textBounds[2].doubleValue);
    input[86]=ReviewTypedRealToken(m.textBounds[3].doubleValue);
    input[87]=ReviewTypedRealToken(m.textBounds[1].doubleValue);
    input[88]=ReviewTypedRealToken(m.textBounds[0].doubleValue);
    input[145]=ReviewTypedRealToken(m.fontSize);input[110]=ReviewStringToken(m.text);
    input[98]=ReviewDataToken(ReviewTypedRTF(m.text,m.fontSize));input[160]=ReviewDataToken(ReviewTypedRTF(@"a",m.fontSize));
    return ReviewNormalizeTokens(std::move(input),fresh,{65,66,110,149});
}

void ReviewMeasuredSingleLine36(H annotation,ReviewArchive& reader,NSArray *objects,
                              LDUPdfSDKReviewMetadata *metadata,BOOL (^checkpoint)(void)) {
    const bool practical=ReviewPracticalIntent(metadata);
    Need((practical && objects.count>=4 && objects.count<=36) || (ReviewSingleLineIntent(metadata) && objects.count==36),9);
    NSString *uuid=objects[2],*author=objects[3];
    Need([uuid isKindOfClass:NSString.class] && uuid.length==36 && [author isKindOfClass:NSString.class],9);
    NSUUID *privateID=[[NSUUID alloc] initWithUUIDString:uuid];
    auto rawKeys=[](H d){Need(d.isDictionary(),9);std::set<std::string> keys;
        for(auto const& entry:d.getDictAsMap())keys.insert(entry.first);return keys;};
    const std::set<std::string> standard={"/NM","/BS","/Q","/Contents","/DA","/Rect","/T","/Subtype","/F"};
    auto expected=standard;expected.insert("/AP");expected.insert("/AAPL:AKExtras");
    Need(rawKeys(annotation)==expected,9); // Type/P/C/CA/DR/unknown/null absent
    for(auto const& key:standard)Need(!annotation.getKey(key).isIndirect(),9);
    H nm=annotation.getKey("/NM"),t=annotation.getKey("/T");Need(nm.isString() && t.isString(),9);
    H ap=annotation.getKey("/AP");Need(!ap.isIndirect() && rawKeys(ap)==std::set<std::string>{"/N"} && ap.getKey("/N").isIndirect(),9);
    auto name=nm.getStringValue();NSString *publicName=[[NSString alloc] initWithBytes:name.data() length:name.size() encoding:NSASCIIStringEncoding];
    NSUUID *publicID=[[NSUUID alloc] initWithUUIDString:publicName];
    Need(privateID && publicID && ReviewStringEqual(uuid,privateID.UUIDString) &&
         ReviewStringEqual(publicName,publicID.UUIDString) && ![privateID isEqual:publicID],9);
    NSData *authorBytes=[metadata.producerAuthor dataUsingEncoding:NSASCIIStringEncoding allowLossyConversion:NO];
    Need(authorBytes && authorBytes.length>0 && authorBytes.length<=128 && ReviewStringEqual(author,metadata.producerAuthor) &&
         t.getStringValue()==std::string(static_cast<char const *>(authorBytes.bytes),authorBytes.length),9);
    for(unsigned char ch:t.getStringValue())Need(ch>=32 && ch<=126,9);
    const bool canary=ReviewStringEqual(metadata.text,@"Ada e\u0301");
    std::string contents=canary?std::string("\xfe\xff\x00\x41\x00\x64\x00\x61\x00\x20\x00\x65\x03\x01",14):"Ada";
    if(practical) {NSData *a=[metadata.text dataUsingEncoding:NSASCIIStringEncoding allowLossyConversion:NO];
        if(a)contents.assign(static_cast<char const *>(a.bytes),a.length);
        else {NSData *u=[metadata.text dataUsingEncoding:NSUTF16BigEndianStringEncoding allowLossyConversion:NO];Need(u,9);contents.assign("\xfe\xff",2);contents.append(static_cast<char const *>(u.bytes),u.length);}}

    Need(annotation.getKey("/Contents").isString() && annotation.getKey("/Contents").getStringValue()==contents &&
         annotation.getKey("/Subtype").isNameAndEquals("/FreeText"),9);
    auto integer=[](H v,int n){Need(!v.isIndirect() && v.isInteger() && v.getIntValue()==n,9);};
    integer(annotation.getKey("/Q"),0);integer(annotation.getKey("/F"),4);
    H border=annotation.getKey("/BS");Need(rawKeys(border)==std::set<std::string>{"/W"},9);integer(border.getKey("/W"),0);
    H rect=annotation.getKey("/Rect");Need(rect.isArray() && rect.getArrayNItems()==4,9);
    const int coordinates[4]={40,150,240,220};
    if(practical) {double x=metadata.textBounds[0].doubleValue,y=metadata.textBounds[1].doubleValue,w=metadata.textBounds[2].doubleValue,h=metadata.textBounds[3].doubleValue;
        double values[4]={x,y,x+w,y+h};for(int i=0;i<4;++i){H n=rect.getArrayItem(i);Need(!n.isIndirect() && n.isNumber() && n.unparseResolved()==H::newReal(values[i],17).unparseResolved(),9);}}
    else for(int i=0;i<4;++i)integer(rect.getArrayItem(i),coordinates[i]);
    H da=annotation.getKey("/DA");
    if(practical) {const auto size=std::to_string(unsigned(metadata.fontSize));Need(da.isNameAndEquals("/Helvetica#20"+size+"#20Tf#200#20g") || (da.isString() && da.getStringValue()=="/Helvetica "+size+" Tf 0 g"),9);}
    else Need(da.isNameAndEquals("/Helvetica#2066#20Tf#200#20g") || (da.isString() && da.getStringValue()=="/Helvetica 66 Tf 0 g"),9);
    H extras=annotation.getKey("/AAPL:AKExtras"),duplicate=extras.getKey("/AAPL:AKPDFAnnotationDictionary");
    Need(!extras.isIndirect() && rawKeys(extras)==std::set<std::string>{"/AAPL:AKPDFAnnotationDictionary","/AAPL:AKAnnotationObject"} &&
         !duplicate.isIndirect() && rawKeys(duplicate)==standard,9);
    Exact duplicateProof(checkpoint);duplicateProof.opaqueSelectedFonts=true;
    for(auto const& key:standard)duplicateProof.compare(duplicate.getKey(key),annotation.getKey(key));
    auto R=[](auto const& bytes){return ReviewProfileToken(bytes);};
    // 186 physical =168 reachable +18 EXACT unused primitives; 36/36 semantic.
    // Static tokens from measured JSON 819ad978..., never runtime file data.
    std::vector<std::string> tokens={
        /*0*/ R("\xd4\x01\x02\x03\x04\x05\x06\x07\x0a"),
        /*1*/ R("\x58\x24\x76\x65\x72\x73\x69\x6f\x6e"),
        /*2*/ R("\x59\x24\x61\x72\x63\x68\x69\x76\x65\x72"),
        /*3*/ R("\x54\x24\x74\x6f\x70"),
        /*4*/ R("\x58\x24\x6f\x62\x6a\x65\x63\x74\x73"),
        /*5*/ R("\x12\x00\x01\x86\xa0"),
        /*6*/ R("\x5f\x10\x0f\x4e\x53\x4b\x65\x79\x65\x64\x41\x72\x63\x68\x69\x76\x65\x72"),
        /*7*/ R("\xd1\x08\x09"),
        /*8*/ R("\x54\x72\x6f\x6f\x74"),
        /*9*/ R("\x80\x01"),
        /*10*/ R("\xaf\x10\x24\x0b\x0c\x41\x42\x43\x51\x52\x53\x54\x55\x56\x57\x58\x59\x60\x64\x68\x6e\x6f\x79\x7a\x7b\x7c\x82\x85\x8a\x8d\x95\x96\x99\x9b\x9f\xa2\xac\xaf\xb2"),
        /*11*/ R("\x55\x24\x6e\x75\x6c\x6c"),
        /*12*/ R("\xdf\x10\x1c\x0d\x0e\x0f\x10\x11\x12\x13\x14\x15\x16\x17\x18\x19\x1a\x1b\x1c\x1d\x1e\x1f\x20\x21\x22\x23\x24\x25\x26\x27\x28\x29\x2a\x2b\x2a\x2d\x2e\x2f\x2e\x30\x2a\x32\x2e\x2d\x2a\x34\x2f\x36\x2f\x2d\x38\x2a\x29\x2a\x2f\x3d\x3e\x3f\x40"),
        /*13*/ R("\x5f\x10\x18\x73\x68\x6f\x75\x6c\x64\x55\x73\x65\x50\x6c\x61\x63\x65\x68\x6f\x6c\x64\x65\x72\x54\x65\x78\x74"),
        /*14*/ R("\x5f\x10\x11\x74\x65\x78\x74\x49\x73\x46\x69\x78\x65\x64\x48\x65\x69\x67\x68\x74"),
        /*15*/ R("\x5f\x10\x13\x74\x79\x70\x69\x6e\x67\x41\x74\x74\x72\x69\x62\x75\x74\x65\x73\x52\x54\x46"),
        /*16*/ R("\x5f\x10\x10\x74\x65\x78\x74\x49\x73\x46\x69\x78\x65\x64\x57\x69\x64\x74\x68"),
        /*17*/ R("\x5f\x10\x17\x6f\x72\x69\x67\x69\x6e\x61\x6c\x45\x78\x69\x66\x4f\x72\x69\x65\x6e\x74\x61\x74\x69\x6f\x6e"),
        /*18*/ R("\x5f\x10\x1c\x6f\x72\x69\x67\x69\x6e\x61\x6c\x4d\x6f\x64\x65\x6c\x42\x61\x73\x65\x53\x63\x61\x6c\x65\x46\x61\x63\x74\x6f\x72"),
        /*19*/ R("\x5f\x10\x12\x66\x6f\x72\x65\x67\x72\x6f\x75\x6e\x64\x43\x6f\x6c\x6f\x72\x53\x44\x52"),
        /*20*/ R("\x5d\x72\x6f\x74\x61\x74\x69\x6f\x6e\x41\x6e\x67\x6c\x65"),
        /*21*/ R("\x56\x61\x6b\x56\x65\x72\x73"),
        /*22*/ R("\x5f\x10\x10\x41\x4b\x49\x73\x46\x6f\x72\x6d\x46\x69\x65\x6c\x64\x4b\x65\x79"),
        /*23*/ R("\x56\x24\x63\x6c\x61\x73\x73"),
        /*24*/ R("\x5b\x73\x74\x72\x6f\x6b\x65\x57\x69\x64\x74\x68"),
        /*25*/ R("\x5a\x62\x72\x75\x73\x68\x53\x74\x79\x6c\x65"),
        /*26*/ R("\x5d\x74\x65\x78\x74\x49\x73\x43\x6c\x69\x70\x70\x65\x64"),
        /*27*/ R("\x56\x61\x6b\x50\x6c\x61\x74"),
        /*28*/ R("\x5f\x10\x0f\x66\x69\x6c\x6c\x43\x6f\x6c\x6f\x72\x53\x74\x72\x69\x6e\x67"),
        /*29*/ R("\x59\x72\x65\x63\x74\x61\x6e\x67\x6c\x65"),
        /*30*/ R("\x5f\x10\x11\x73\x74\x72\x6f\x6b\x65\x43\x6f\x6c\x6f\x72\x53\x74\x72\x69\x6e\x67"),
        /*31*/ R("\x5f\x10\x0f\x66\x6f\x72\x6d\x43\x6f\x6e\x74\x65\x6e\x74\x54\x79\x70\x65"),
        /*32*/ R("\x54\x55\x55\x49\x44"),
        /*33*/ R("\x59\x68\x61\x73\x53\x68\x61\x64\x6f\x77"),
        /*34*/ R("\x5f\x10\x1e\x65\x64\x69\x74\x73\x44\x69\x73\x61\x62\x6c\x65\x41\x70\x70\x65\x61\x72\x61\x6e\x63\x65\x4f\x76\x65\x72\x72\x69\x64\x65"),
        /*35*/ R("\x56\x64\x61\x73\x68\x65\x64"),
        /*36*/ R("\x5f\x10\x15\x63\x75\x73\x74\x6f\x6d\x50\x6c\x61\x63\x65\x68\x6f\x6c\x64\x65\x72\x54\x65\x78\x74"),
        /*37*/ R("\x5f\x10\x10\x61\x74\x74\x72\x69\x62\x75\x74\x65\x64\x53\x74\x72\x69\x6e\x67"),
        /*38*/ R("\x5f\x10\x10\x74\x79\x70\x69\x6e\x67\x41\x74\x74\x72\x69\x62\x75\x74\x65\x73"),
        /*39*/ R("\x56\x61\x75\x74\x68\x6f\x72"),
        /*40*/ R("\x5f\x10\x11\x61\x6e\x6e\x6f\x74\x61\x74\x69\x6f\x6e\x54\x65\x78\x74\x52\x54\x46"),
        /*41*/ R("\x09"),
        /*42*/ R("\x08"),
        /*43*/ R("\x80\x1f"),
        /*44*/ R("\x08"),
        /*45*/ R("\x10\x00"),
        /*46*/ R("\x23\x00\x00\x00\x00\x00\x00\x00\x00"),
        /*47*/ R("\x80\x00"),
        /*48*/ R("\x10\x02"),
        /*49*/ R("\x08"),
        /*50*/ R("\x80\x23"),
        /*51*/ R("\x08"),
        /*52*/ R("\x10\x01"),
        /*53*/ R("\x80\x00"),
        /*54*/ R("\x80\x04"),
        /*55*/ R("\x80\x00"),
        /*56*/ R("\x80\x02"),
        /*57*/ R("\x08"),
        /*58*/ R("\x09"),
        /*59*/ R("\x08"),
        /*60*/ R("\x80\x00"),
        /*61*/ R("\x80\x10"),
        /*62*/ R("\x80\x20"),
        /*63*/ R("\x80\x03"),
        /*64*/ R("\x80\x0e"),
        /*65*/ ReviewProfileASCII(uuid),
        /*66*/ ReviewProfileASCII(author),
        /*67*/ R("\xd3\x44\x45\x17\x46\x4b\x50"),
        /*68*/ R("\x57\x4e\x53\x2e\x6b\x65\x79\x73"),
        /*69*/ R("\x5a\x4e\x53\x2e\x6f\x62\x6a\x65\x63\x74\x73"),
        /*70*/ R("\xa4\x47\x48\x49\x4a"),
        /*71*/ R("\x80\x05"),
        /*72*/ R("\x80\x06"),
        /*73*/ R("\x80\x07"),
        /*74*/ R("\x80\x08"),
        /*75*/ R("\xa4\x4c\x4d\x4e\x4f"),
        /*76*/ R("\x80\x09"),
        /*77*/ R("\x80\x0a"),
        /*78*/ R("\x80\x0b"),
        /*79*/ R("\x80\x0c"),
        /*80*/ R("\x80\x0d"),
        /*81*/ R("\x55\x57\x69\x64\x74\x68"),
        /*82*/ R("\x56\x48\x65\x69\x67\x68\x74"),
        /*83*/ R("\x51\x59"),
        /*84*/ R("\x51\x58"),
        /*85*/ R("\x23\x40\x69\x00\x00\x00\x00\x00\x00"),
        /*86*/ R("\x23\x40\x51\x80\x00\x00\x00\x00\x00"),
        /*87*/ R("\x23\x40\x62\xc0\x00\x00\x00\x00\x00"),
        /*88*/ R("\x23\x40\x44\x00\x00\x00\x00\x00\x00"),
        /*89*/ R("\xd2\x5a\x5b\x5c\x5d"),
        /*90*/ R("\x5a\x24\x63\x6c\x61\x73\x73\x6e\x61\x6d\x65"),
        /*91*/ R("\x58\x24\x63\x6c\x61\x73\x73\x65\x73"),
        /*92*/ R("\x5f\x10\x13\x4e\x53\x4d\x75\x74\x61\x62\x6c\x65\x44\x69\x63\x74\x69\x6f\x6e\x61\x72\x79"),
        /*93*/ R("\xa3\x5c\x5e\x5f"),
        /*94*/ R("\x5c\x4e\x53\x44\x69\x63\x74\x69\x6f\x6e\x61\x72\x79"),
        /*95*/ R("\x58\x4e\x53\x4f\x62\x6a\x65\x63\x74"),
        /*96*/ R("\xd2\x61\x17\x62\x63"),
        /*97*/ R("\x57\x4e\x53\x2e\x64\x61\x74\x61"),
        /*98*/ canary?R("\x4f\x10\xed\x7b\x5c\x72\x74\x66\x31\x5c\x61\x6e\x73\x69\x5c\x61\x6e\x73\x69\x63\x70\x67\x31\x32\x35\x32\x5c\x63\x6f\x63\x6f\x61\x72\x74\x66\x32\x39\x30\x38\x0a\x5c\x63\x6f\x63\x6f\x61\x74\x65\x78\x74\x73\x63\x61\x6c\x69\x6e\x67\x30\x5c\x63\x6f\x63\x6f\x61\x70\x6c\x61\x74\x66\x6f\x72\x6d\x30\x7b\x5c\x66\x6f\x6e\x74\x74\x62\x6c\x5c\x66\x30\x5c\x66\x73\x77\x69\x73\x73\x5c\x66\x63\x68\x61\x72\x73\x65\x74\x30\x20\x48\x65\x6c\x76\x65\x74\x69\x63\x61\x3b\x7d\x0a\x7b\x5c\x63\x6f\x6c\x6f\x72\x74\x62\x6c\x3b\x5c\x72\x65\x64\x32\x35\x35\x5c\x67\x72\x65\x65\x6e\x32\x35\x35\x5c\x62\x6c\x75\x65\x32\x35\x35\x3b\x7d\x0a\x7b\x5c\x2a\x5c\x65\x78\x70\x61\x6e\x64\x65\x64\x63\x6f\x6c\x6f\x72\x74\x62\x6c\x3b\x3b\x7d\x0a\x5c\x70\x61\x72\x64\x5c\x70\x61\x72\x64\x69\x72\x6e\x61\x74\x75\x72\x61\x6c\x5c\x70\x61\x72\x74\x69\x67\x68\x74\x65\x6e\x66\x61\x63\x74\x6f\x72\x30\x0a\x0a\x5c\x66\x30\x5c\x66\x73\x31\x33\x32\x20\x5c\x63\x66\x30\x20\x41\x64\x61\x20\x5c\x27\x65\x39\x7d"):R("\x4f\x10\xe8\x7b\x5c\x72\x74\x66\x31\x5c\x61\x6e\x73\x69\x5c\x61\x6e\x73\x69\x63\x70\x67\x31\x32\x35\x32\x5c\x63\x6f\x63\x6f\x61\x72\x74\x66\x32\x39\x30\x38\x0a\x5c\x63\x6f\x63\x6f\x61\x74\x65\x78\x74\x73\x63\x61\x6c\x69\x6e\x67\x30\x5c\x63\x6f\x63\x6f\x61\x70\x6c\x61\x74\x66\x6f\x72\x6d\x30\x7b\x5c\x66\x6f\x6e\x74\x74\x62\x6c\x5c\x66\x30\x5c\x66\x73\x77\x69\x73\x73\x5c\x66\x63\x68\x61\x72\x73\x65\x74\x30\x20\x48\x65\x6c\x76\x65\x74\x69\x63\x61\x3b\x7d\x0a\x7b\x5c\x63\x6f\x6c\x6f\x72\x74\x62\x6c\x3b\x5c\x72\x65\x64\x32\x35\x35\x5c\x67\x72\x65\x65\x6e\x32\x35\x35\x5c\x62\x6c\x75\x65\x32\x35\x35\x3b\x7d\x0a\x7b\x5c\x2a\x5c\x65\x78\x70\x61\x6e\x64\x65\x64\x63\x6f\x6c\x6f\x72\x74\x62\x6c\x3b\x3b\x7d\x0a\x5c\x70\x61\x72\x64\x5c\x70\x61\x72\x64\x69\x72\x6e\x61\x74\x75\x72\x61\x6c\x5c\x70\x61\x72\x74\x69\x67\x68\x74\x65\x6e\x66\x61\x63\x74\x6f\x72\x30\x0a\x0a\x5c\x66\x30\x5c\x66\x73\x31\x33\x32\x20\x5c\x63\x66\x30\x20\x41\x64\x61\x7d"),
        /*99*/ R("\x80\x0f"),
        /*100*/ R("\xd2\x5a\x5b\x65\x66"),
        /*101*/ R("\x5d\x4e\x53\x4d\x75\x74\x61\x62\x6c\x65\x44\x61\x74\x61"),
        /*102*/ R("\xa3\x65\x67\x5f"),
        /*103*/ R("\x56\x4e\x53\x44\x61\x74\x61"),
        /*104*/ R("\xd3\x69\x17\x6a\x6b\x6c\x6d"),
        /*105*/ R("\x58\x4e\x53\x53\x74\x72\x69\x6e\x67"),
        /*106*/ R("\x5c\x4e\x53\x41\x74\x74\x72\x69\x62\x75\x74\x65\x73"),
        /*107*/ R("\x80\x11"),
        /*108*/ R("\x80\x1e"),
        /*109*/ R("\x80\x12"),
        /*110*/ canary?R("\x66\x00\x41\x00\x64\x00\x61\x00\x20\x00\x65\x03\x01"):R("\x53\x41\x64\x61"),
        /*111*/ R("\xd3\x44\x45\x17\x70\x74\x78"),
        /*112*/ R("\xa3\x71\x72\x73"),
        /*113*/ R("\x80\x13"),
        /*114*/ R("\x80\x14"),
        /*115*/ R("\x80\x15"),
        /*116*/ R("\xa3\x75\x76\x77"),
        /*117*/ R("\x80\x16"),
        /*118*/ R("\x80\x18"),
        /*119*/ R("\x80\x1a"),
        /*120*/ R("\x80\x1d"),
        /*121*/ R("\x57\x4e\x53\x43\x6f\x6c\x6f\x72"),
        /*122*/ R("\x5f\x10\x10\x4e\x53\x50\x61\x72\x61\x67\x72\x61\x70\x68\x53\x74\x79\x6c\x65"),
        /*123*/ R("\x56\x4e\x53\x46\x6f\x6e\x74"),
        /*124*/ R("\xd3\x7d\x7e\x17\x7f\x80\x81"),
        /*125*/ R("\x57\x4e\x53\x57\x68\x69\x74\x65"),
        /*126*/ R("\x5c\x4e\x53\x43\x6f\x6c\x6f\x72\x53\x70\x61\x63\x65"),
        /*127*/ R("\x42\x30\x00"),
        /*128*/ R("\x10\x03"),
        /*129*/ R("\x80\x17"),
        /*130*/ R("\xd2\x5a\x5b\x83\x84"),
        /*131*/ R("\x57\x4e\x53\x43\x6f\x6c\x6f\x72"),
        /*132*/ R("\xa2\x83\x5f"),
        /*133*/ R("\xd3\x86\x17\x87\x34\x88\x2f"),
        /*134*/ R("\x5f\x10\x1f\x4e\x53\x41\x6c\x6c\x6f\x77\x73\x54\x69\x67\x68\x74\x65\x6e\x69\x6e\x67\x46\x6f\x72\x54\x72\x75\x6e\x63\x61\x74\x69\x6f\x6e"),
        /*135*/ R("\x5a\x4e\x53\x54\x61\x62\x53\x74\x6f\x70\x73"),
        /*136*/ R("\x80\x19"),
        /*137*/ R("\x80\x00"),
        /*138*/ R("\xd2\x5a\x5b\x8b\x8c"),
        /*139*/ R("\x5f\x10\x10\x4e\x53\x50\x61\x72\x61\x67\x72\x61\x70\x68\x53\x74\x79\x6c\x65"),
        /*140*/ R("\xa2\x8b\x5f"),
        /*141*/ R("\xd4\x8e\x8f\x90\x17\x91\x92\x93\x94"),
        /*142*/ R("\x56\x4e\x53\x53\x69\x7a\x65"),
        /*143*/ R("\x58\x4e\x53\x66\x46\x6c\x61\x67\x73"),
        /*144*/ R("\x56\x4e\x53\x4e\x61\x6d\x65"),
        /*145*/ R("\x23\x40\x50\x80\x00\x00\x00\x00\x00"),
        /*146*/ R("\x10\x10"),
        /*147*/ R("\x80\x1b"),
        /*148*/ R("\x80\x1c"),
        /*149*/ R("\x59\x48\x65\x6c\x76\x65\x74\x69\x63\x61"),
        /*150*/ R("\xd2\x5a\x5b\x97\x98"),
        /*151*/ R("\x56\x4e\x53\x46\x6f\x6e\x74"),
        /*152*/ R("\xa2\x97\x5f"),
        /*153*/ R("\xd2\x5a\x5b\x5e\x9a"),
        /*154*/ R("\xa2\x5e\x5f"),
        /*155*/ R("\xd2\x5a\x5b\x9c\x9d"),
        /*156*/ R("\x5f\x10\x12\x4e\x53\x41\x74\x74\x72\x69\x62\x75\x74\x65\x64\x53\x74\x72\x69\x6e\x67"),
        /*157*/ R("\xa2\x9e\x5f"),
        /*158*/ R("\x5f\x10\x12\x4e\x53\x41\x74\x74\x72\x69\x62\x75\x74\x65\x64\x53\x74\x72\x69\x6e\x67"),
        /*159*/ R("\xd2\x61\x17\xa0\x63"),
        /*160*/ R("\x4f\x10\xe6\x7b\x5c\x72\x74\x66\x31\x5c\x61\x6e\x73\x69\x5c\x61\x6e\x73\x69\x63\x70\x67\x31\x32\x35\x32\x5c\x63\x6f\x63\x6f\x61\x72\x74\x66\x32\x39\x30\x38\x0a\x5c\x63\x6f\x63\x6f\x61\x74\x65\x78\x74\x73\x63\x61\x6c\x69\x6e\x67\x30\x5c\x63\x6f\x63\x6f\x61\x70\x6c\x61\x74\x66\x6f\x72\x6d\x30\x7b\x5c\x66\x6f\x6e\x74\x74\x62\x6c\x5c\x66\x30\x5c\x66\x73\x77\x69\x73\x73\x5c\x66\x63\x68\x61\x72\x73\x65\x74\x30\x20\x48\x65\x6c\x76\x65\x74\x69\x63\x61\x3b\x7d\x0a\x7b\x5c\x63\x6f\x6c\x6f\x72\x74\x62\x6c\x3b\x5c\x72\x65\x64\x32\x35\x35\x5c\x67\x72\x65\x65\x6e\x32\x35\x35\x5c\x62\x6c\x75\x65\x32\x35\x35\x3b\x7d\x0a\x7b\x5c\x2a\x5c\x65\x78\x70\x61\x6e\x64\x65\x64\x63\x6f\x6c\x6f\x72\x74\x62\x6c\x3b\x3b\x7d\x0a\x5c\x70\x61\x72\x64\x5c\x70\x61\x72\x64\x69\x72\x6e\x61\x74\x75\x72\x61\x6c\x5c\x70\x61\x72\x74\x69\x67\x68\x74\x65\x6e\x66\x61\x63\x74\x6f\x72\x30\x0a\x0a\x5c\x66\x30\x5c\x66\x73\x31\x33\x32\x20\x5c\x63\x66\x30\x20\x61\x7d"),
        /*161*/ R("\x80\x0f"),
        /*162*/ R("\xd3\x44\x45\x17\xa3\xa7\x78"),
        /*163*/ R("\xa3\x71\x72\x73"),
        /*164*/ R("\x80\x13"),
        /*165*/ R("\x80\x14"),
        /*166*/ R("\x80\x15"),
        /*167*/ R("\xa3\x75\xa9\x77"),
        /*168*/ R("\x80\x16"),
        /*169*/ R("\x80\x21"),
        /*170*/ R("\x80\x1a"),
        /*171*/ R("\x80\x1d"),
        /*172*/ R("\xd3\x86\x17\x87\x34\xad\x2f"),
        /*173*/ R("\x80\x22"),
        /*174*/ R("\x80\x00"),
        /*175*/ R("\xd2\x5a\x5b\xb0\xb1"),
        /*176*/ R("\x5f\x10\x17\x4e\x53\x4d\x75\x74\x61\x62\x6c\x65\x50\x61\x72\x61\x67\x72\x61\x70\x68\x53\x74\x79\x6c\x65"),
        /*177*/ R("\xa3\xb0\x8b\x5f"),
        /*178*/ R("\xd2\x5a\x5b\xb3\xb4"),
        /*179*/ R("\x5f\x10\x13\x41\x4b\x54\x65\x78\x74\x42\x6f\x78\x41\x6e\x6e\x6f\x74\x61\x74\x69\x6f\x6e"),
        /*180*/ R("\xa6\xb5\xb6\xb7\xb8\xb9\x5f"),
        /*181*/ R("\x5f\x10\x13\x41\x4b\x54\x65\x78\x74\x42\x6f\x78\x41\x6e\x6e\x6f\x74\x61\x74\x69\x6f\x6e"),
        /*182*/ R("\x5f\x10\x1c\x41\x4b\x52\x65\x63\x74\x61\x6e\x67\x75\x6c\x61\x72\x53\x68\x61\x70\x65\x41\x6e\x6e\x6f\x74\x61\x74\x69\x6f\x6e"),
        /*183*/ R("\x5f\x10\x11\x41\x4b\x53\x68\x61\x70\x65\x41\x6e\x6e\x6f\x74\x61\x74\x69\x6f\x6e"),
        /*184*/ R("\x5f\x10\x13\x41\x4b\x53\x74\x72\x6f\x6b\x65\x64\x41\x6e\x6e\x6f\x74\x61\x74\x69\x6f\x6e"),
        /*185*/ R("\x5c\x41\x4b\x41\x6e\x6e\x6f\x74\x61\x74\x69\x6f\x6e")
    };
    if(practical) {auto expectedTokens=ReviewPracticalTokens(std::move(tokens),metadata);reader.requireMeasuredTokens(expectedTokens.first,expectedTokens.second);}
    else reader.requireMeasuredTokens(tokens,18); // local exact profile, no 18 budget
    Safe(checkpoint);
}

// Fresh43 is ONLY the measured decomposed canary's inert private omission
// recipe. Descriptor option payload 12 80000000 has UNKNOWN platform meaning:
// compare bytes, never interpret flags/defaults or resolve a descriptor/class.
// The public AP/font/ICC/request conjunction must independently hold BEFORE
// this proof returns. No output field is derived from the private descriptor.
void ReviewTypedAP(H selected,LDUPdfSDKReviewMetadata *metadata,SelectedFontPrograms& fonts,BOOL (^checkpoint)(void));
enum class ReviewMeasuredText43Recipe { FreshCanary43, PlainAda43 };
void ReviewMeasuredText43(H annotation,ReviewArchive& reader,NSArray *objects,
                                LDUPdfSDKReviewMetadata *metadata,SelectedFontPrograms& fonts,ReviewMeasuredText43Recipe recipe,BOOL (^checkpoint)(void)) {
    const bool canary=recipe==ReviewMeasuredText43Recipe::FreshCanary43;
    Need(ReviewSingleLineIntent(metadata) && ReviewStringEqual(metadata.text,canary?@"Ada e\u0301":@"Ada") && objects.count==43,9);
    NSString *uuid=objects[2],*author=objects[3];
    Need([uuid isKindOfClass:NSString.class] && uuid.length==36 && [author isKindOfClass:NSString.class],9);
    NSUUID *privateID=[[NSUUID alloc] initWithUUIDString:uuid];
    auto rawKeys=[](H d){Need(d.isDictionary(),9);std::set<std::string> keys;
        for(auto const& entry:d.getDictAsMap())keys.insert(entry.first);return keys;};
    const std::set<std::string> standard={"/NM","/BS","/Q","/Contents","/DA","/Rect","/T","/Subtype","/F"};
    auto expected=standard;expected.insert("/AP");expected.insert("/AAPL:AKExtras");
    Need(rawKeys(annotation)==expected,9); // Type/P/C/CA/DR/unknown/null absent
    for(auto const& key:standard)Need(!annotation.getKey(key).isIndirect(),9);
    H nm=annotation.getKey("/NM"),t=annotation.getKey("/T");Need(nm.isString() && t.isString(),9);
    H ap=annotation.getKey("/AP");Need(!ap.isIndirect() && rawKeys(ap)==std::set<std::string>{"/N"} && ap.getKey("/N").isIndirect(),9);
    auto name=nm.getStringValue();NSString *publicName=[[NSString alloc] initWithBytes:name.data() length:name.size() encoding:NSASCIIStringEncoding];
    NSUUID *publicID=[[NSUUID alloc] initWithUUIDString:publicName];
    Need(privateID && publicID && ReviewStringEqual(uuid,privateID.UUIDString) &&
         ReviewStringEqual(publicName,publicID.UUIDString) && ![privateID isEqual:publicID],9);
    NSData *authorBytes=[metadata.producerAuthor dataUsingEncoding:NSASCIIStringEncoding allowLossyConversion:NO];
    Need(authorBytes && authorBytes.length>0 && authorBytes.length<=128 && ReviewStringEqual(author,metadata.producerAuthor) &&
         t.getStringValue()==std::string(static_cast<char const *>(authorBytes.bytes),authorBytes.length),9);
    for(unsigned char ch:t.getStringValue())Need(ch>=32 && ch<=126,9);
    const std::string contents=canary?std::string("\xfe\xff\x00\x41\x00\x64\x00\x61\x00\x20\x00\x65\x03\x01",14):"Ada";
    Need(annotation.getKey("/Contents").isString() && annotation.getKey("/Contents").getStringValue()==contents &&
         annotation.getKey("/Subtype").isNameAndEquals("/FreeText"),9);
    auto integer=[](H v,int n){Need(!v.isIndirect() && v.isInteger() && v.getIntValue()==n,9);};
    integer(annotation.getKey("/Q"),0);integer(annotation.getKey("/F"),4);
    H border=annotation.getKey("/BS");Need(rawKeys(border)==std::set<std::string>{"/W"},9);integer(border.getKey("/W"),0);
    H rect=annotation.getKey("/Rect");Need(rect.isArray() && rect.getArrayNItems()==4,9);
    const int coordinates[4]={40,150,240,220};for(int i=0;i<4;++i)integer(rect.getArrayItem(i),coordinates[i]);
    H da=annotation.getKey("/DA");Need(da.isNameAndEquals("/Helvetica#2066#20Tf#200#20g"),9);
    H extras=annotation.getKey("/AAPL:AKExtras"),duplicate=extras.getKey("/AAPL:AKPDFAnnotationDictionary");
    Need(!extras.isIndirect() && rawKeys(extras)==std::set<std::string>{"/AAPL:AKPDFAnnotationDictionary","/AAPL:AKAnnotationObject"} &&
         !duplicate.isIndirect() && rawKeys(duplicate)==standard,9);
    Exact duplicateProof(checkpoint);duplicateProof.opaqueSelectedFonts=true;
    for(auto const& key:standard)duplicateProof.compare(duplicate.getKey(key),annotation.getKey(key));
    auto R=[](auto const& bytes){return ReviewProfileToken(bytes);};
    // Exact213 physical /191 reachable /22 unused;43 reachable semantic UIDs.
    // Pins font26's SIX keys vs DISTINCT typing-font41's FOUR keys; all three
    // REAL64 size66 uses share physical147, not merely numeric equality.
    // Canary: 83649383...0b65c4. Ada: both assets49 retained captures,
    // archives 5c187ab7...c03bc and 802b55a7...aa1f. All213 tokens and
    // offsets independently rechecked; only UUID/ASCII author are dynamic.
    // Ada differs at98 (main RTF) and110 (ASCII Ada); typing RTF184 is
    // independently byte-identical, not inferred from count/class labels.
    // No descriptor interpretation or runtime profile-file input.
    std::vector<std::string> tokens={
        /*0*/ R("\xd4\x01\x02\x03\x04\x05\x06\x07\x0a"),
        /*1*/ R("\x58\x24\x76\x65\x72\x73\x69\x6f\x6e"),
        /*2*/ R("\x59\x24\x61\x72\x63\x68\x69\x76\x65\x72"),
        /*3*/ R("\x54\x24\x74\x6f\x70"),
        /*4*/ R("\x58\x24\x6f\x62\x6a\x65\x63\x74\x73"),
        /*5*/ R("\x12\x00\x01\x86\xa0"),
        /*6*/ R("\x5f\x10\x0f\x4e\x53\x4b\x65\x79\x65\x64\x41\x72\x63\x68\x69\x76\x65\x72"),
        /*7*/ R("\xd1\x08\x09"),
        /*8*/ R("\x54\x72\x6f\x6f\x74"),
        /*9*/ R("\x80\x01"),
        /*10*/ R("\xaf\x10\x2b\x0b\x0c\x41\x42\x43\x51\x52\x53\x54\x55\x56\x57\x58\x59\x60\x64\x68\x6e\x6f\x79\x7a\x7b\x7c\x82\x85\x8a\x8d\x99\x9a\xa0\xa8\xa9\x93\xaa\xac\xb0\xb3\xb7\xba\xc4\xc7\xca\xcd"),
        /*11*/ R("\x55\x24\x6e\x75\x6c\x6c"),
        /*12*/ R("\xdf\x10\x1c\x0d\x0e\x0f\x10\x11\x12\x13\x14\x15\x16\x17\x18\x19\x1a\x1b\x1c\x1d\x1e\x1f\x20\x21\x22\x23\x24\x25\x26\x27\x28\x29\x2a\x2b\x2a\x2d\x2e\x2f\x2e\x30\x2a\x32\x2e\x2d\x2a\x34\x2f\x36\x2f\x2d\x38\x2a\x29\x2a\x2f\x3d\x3e\x3f\x40"),
        /*13*/ R("\x5f\x10\x18\x73\x68\x6f\x75\x6c\x64\x55\x73\x65\x50\x6c\x61\x63\x65\x68\x6f\x6c\x64\x65\x72\x54\x65\x78\x74"),
        /*14*/ R("\x5f\x10\x11\x74\x65\x78\x74\x49\x73\x46\x69\x78\x65\x64\x48\x65\x69\x67\x68\x74"),
        /*15*/ R("\x5f\x10\x13\x74\x79\x70\x69\x6e\x67\x41\x74\x74\x72\x69\x62\x75\x74\x65\x73\x52\x54\x46"),
        /*16*/ R("\x5f\x10\x10\x74\x65\x78\x74\x49\x73\x46\x69\x78\x65\x64\x57\x69\x64\x74\x68"),
        /*17*/ R("\x5f\x10\x17\x6f\x72\x69\x67\x69\x6e\x61\x6c\x45\x78\x69\x66\x4f\x72\x69\x65\x6e\x74\x61\x74\x69\x6f\x6e"),
        /*18*/ R("\x5f\x10\x1c\x6f\x72\x69\x67\x69\x6e\x61\x6c\x4d\x6f\x64\x65\x6c\x42\x61\x73\x65\x53\x63\x61\x6c\x65\x46\x61\x63\x74\x6f\x72"),
        /*19*/ R("\x5f\x10\x12\x66\x6f\x72\x65\x67\x72\x6f\x75\x6e\x64\x43\x6f\x6c\x6f\x72\x53\x44\x52"),
        /*20*/ R("\x5d\x72\x6f\x74\x61\x74\x69\x6f\x6e\x41\x6e\x67\x6c\x65"),
        /*21*/ R("\x56\x61\x6b\x56\x65\x72\x73"),
        /*22*/ R("\x5f\x10\x10\x41\x4b\x49\x73\x46\x6f\x72\x6d\x46\x69\x65\x6c\x64\x4b\x65\x79"),
        /*23*/ R("\x56\x24\x63\x6c\x61\x73\x73"),
        /*24*/ R("\x5b\x73\x74\x72\x6f\x6b\x65\x57\x69\x64\x74\x68"),
        /*25*/ R("\x5a\x62\x72\x75\x73\x68\x53\x74\x79\x6c\x65"),
        /*26*/ R("\x5d\x74\x65\x78\x74\x49\x73\x43\x6c\x69\x70\x70\x65\x64"),
        /*27*/ R("\x56\x61\x6b\x50\x6c\x61\x74"),
        /*28*/ R("\x5f\x10\x0f\x66\x69\x6c\x6c\x43\x6f\x6c\x6f\x72\x53\x74\x72\x69\x6e\x67"),
        /*29*/ R("\x59\x72\x65\x63\x74\x61\x6e\x67\x6c\x65"),
        /*30*/ R("\x5f\x10\x11\x73\x74\x72\x6f\x6b\x65\x43\x6f\x6c\x6f\x72\x53\x74\x72\x69\x6e\x67"),
        /*31*/ R("\x5f\x10\x0f\x66\x6f\x72\x6d\x43\x6f\x6e\x74\x65\x6e\x74\x54\x79\x70\x65"),
        /*32*/ R("\x54\x55\x55\x49\x44"),
        /*33*/ R("\x59\x68\x61\x73\x53\x68\x61\x64\x6f\x77"),
        /*34*/ R("\x5f\x10\x1e\x65\x64\x69\x74\x73\x44\x69\x73\x61\x62\x6c\x65\x41\x70\x70\x65\x61\x72\x61\x6e\x63\x65\x4f\x76\x65\x72\x72\x69\x64\x65"),
        /*35*/ R("\x56\x64\x61\x73\x68\x65\x64"),
        /*36*/ R("\x5f\x10\x15\x63\x75\x73\x74\x6f\x6d\x50\x6c\x61\x63\x65\x68\x6f\x6c\x64\x65\x72\x54\x65\x78\x74"),
        /*37*/ R("\x5f\x10\x10\x61\x74\x74\x72\x69\x62\x75\x74\x65\x64\x53\x74\x72\x69\x6e\x67"),
        /*38*/ R("\x5f\x10\x10\x74\x79\x70\x69\x6e\x67\x41\x74\x74\x72\x69\x62\x75\x74\x65\x73"),
        /*39*/ R("\x56\x61\x75\x74\x68\x6f\x72"),
        /*40*/ R("\x5f\x10\x11\x61\x6e\x6e\x6f\x74\x61\x74\x69\x6f\x6e\x54\x65\x78\x74\x52\x54\x46"),
        /*41*/ R("\x09"),
        /*42*/ R("\x08"),
        /*43*/ R("\x80\x25"),
        /*44*/ R("\x08"),
        /*45*/ R("\x10\x00"),
        /*46*/ R("\x23\x00\x00\x00\x00\x00\x00\x00\x00"),
        /*47*/ R("\x80\x00"),
        /*48*/ R("\x10\x02"),
        /*49*/ R("\x08"),
        /*50*/ R("\x80\x2a"),
        /*51*/ R("\x08"),
        /*52*/ R("\x10\x01"),
        /*53*/ R("\x80\x00"),
        /*54*/ R("\x80\x04"),
        /*55*/ R("\x80\x00"),
        /*56*/ R("\x80\x02"),
        /*57*/ R("\x08"),
        /*58*/ R("\x09"),
        /*59*/ R("\x08"),
        /*60*/ R("\x80\x00"),
        /*61*/ R("\x80\x10"),
        /*62*/ R("\x80\x26"),
        /*63*/ R("\x80\x03"),
        /*64*/ R("\x80\x0e"),
        /*65*/ ReviewProfileASCII(uuid),
        /*66*/ ReviewProfileASCII(author),
        /*67*/ R("\xd3\x44\x45\x17\x46\x4b\x50"),
        /*68*/ R("\x57\x4e\x53\x2e\x6b\x65\x79\x73"),
        /*69*/ R("\x5a\x4e\x53\x2e\x6f\x62\x6a\x65\x63\x74\x73"),
        /*70*/ R("\xa4\x47\x48\x49\x4a"),
        /*71*/ R("\x80\x05"),
        /*72*/ R("\x80\x06"),
        /*73*/ R("\x80\x07"),
        /*74*/ R("\x80\x08"),
        /*75*/ R("\xa4\x4c\x4d\x4e\x4f"),
        /*76*/ R("\x80\x09"),
        /*77*/ R("\x80\x0a"),
        /*78*/ R("\x80\x0b"),
        /*79*/ R("\x80\x0c"),
        /*80*/ R("\x80\x0d"),
        /*81*/ R("\x55\x57\x69\x64\x74\x68"),
        /*82*/ R("\x56\x48\x65\x69\x67\x68\x74"),
        /*83*/ R("\x51\x59"),
        /*84*/ R("\x51\x58"),
        /*85*/ R("\x23\x40\x69\x00\x00\x00\x00\x00\x00"),
        /*86*/ R("\x23\x40\x51\x80\x00\x00\x00\x00\x00"),
        /*87*/ R("\x23\x40\x62\xc0\x00\x00\x00\x00\x00"),
        /*88*/ R("\x23\x40\x44\x00\x00\x00\x00\x00\x00"),
        /*89*/ R("\xd2\x5a\x5b\x5c\x5d"),
        /*90*/ R("\x5a\x24\x63\x6c\x61\x73\x73\x6e\x61\x6d\x65"),
        /*91*/ R("\x58\x24\x63\x6c\x61\x73\x73\x65\x73"),
        /*92*/ R("\x5f\x10\x13\x4e\x53\x4d\x75\x74\x61\x62\x6c\x65\x44\x69\x63\x74\x69\x6f\x6e\x61\x72\x79"),
        /*93*/ R("\xa3\x5c\x5e\x5f"),
        /*94*/ R("\x5c\x4e\x53\x44\x69\x63\x74\x69\x6f\x6e\x61\x72\x79"),
        /*95*/ R("\x58\x4e\x53\x4f\x62\x6a\x65\x63\x74"),
        /*96*/ R("\xd2\x61\x17\x62\x63"),
        /*97*/ R("\x57\x4e\x53\x2e\x64\x61\x74\x61"),
        /*98*/ canary?R("\x4f\x10\xed\x7b\x5c\x72\x74\x66\x31\x5c\x61\x6e\x73\x69\x5c\x61\x6e\x73\x69\x63\x70\x67\x31\x32\x35\x32\x5c\x63\x6f\x63\x6f\x61\x72\x74\x66\x32\x39\x30\x38\x0a\x5c\x63\x6f\x63\x6f\x61\x74\x65\x78\x74\x73\x63\x61\x6c\x69\x6e\x67\x30\x5c\x63\x6f\x63\x6f\x61\x70\x6c\x61\x74\x66\x6f\x72\x6d\x30\x7b\x5c\x66\x6f\x6e\x74\x74\x62\x6c\x5c\x66\x30\x5c\x66\x73\x77\x69\x73\x73\x5c\x66\x63\x68\x61\x72\x73\x65\x74\x30\x20\x48\x65\x6c\x76\x65\x74\x69\x63\x61\x3b\x7d\x0a\x7b\x5c\x63\x6f\x6c\x6f\x72\x74\x62\x6c\x3b\x5c\x72\x65\x64\x32\x35\x35\x5c\x67\x72\x65\x65\x6e\x32\x35\x35\x5c\x62\x6c\x75\x65\x32\x35\x35\x3b\x7d\x0a\x7b\x5c\x2a\x5c\x65\x78\x70\x61\x6e\x64\x65\x64\x63\x6f\x6c\x6f\x72\x74\x62\x6c\x3b\x3b\x7d\x0a\x5c\x70\x61\x72\x64\x5c\x70\x61\x72\x64\x69\x72\x6e\x61\x74\x75\x72\x61\x6c\x5c\x70\x61\x72\x74\x69\x67\x68\x74\x65\x6e\x66\x61\x63\x74\x6f\x72\x30\x0a\x0a\x5c\x66\x30\x5c\x66\x73\x31\x33\x32\x20\x5c\x63\x66\x30\x20\x41\x64\x61\x20\x5c\x27\x65\x39\x7d"):R("\x4f\x10\xe8\x7b\x5c\x72\x74\x66\x31\x5c\x61\x6e\x73\x69\x5c\x61\x6e\x73\x69\x63\x70\x67\x31\x32\x35\x32\x5c\x63\x6f\x63\x6f\x61\x72\x74\x66\x32\x39\x30\x38\x0a\x5c\x63\x6f\x63\x6f\x61\x74\x65\x78\x74\x73\x63\x61\x6c\x69\x6e\x67\x30\x5c\x63\x6f\x63\x6f\x61\x70\x6c\x61\x74\x66\x6f\x72\x6d\x30\x7b\x5c\x66\x6f\x6e\x74\x74\x62\x6c\x5c\x66\x30\x5c\x66\x73\x77\x69\x73\x73\x5c\x66\x63\x68\x61\x72\x73\x65\x74\x30\x20\x48\x65\x6c\x76\x65\x74\x69\x63\x61\x3b\x7d\x0a\x7b\x5c\x63\x6f\x6c\x6f\x72\x74\x62\x6c\x3b\x5c\x72\x65\x64\x32\x35\x35\x5c\x67\x72\x65\x65\x6e\x32\x35\x35\x5c\x62\x6c\x75\x65\x32\x35\x35\x3b\x7d\x0a\x7b\x5c\x2a\x5c\x65\x78\x70\x61\x6e\x64\x65\x64\x63\x6f\x6c\x6f\x72\x74\x62\x6c\x3b\x3b\x7d\x0a\x5c\x70\x61\x72\x64\x5c\x70\x61\x72\x64\x69\x72\x6e\x61\x74\x75\x72\x61\x6c\x5c\x70\x61\x72\x74\x69\x67\x68\x74\x65\x6e\x66\x61\x63\x74\x6f\x72\x30\x0a\x0a\x5c\x66\x30\x5c\x66\x73\x31\x33\x32\x20\x5c\x63\x66\x30\x20\x41\x64\x61\x7d"),
        /*99*/ R("\x80\x0f"),
        /*100*/ R("\xd2\x5a\x5b\x65\x66"),
        /*101*/ R("\x5d\x4e\x53\x4d\x75\x74\x61\x62\x6c\x65\x44\x61\x74\x61"),
        /*102*/ R("\xa3\x65\x67\x5f"),
        /*103*/ R("\x56\x4e\x53\x44\x61\x74\x61"),
        /*104*/ R("\xd3\x69\x17\x6a\x6b\x6c\x6d"),
        /*105*/ R("\x58\x4e\x53\x53\x74\x72\x69\x6e\x67"),
        /*106*/ R("\x5c\x4e\x53\x41\x74\x74\x72\x69\x62\x75\x74\x65\x73"),
        /*107*/ R("\x80\x11"),
        /*108*/ R("\x80\x24"),
        /*109*/ R("\x80\x12"),
        /*110*/ canary?R("\x66\x00\x41\x00\x64\x00\x61\x00\x20\x00\x65\x03\x01"):R("\x53\x41\x64\x61"),
        /*111*/ R("\xd3\x44\x45\x17\x70\x74\x78"),
        /*112*/ R("\xa3\x71\x72\x73"),
        /*113*/ R("\x80\x13"),
        /*114*/ R("\x80\x14"),
        /*115*/ R("\x80\x15"),
        /*116*/ R("\xa3\x75\x76\x77"),
        /*117*/ R("\x80\x16"),
        /*118*/ R("\x80\x18"),
        /*119*/ R("\x80\x1a"),
        /*120*/ R("\x80\x21"),
        /*121*/ R("\x57\x4e\x53\x43\x6f\x6c\x6f\x72"),
        /*122*/ R("\x5f\x10\x10\x4e\x53\x50\x61\x72\x61\x67\x72\x61\x70\x68\x53\x74\x79\x6c\x65"),
        /*123*/ R("\x56\x4e\x53\x46\x6f\x6e\x74"),
        /*124*/ R("\xd3\x7d\x7e\x17\x7f\x80\x81"),
        /*125*/ R("\x57\x4e\x53\x57\x68\x69\x74\x65"),
        /*126*/ R("\x5c\x4e\x53\x43\x6f\x6c\x6f\x72\x53\x70\x61\x63\x65"),
        /*127*/ R("\x42\x30\x00"),
        /*128*/ R("\x10\x03"),
        /*129*/ R("\x80\x17"),
        /*130*/ R("\xd2\x5a\x5b\x83\x84"),
        /*131*/ R("\x57\x4e\x53\x43\x6f\x6c\x6f\x72"),
        /*132*/ R("\xa2\x83\x5f"),
        /*133*/ R("\xd3\x86\x17\x87\x34\x88\x2f"),
        /*134*/ R("\x5f\x10\x1f\x4e\x53\x41\x6c\x6c\x6f\x77\x73\x54\x69\x67\x68\x74\x65\x6e\x69\x6e\x67\x46\x6f\x72\x54\x72\x75\x6e\x63\x61\x74\x69\x6f\x6e"),
        /*135*/ R("\x5a\x4e\x53\x54\x61\x62\x53\x74\x6f\x70\x73"),
        /*136*/ R("\x80\x19"),
        /*137*/ R("\x80\x00"),
        /*138*/ R("\xd2\x5a\x5b\x8b\x8c"),
        /*139*/ R("\x5f\x10\x10\x4e\x53\x50\x61\x72\x61\x67\x72\x61\x70\x68\x53\x74\x79\x6c\x65"),
        /*140*/ R("\xa2\x8b\x5f"),
        /*141*/ R("\xd6\x8e\x8f\x90\x91\x92\x17\x93\x94\x95\x2a\x97\x98"),
        /*142*/ R("\x56\x4e\x53\x53\x69\x7a\x65"),
        /*143*/ R("\x58\x4e\x53\x66\x46\x6c\x61\x67\x73"),
        /*144*/ R("\x5c\x4e\x53\x44\x65\x73\x63\x72\x69\x70\x74\x6f\x72"),
        /*145*/ R("\x5a\x4e\x53\x48\x61\x73\x57\x69\x64\x74\x68"),
        /*146*/ R("\x56\x4e\x53\x4e\x61\x6d\x65"),
        /*147*/ R("\x23\x40\x50\x80\x00\x00\x00\x00\x00"),
        /*148*/ R("\x10\x10"),
        /*149*/ R("\x80\x1c"),
        /*150*/ R("\x08"),
        /*151*/ R("\x80\x1b"),
        /*152*/ R("\x80\x23"),
        /*153*/ R("\x59\x48\x65\x6c\x76\x65\x74\x69\x63\x61"),
        /*154*/ R("\xd3\x17\x9b\x9c\x9d\x9e\x9f"),
        /*155*/ R("\x5f\x10\x17\x4e\x53\x46\x6f\x6e\x74\x44\x65\x73\x63\x72\x69\x70\x74\x6f\x72\x4f\x70\x74\x69\x6f\x6e\x73"),
        /*156*/ R("\x5f\x10\x1a\x4e\x53\x46\x6f\x6e\x74\x44\x65\x73\x63\x72\x69\x70\x74\x6f\x72\x41\x74\x74\x72\x69\x62\x75\x74\x65\x73"),
        /*157*/ R("\x80\x22"),
        /*158*/ R("\x12\x80\x00\x00\x00"),
        /*159*/ R("\x80\x1d"),
        /*160*/ R("\xd3\x44\x45\x17\xa1\xa4\x78"),
        /*161*/ R("\xa2\xa2\xa3"),
        /*162*/ R("\x80\x1e"),
        /*163*/ R("\x80\x1f"),
        /*164*/ R("\xa2\xa5\x97"),
        /*165*/ R("\x80\x20"),
        /*166*/ R("\x80\x1b"),
        /*167*/ R("\x80\x21"),
        /*168*/ R("\x5f\x10\x13\x4e\x53\x46\x6f\x6e\x74\x53\x69\x7a\x65\x41\x74\x74\x72\x69\x62\x75\x74\x65"),
        /*169*/ R("\x5f\x10\x13\x4e\x53\x46\x6f\x6e\x74\x4e\x61\x6d\x65\x41\x74\x74\x72\x69\x62\x75\x74\x65"),
        /*170*/ R("\xd2\x5a\x5b\x5e\xab"),
        /*171*/ R("\xa2\x5e\x5f"),
        /*172*/ R("\xd2\x5a\x5b\xad\xae"),
        /*173*/ R("\x5f\x10\x10\x4e\x53\x46\x6f\x6e\x74\x44\x65\x73\x63\x72\x69\x70\x74\x6f\x72"),
        /*174*/ R("\xa2\xaf\x5f"),
        /*175*/ R("\x5f\x10\x10\x4e\x53\x46\x6f\x6e\x74\x44\x65\x73\x63\x72\x69\x70\x74\x6f\x72"),
        /*176*/ R("\xd2\x5a\x5b\xb1\xb2"),
        /*177*/ R("\x56\x4e\x53\x46\x6f\x6e\x74"),
        /*178*/ R("\xa2\xb1\x5f"),
        /*179*/ R("\xd2\x5a\x5b\xb4\xb5"),
        /*180*/ R("\x5f\x10\x12\x4e\x53\x41\x74\x74\x72\x69\x62\x75\x74\x65\x64\x53\x74\x72\x69\x6e\x67"),
        /*181*/ R("\xa2\xb6\x5f"),
        /*182*/ R("\x5f\x10\x12\x4e\x53\x41\x74\x74\x72\x69\x62\x75\x74\x65\x64\x53\x74\x72\x69\x6e\x67"),
        /*183*/ R("\xd2\x61\x17\xb8\x63"),
        /*184*/ R("\x4f\x10\xe6\x7b\x5c\x72\x74\x66\x31\x5c\x61\x6e\x73\x69\x5c\x61\x6e\x73\x69\x63\x70\x67\x31\x32\x35\x32\x5c\x63\x6f\x63\x6f\x61\x72\x74\x66\x32\x39\x30\x38\x0a\x5c\x63\x6f\x63\x6f\x61\x74\x65\x78\x74\x73\x63\x61\x6c\x69\x6e\x67\x30\x5c\x63\x6f\x63\x6f\x61\x70\x6c\x61\x74\x66\x6f\x72\x6d\x30\x7b\x5c\x66\x6f\x6e\x74\x74\x62\x6c\x5c\x66\x30\x5c\x66\x73\x77\x69\x73\x73\x5c\x66\x63\x68\x61\x72\x73\x65\x74\x30\x20\x48\x65\x6c\x76\x65\x74\x69\x63\x61\x3b\x7d\x0a\x7b\x5c\x63\x6f\x6c\x6f\x72\x74\x62\x6c\x3b\x5c\x72\x65\x64\x32\x35\x35\x5c\x67\x72\x65\x65\x6e\x32\x35\x35\x5c\x62\x6c\x75\x65\x32\x35\x35\x3b\x7d\x0a\x7b\x5c\x2a\x5c\x65\x78\x70\x61\x6e\x64\x65\x64\x63\x6f\x6c\x6f\x72\x74\x62\x6c\x3b\x3b\x7d\x0a\x5c\x70\x61\x72\x64\x5c\x70\x61\x72\x64\x69\x72\x6e\x61\x74\x75\x72\x61\x6c\x5c\x70\x61\x72\x74\x69\x67\x68\x74\x65\x6e\x66\x61\x63\x74\x6f\x72\x30\x0a\x0a\x5c\x66\x30\x5c\x66\x73\x31\x33\x32\x20\x5c\x63\x66\x30\x20\x61\x7d"),
        /*185*/ R("\x80\x0f"),
        /*186*/ R("\xd3\x44\x45\x17\xbb\xbf\x78"),
        /*187*/ R("\xa3\x71\x72\x73"),
        /*188*/ R("\x80\x13"),
        /*189*/ R("\x80\x14"),
        /*190*/ R("\x80\x15"),
        /*191*/ R("\xa3\x75\xc1\xc2"),
        /*192*/ R("\x80\x16"),
        /*193*/ R("\x80\x27"),
        /*194*/ R("\x80\x29"),
        /*195*/ R("\x80\x21"),
        /*196*/ R("\xd3\x86\x17\x87\x34\xc5\x2f"),
        /*197*/ R("\x80\x28"),
        /*198*/ R("\x80\x00"),
        /*199*/ R("\xd2\x5a\x5b\xc8\xc9"),
        /*200*/ R("\x5f\x10\x17\x4e\x53\x4d\x75\x74\x61\x62\x6c\x65\x50\x61\x72\x61\x67\x72\x61\x70\x68\x53\x74\x79\x6c\x65"),
        /*201*/ R("\xa3\xc8\x8b\x5f"),
        /*202*/ R("\xd4\x8e\x8f\x92\x17\x93\x94\x97\x98"),
        /*203*/ R("\x80\x1b"),
        /*204*/ R("\x80\x23"),
        /*205*/ R("\xd2\x5a\x5b\xce\xcf"),
        /*206*/ R("\x5f\x10\x13\x41\x4b\x54\x65\x78\x74\x42\x6f\x78\x41\x6e\x6e\x6f\x74\x61\x74\x69\x6f\x6e"),
        /*207*/ R("\xa6\xd0\xd1\xd2\xd3\xd4\x5f"),
        /*208*/ R("\x5f\x10\x13\x41\x4b\x54\x65\x78\x74\x42\x6f\x78\x41\x6e\x6e\x6f\x74\x61\x74\x69\x6f\x6e"),
        /*209*/ R("\x5f\x10\x1c\x41\x4b\x52\x65\x63\x74\x61\x6e\x67\x75\x6c\x61\x72\x53\x68\x61\x70\x65\x41\x6e\x6e\x6f\x74\x61\x74\x69\x6f\x6e"),
        /*210*/ R("\x5f\x10\x11\x41\x4b\x53\x68\x61\x70\x65\x41\x6e\x6e\x6f\x74\x61\x74\x69\x6f\x6e"),
        /*211*/ R("\x5f\x10\x13\x41\x4b\x53\x74\x72\x6f\x6b\x65\x64\x41\x6e\x6e\x6f\x74\x61\x74\x69\x6f\x6e"),
        /*212*/ R("\x5c\x41\x4b\x41\x6e\x6e\x6f\x74\x61\x74\x69\x6f\x6e")
    };
    // Exact per-slot bytes/refs/extents plus the existing reachable primitive
    // witness rule close all22 unused tokens. No global16/17 or old36/18 change.
    reader.requireMeasuredTokens(tokens,22);
    ReviewTypedAP(annotation,metadata,fonts,checkpoint);
    Safe(checkpoint);
}

// Named guards remain finite; a count of43 never chooses an accepted intent.
void ReviewMeasuredFreshCanary43(H annotation,ReviewArchive& reader,NSArray *objects,
                                LDUPdfSDKReviewMetadata *metadata,SelectedFontPrograms& fonts,BOOL (^checkpoint)(void)) {
    Need(ReviewSingleLineIntent(metadata) && ReviewStringEqual(metadata.text,@"Ada e\u0301") && objects.count==43,9);
    ReviewMeasuredText43(annotation,reader,objects,metadata,fonts,ReviewMeasuredText43Recipe::FreshCanary43,checkpoint);
}
void ReviewMeasuredPlainAda43(H annotation,ReviewArchive& reader,NSArray *objects,
                            LDUPdfSDKReviewMetadata *metadata,SelectedFontPrograms& fonts,BOOL (^checkpoint)(void)) {
    Need(ReviewSingleLineIntent(metadata) && ReviewStringEqual(metadata.text,@"Ada") && objects.count==43,9);
    ReviewMeasuredText43(annotation,reader,objects,metadata,fonts,ReviewMeasuredText43Recipe::PlainAda43,checkpoint);
}

// The caller's independently supplied selection bounds choose this finite
// NEW-SELECTED recipe. Count/class/candidate geometry never selects success;
// the former Square20/TextBox30 recipes remain byte-for-byte unchanged.
bool ReviewFamilyRectangle11BoundIntent(H bounds) {
    if(!bounds.isArray() || bounds.getArrayNItems()!=4)return false;
    const int expected[4]={38,38,142,82};
    for(int i=0;i<4;++i)if(!bounds.getArrayItem(i).isNumber() ||
        bounds.getArrayItem(i).getNumericValue()!=expected[i])return false;
    return true;
}
void ReviewDigest(std::string const& bytes,std::string const& expected);
void ReviewMeasuredFamilyRectangle11_AKRect19_116Slots_SharedXY38_SRGB3144(
    H annotation,H boundIntent,ReviewArchive& reader,NSArray *objects,BOOL (^checkpoint)(void)) {
    Safe(checkpoint);Need(ReviewFamilyRectangle11BoundIntent(boundIntent) && objects.count==19,9);
    auto keys=[](H d){Need(d.isDictionary(),9);std::set<std::string> result;
        for(auto const& entry:d.getDictAsMap())result.insert(entry.first);return result;};
    const std::set<std::string> standard={"/BS","/C","/F","/NM","/RD","/Rect","/Subtype","/T"};
    auto all=standard;all.insert("/AP");all.insert("/AAPL:AKExtras");Need(keys(annotation)==all,9);
    H extras=annotation.getKey("/AAPL:AKExtras");
    Need(!extras.isIndirect() && keys(extras)==std::set<std::string>{"/AAPL:AKAnnotationObject","/AAPL:AKPDFAnnotationDictionary"},9);
    H duplicate=extras.getKey("/AAPL:AKPDFAnnotationDictionary");
    Need(!duplicate.isIndirect() && keys(duplicate)==standard,9);
    auto integers=[](H a,std::vector<int> const& values){
        Need(!a.isIndirect() && a.isArray() && a.getArrayNItems()==int(values.size()),9);
        for(size_t i=0;i<values.size();++i){H v=a.getArrayItem(int(i));
            Need(!v.isIndirect() && v.isInteger() && v.getIntValue()==values[i],9);}
    };
    H nm=annotation.getKey("/NM");Need(!nm.isIndirect() && nm.isString(),9);
    auto nmBytes=nm.getStringValue();NSString *publicID=[[NSString alloc] initWithBytes:nmBytes.data() length:nmBytes.size() encoding:NSASCIIStringEncoding];
    NSUUID *selectedID=[[NSUUID alloc] initWithUUIDString:publicID];
    NSString *uuid=objects[2];Need([uuid isKindOfClass:NSString.class],9);
    NSUUID *privateID=[[NSUUID alloc] initWithUUIDString:uuid];
    Need(selectedID && privateID && nmBytes.size()==36 && uuid.length==36 &&
        ReviewStringEqual(publicID,selectedID.UUIDString) && ReviewStringEqual(uuid,privateID.UUIDString) &&
        ![selectedID isEqual:privateID],9);
    // Finite measured encoding, AND the original public-producer getter is
    // captured/checked before import in AnnotationService. Candidate copies
    // cannot manufacture that independent witness; verifySaved retains it.
    Need([objects[3] isKindOfClass:NSString.class] && ReviewStringEqual(objects[3],@"Laurent Dubertrand"),9);
    for(H d:{annotation,duplicate}) {
        for(auto const& key:standard)Need(!d.getKey(key).isIndirect(),9);
        Need(d.getKey("/Subtype").isNameAndEquals("/Square") && d.getKey("/NM").isString() &&
            d.getKey("/NM").getStringValue()==nmBytes && d.getKey("/T").isString() &&
            d.getKey("/T").getStringValue()=="Laurent Dubertrand" &&
            d.getKey("/F").isInteger() && d.getKey("/F").getIntValue()==4,9);
        integers(d.getKey("/Rect"),{38,38,142,82});integers(d.getKey("/RD"),{2,2,2,2});integers(d.getKey("/C"),{1,0,0});
        H bs=d.getKey("/BS"),w=bs.getKey("/W");
        Need(keys(bs)==std::set<std::string>{"/W"} && !w.isIndirect() && w.isInteger() && w.getIntValue()==2,9);
    }
    // Complete envelope + all 19 semantic rows/22 UID edges/27 root fields.
    // Every literal kind/width/alias is pinned by ALL 116 physical tokens,
    // including rectangle[10,11,12,12], real104/44/38, shifted class13..18,
    // empty arrays and the complete 312-byte inert typing RTF. Only canonical
    // dynamic private UUID slot63 varies; no class or RTF is executed.
    auto R=[](auto const& literal){return ReviewProfileToken(literal);};
    std::vector<std::string> tokens={
        /*0*/ R("\xd4\x01\x02\x03\x04\x05\x06\x07\x0a"),
        /*1*/ R("\x58\x24\x76\x65\x72\x73\x69\x6f\x6e"),
        /*2*/ R("\x59\x24\x61\x72\x63\x68\x69\x76\x65\x72"),
        /*3*/ R("\x54\x24\x74\x6f\x70"),
        /*4*/ R("\x58\x24\x6f\x62\x6a\x65\x63\x74\x73"),
        /*5*/ R("\x12\x00\x01\x86\xa0"),
        /*6*/ R("\x5f\x10\x0f\x4e\x53\x4b\x65\x79\x65\x64\x41\x72\x63\x68\x69\x76\x65\x72"),
        /*7*/ R("\xd1\x08\x09"),
        /*8*/ R("\x54\x72\x6f\x6f\x74"),
        /*9*/ R("\x80\x01"),
        /*10*/ R("\xaf\x10\x13\x0b\x0c\x3f\x40\x41\x42\x50\x51\x52\x53\x54\x55\x56\x57\x5e\x62\x66\x6a\x6c"),
        /*11*/ R("\x55\x24\x6e\x75\x6c\x6c"),
        /*12*/ R("\xdf\x10\x1b\x0d\x0e\x0f\x10\x11\x12\x13\x14\x15\x16\x17\x18\x19\x1a\x1b\x1c\x1d\x1e\x1f\x20\x21\x22\x23\x24\x25\x26\x27\x28\x28\x2a\x28\x2c\x2d\x2e\x2d\x2f\x30\x31\x32\x2c\x30\x34\x2e\x36\x37\x2c\x38\x30\x28\x30\x2e\x3d\x2d\x3e"),
        /*13*/ R("\x5f\x10\x18\x73\x68\x6f\x75\x6c\x64\x55\x73\x65\x50\x6c\x61\x63\x65\x68\x6f\x6c\x64\x65\x72\x54\x65\x78\x74"),
        /*14*/ R("\x5f\x10\x11\x74\x65\x78\x74\x49\x73\x46\x69\x78\x65\x64\x48\x65\x69\x67\x68\x74"),
        /*15*/ R("\x5f\x10\x13\x74\x79\x70\x69\x6e\x67\x41\x74\x74\x72\x69\x62\x75\x74\x65\x73\x52\x54\x46"),
        /*16*/ R("\x5f\x10\x10\x74\x65\x78\x74\x49\x73\x46\x69\x78\x65\x64\x57\x69\x64\x74\x68"),
        /*17*/ R("\x5f\x10\x17\x6f\x72\x69\x67\x69\x6e\x61\x6c\x45\x78\x69\x66\x4f\x72\x69\x65\x6e\x74\x61\x74\x69\x6f\x6e"),
        /*18*/ R("\x5f\x10\x1c\x6f\x72\x69\x67\x69\x6e\x61\x6c\x4d\x6f\x64\x65\x6c\x42\x61\x73\x65\x53\x63\x61\x6c\x65\x46\x61\x63\x74\x6f\x72"),
        /*19*/ R("\x5f\x10\x12\x66\x6f\x72\x65\x67\x72\x6f\x75\x6e\x64\x43\x6f\x6c\x6f\x72\x53\x44\x52"),
        /*20*/ R("\x5d\x72\x6f\x74\x61\x74\x69\x6f\x6e\x41\x6e\x67\x6c\x65"),
        /*21*/ R("\x56\x61\x6b\x56\x65\x72\x73"),
        /*22*/ R("\x5f\x10\x10\x41\x4b\x49\x73\x46\x6f\x72\x6d\x46\x69\x65\x6c\x64\x4b\x65\x79"),
        /*23*/ R("\x56\x24\x63\x6c\x61\x73\x73"),
        /*24*/ R("\x5b\x73\x74\x72\x6f\x6b\x65\x57\x69\x64\x74\x68"),
        /*25*/ R("\x5a\x62\x72\x75\x73\x68\x53\x74\x79\x6c\x65"),
        /*26*/ R("\x5d\x74\x65\x78\x74\x49\x73\x43\x6c\x69\x70\x70\x65\x64"),
        /*27*/ R("\x56\x61\x6b\x50\x6c\x61\x74"),
        /*28*/ R("\x5f\x10\x0f\x66\x69\x6c\x6c\x43\x6f\x6c\x6f\x72\x53\x74\x72\x69\x6e\x67"),
        /*29*/ R("\x59\x72\x65\x63\x74\x61\x6e\x67\x6c\x65"),
        /*30*/ R("\x5f\x10\x11\x73\x74\x72\x6f\x6b\x65\x43\x6f\x6c\x6f\x72\x53\x74\x72\x69\x6e\x67"),
        /*31*/ R("\x5f\x10\x0f\x66\x6f\x72\x6d\x43\x6f\x6e\x74\x65\x6e\x74\x54\x79\x70\x65"),
        /*32*/ R("\x54\x55\x55\x49\x44"),
        /*33*/ R("\x59\x68\x61\x73\x53\x68\x61\x64\x6f\x77"),
        /*34*/ R("\x5f\x10\x1e\x65\x64\x69\x74\x73\x44\x69\x73\x61\x62\x6c\x65\x41\x70\x70\x65\x61\x72\x61\x6e\x63\x65\x4f\x76\x65\x72\x72\x69\x64\x65"),
        /*35*/ R("\x56\x64\x61\x73\x68\x65\x64"),
        /*36*/ R("\x5f\x10\x15\x63\x75\x73\x74\x6f\x6d\x50\x6c\x61\x63\x65\x68\x6f\x6c\x64\x65\x72\x54\x65\x78\x74"),
        /*37*/ R("\x5f\x10\x10\x74\x79\x70\x69\x6e\x67\x41\x74\x74\x72\x69\x62\x75\x74\x65\x73"),
        /*38*/ R("\x5c\x63\x6f\x72\x6e\x65\x72\x52\x61\x64\x69\x75\x73"),
        /*39*/ R("\x56\x61\x75\x74\x68\x6f\x72"),
        /*40*/ R("\x09"),
        /*41*/ R("\x09"),
        /*42*/ R("\x80\x0e"),
        /*43*/ R("\x09"),
        /*44*/ R("\x10\x00"),
        /*45*/ R("\x23\x00\x00\x00\x00\x00\x00\x00\x00"),
        /*46*/ R("\x80\x00"),
        /*47*/ R("\x10\x02"),
        /*48*/ R("\x08"),
        /*49*/ R("\x80\x12"),
        /*50*/ R("\x23\x40\x00\x00\x00\x00\x00\x00\x00"),
        /*51*/ R("\x08"),
        /*52*/ R("\x10\x01"),
        /*53*/ R("\x80\x00"),
        /*54*/ R("\x80\x05"),
        /*55*/ R("\x80\x04"),
        /*56*/ R("\x80\x02"),
        /*57*/ R("\x08"),
        /*58*/ R("\x09"),
        /*59*/ R("\x08"),
        /*60*/ R("\x80\x00"),
        /*61*/ R("\x80\x10"),
        /*62*/ R("\x80\x03"),
        /*63*/ ReviewProfileASCII(uuid),
        /*64*/ R("\x5f\x10\x12\x4c\x61\x75\x72\x65\x6e\x74\x20\x44\x75\x62\x65\x72\x74\x72\x61\x6e\x64"),
        /*65*/ R("\x5f\x10\x3e\x31\x2e\x30\x30\x30\x30\x30\x30\x20\x30\x2e\x30\x30\x30\x30\x30\x30\x20\x30\x2e\x30\x30\x30\x30\x30\x30\x20\x31\x2e\x30\x30\x30\x30\x30\x30\x20\x6b\x43\x47\x43\x6f\x6c\x6f\x72\x53\x70\x61\x63\x65\x53\x52\x47\x42\x20\x31\x2e\x30\x30\x30\x30\x30\x30"),
        /*66*/ R("\xd3\x43\x44\x17\x45\x4a\x4f"),
        /*67*/ R("\x57\x4e\x53\x2e\x6b\x65\x79\x73"),
        /*68*/ R("\x5a\x4e\x53\x2e\x6f\x62\x6a\x65\x63\x74\x73"),
        /*69*/ R("\xa4\x46\x47\x48\x49"),
        /*70*/ R("\x80\x06"),
        /*71*/ R("\x80\x07"),
        /*72*/ R("\x80\x08"),
        /*73*/ R("\x80\x09"),
        /*74*/ R("\xa4\x4b\x4c\x4d\x4d"),
        /*75*/ R("\x80\x0a"),
        /*76*/ R("\x80\x0b"),
        /*77*/ R("\x80\x0c"),
        /*78*/ R("\x80\x0c"),
        /*79*/ R("\x80\x0d"),
        /*80*/ R("\x55\x57\x69\x64\x74\x68"),
        /*81*/ R("\x56\x48\x65\x69\x67\x68\x74"),
        /*82*/ R("\x51\x59"),
        /*83*/ R("\x51\x58"),
        /*84*/ R("\x23\x40\x5a\x00\x00\x00\x00\x00\x00"),
        /*85*/ R("\x23\x40\x46\x00\x00\x00\x00\x00\x00"),
        /*86*/ R("\x23\x40\x43\x00\x00\x00\x00\x00\x00"),
        /*87*/ R("\xd2\x58\x59\x5a\x5b"),
        /*88*/ R("\x5a\x24\x63\x6c\x61\x73\x73\x6e\x61\x6d\x65"),
        /*89*/ R("\x58\x24\x63\x6c\x61\x73\x73\x65\x73"),
        /*90*/ R("\x5f\x10\x13\x4e\x53\x4d\x75\x74\x61\x62\x6c\x65\x44\x69\x63\x74\x69\x6f\x6e\x61\x72\x79"),
        /*91*/ R("\xa3\x5a\x5c\x5d"),
        /*92*/ R("\x5c\x4e\x53\x44\x69\x63\x74\x69\x6f\x6e\x61\x72\x79"),
        /*93*/ R("\x58\x4e\x53\x4f\x62\x6a\x65\x63\x74"),
        /*94*/ R("\xd2\x5f\x17\x60\x61"),
        /*95*/ R("\x57\x4e\x53\x2e\x64\x61\x74\x61"),
        /*96*/ R("\x4f\x11\x01\x38\x7b\x5c\x72\x74\x66\x31\x5c\x61\x6e\x73\x69\x5c\x61\x6e\x73\x69\x63\x70\x67\x31\x32\x35\x32\x5c\x63\x6f\x63\x6f\x61\x72\x74\x66\x32\x39\x30\x38\x0a\x5c\x63\x6f\x63\x6f\x61\x74\x65\x78\x74\x73\x63\x61\x6c\x69\x6e\x67\x30\x5c\x63\x6f\x63\x6f\x61\x70\x6c\x61\x74\x66\x6f\x72\x6d\x30\x7b\x5c\x66\x6f\x6e\x74\x74\x62\x6c\x5c\x66\x30\x5c\x66\x73\x77\x69\x73\x73\x5c\x66\x63\x68\x61\x72\x73\x65\x74\x30\x20\x48\x65\x6c\x76\x65\x74\x69\x63\x61\x3b\x7d\x0a\x7b\x5c\x63\x6f\x6c\x6f\x72\x74\x62\x6c\x3b\x5c\x72\x65\x64\x32\x35\x35\x5c\x67\x72\x65\x65\x6e\x32\x35\x35\x5c\x62\x6c\x75\x65\x32\x35\x35\x3b\x7d\x0a\x7b\x5c\x2a\x5c\x65\x78\x70\x61\x6e\x64\x65\x64\x63\x6f\x6c\x6f\x72\x74\x62\x6c\x3b\x3b\x7d\x0a\x5c\x70\x61\x72\x64\x5c\x74\x78\x35\x36\x30\x5c\x74\x78\x31\x31\x32\x30\x5c\x74\x78\x31\x36\x38\x30\x5c\x74\x78\x32\x32\x34\x30\x5c\x74\x78\x32\x38\x30\x30\x5c\x74\x78\x33\x33\x36\x30\x5c\x74\x78\x33\x39\x32\x30\x5c\x74\x78\x34\x34\x38\x30\x5c\x74\x78\x35\x30\x34\x30\x5c\x74\x78\x35\x36\x30\x30\x5c\x74\x78\x36\x31\x36\x30\x5c\x74\x78\x36\x37\x32\x30\x5c\x70\x61\x72\x64\x69\x72\x6e\x61\x74\x75\x72\x61\x6c\x5c\x70\x61\x72\x74\x69\x67\x68\x74\x65\x6e\x66\x61\x63\x74\x6f\x72\x30\x0a\x0a\x5c\x66\x30\x5c\x66\x73\x32\x34\x20\x5c\x63\x66\x30\x20\x61\x7d"),
        /*97*/ R("\x80\x0f"),
        /*98*/ R("\xd2\x58\x59\x63\x64"),
        /*99*/ R("\x5d\x4e\x53\x4d\x75\x74\x61\x62\x6c\x65\x44\x61\x74\x61"),
        /*100*/ R("\xa3\x63\x65\x5d"),
        /*101*/ R("\x56\x4e\x53\x44\x61\x74\x61"),
        /*102*/ R("\xd3\x43\x44\x17\x67\x68\x69"),
        /*103*/ R("\xa0"),
        /*104*/ R("\xa0"),
        /*105*/ R("\x80\x11"),
        /*106*/ R("\xd2\x58\x59\x5c\x6b"),
        /*107*/ R("\xa2\x5c\x5d"),
        /*108*/ R("\xd2\x58\x59\x6d\x6e"),
        /*109*/ R("\x5f\x10\x10\x41\x4b\x52\x65\x63\x74\x41\x6e\x6e\x6f\x74\x61\x74\x69\x6f\x6e"),
        /*110*/ R("\xa6\x6f\x70\x71\x72\x73\x5d"),
        /*111*/ R("\x5f\x10\x10\x41\x4b\x52\x65\x63\x74\x41\x6e\x6e\x6f\x74\x61\x74\x69\x6f\x6e"),
        /*112*/ R("\x5f\x10\x1c\x41\x4b\x52\x65\x63\x74\x61\x6e\x67\x75\x6c\x61\x72\x53\x68\x61\x70\x65\x41\x6e\x6e\x6f\x74\x61\x74\x69\x6f\x6e"),
        /*113*/ R("\x5f\x10\x11\x41\x4b\x53\x68\x61\x70\x65\x41\x6e\x6e\x6f\x74\x61\x74\x69\x6f\x6e"),
        /*114*/ R("\x5f\x10\x13\x41\x4b\x53\x74\x72\x6f\x6b\x65\x64\x41\x6e\x6e\x6f\x74\x61\x74\x69\x6f\x6e"),
        /*115*/ R("\x5c\x41\x4b\x41\x6e\x6e\x6f\x74\x61\x74\x69\x6f\x6e"),
    };
    reader.requireMeasuredTokens(tokens,9); // exact09x3/08x3/8000x2/800cx1; not a budget change
    H ap=annotation.getKey("/AP");Need(!ap.isIndirect() && keys(ap)==std::set<std::string>{"/N"},9);
    H normal=ap.getKey("/N");Need(normal.isIndirect() && normal.isStream(),9);H form=normal.getDict();
    Need(keys(form)==std::set<std::string>{"/BBox","/Filter","/Length","/Resources","/Subtype","/Type"},9);
    for(auto const& key:keys(form))Need(!form.getKey(key).isIndirect(),9);
    Need(form.getKey("/Type").isNameAndEquals("/XObject") && form.getKey("/Subtype").isNameAndEquals("/Form") &&
        form.getKey("/Filter").isNameAndEquals("/FlateDecode") && form.getKey("/Length").isInteger() && form.getKey("/Length").getIntValue()==75,9);
    integers(form.getKey("/BBox"),{0,0,104,44}); // absent Matrix; default butt/miter, no GS
    H resources=form.getKey("/Resources"),spaces=resources.getKey("/ColorSpace"),cs=spaces.getKey("/CS1");
    Need(!resources.isIndirect() && keys(resources)==std::set<std::string>{"/ColorSpace"} &&
        !spaces.isIndirect() && keys(spaces)==std::set<std::string>{"/CS1"} && !cs.isIndirect() &&
        cs.isArray() && cs.getArrayNItems()==2 && !cs.getArrayItem(0).isIndirect() && cs.getArrayItem(0).isNameAndEquals("/ICCBased"),9);
    H profile=cs.getArrayItem(1);Need(profile.isIndirect() && profile.isStream() && !profile.isSameObjectAs(normal),9);
    H icc=profile.getDict();Need(keys(icc)==std::set<std::string>{"/Alternate","/Filter","/Length","/N"},9);
    for(auto const& key:keys(icc))Need(!icc.getKey(key).isIndirect(),9);
    Need(icc.getKey("/Alternate").isNameAndEquals("/DeviceRGB") && icc.getKey("/Filter").isNameAndEquals("/FlateDecode") &&
        icc.getKey("/N").isInteger() && icc.getKey("/N").getIntValue()==3 &&
        icc.getKey("/Length").isInteger() && icc.getKey("/Length").getIntValue()==2612,9);
    const std::string program="q Q q 0 0 104 44 re W n 2 w /CS1 CS 1 0 0 SC q 1 0 0 1 -38 -38 cm 40 40 100 40\nre S Q Q";
    const auto encoded=Stream(normal),decoded=Stream(normal,true),iccEncoded=Stream(profile),iccDecoded=Stream(profile,true);
    Need(encoded.size()==75 && decoded==program && decoded.size()==87 && iccEncoded.size()==2612 && iccDecoded.size()==3144,9);
    ReviewDigest(encoded,"a7669da22b8370783ae38dea398b28de70b975dfd3b072e3892256b405f95590");
    ReviewDigest(decoded,"d5cc402652f1bb046ec5dfffa82f2476077fe3c9d2380388313b88b3350a759a");
    ReviewDigest(iccEncoded,"80e79ecf6f2fbcc7641c08a003c5a2331c0e703281d8d934be5643eaa558bbdb");
    ReviewDigest(iccDecoded,"2b3aa1645779a9e634744faf9b01e9102b0c9b88fd6deced7934df86b949af7e");
    Safe(checkpoint); // closure/copy/Write/strictBytes/native/mask remain mandatory
}

// BEGIN FamilyEllipse12 finite measured profile (SOURCE ONLY / UNRUN)
// ReviewSelected first checks the independently supplied expected subtype and
// bounds against the actual selected object. This fixed intent chooses ONLY
// this recipe; no count/class fallback or candidate-selected expected box.
bool ReviewFamilyEllipse12BoundIntent(H bounds) {
    if(bounds.isIndirect() || !bounds.isArray() || bounds.getArrayNItems()!=4)return false;
    const int expected[4]={38,38,142,82};
    for(int i=0;i<4;++i)if(bounds.getArrayItem(i).isIndirect() || !bounds.getArrayItem(i).isNumber() ||
        bounds.getArrayItem(i).getNumericValue()!=expected[i])return false;
    return true;
}
void ReviewMeasuredFamilyEllipse12_AKOval19_115Slots_SharedXY38_SRGB3144(
    H annotation,H boundIntent,ReviewArchive& reader,NSArray *objects,BOOL (^checkpoint)(void)) {
    Safe(checkpoint);Need(ReviewFamilyEllipse12BoundIntent(boundIntent) && objects.count==19,9);
    auto keys=[](H d){Need(d.isDictionary(),9);std::set<std::string> result;
        for(auto const& entry:d.getDictAsMap())result.insert(entry.first);return result;};
    const std::set<std::string> standard={"/BS","/C","/F","/NM","/RD","/Rect","/Subtype","/T"};
    auto all=standard;all.insert("/AP");all.insert("/AAPL:AKExtras");Need(keys(annotation)==all,9);
    H extras=annotation.getKey("/AAPL:AKExtras");
    Need(!extras.isIndirect() && keys(extras)==std::set<std::string>{"/AAPL:AKAnnotationObject","/AAPL:AKPDFAnnotationDictionary"},9);
    H duplicate=extras.getKey("/AAPL:AKPDFAnnotationDictionary");
    Need(!duplicate.isIndirect() && keys(duplicate)==standard,9);
    auto integers=[](H a,std::vector<int> const& values){
        Need(!a.isIndirect() && a.isArray() && a.getArrayNItems()==int(values.size()),9);
        for(size_t i=0;i<values.size();++i){H v=a.getArrayItem(int(i));
            Need(!v.isIndirect() && v.isInteger() && v.getIntValue()==values[i],9);}
    };
    H nm=annotation.getKey("/NM");Need(!nm.isIndirect() && nm.isString(),9);
    auto nmBytes=nm.getStringValue();NSString *publicID=[[NSString alloc] initWithBytes:nmBytes.data() length:nmBytes.size() encoding:NSASCIIStringEncoding];
    NSUUID *selectedID=[[NSUUID alloc] initWithUUIDString:publicID];
    NSString *uuid=objects[2];Need([uuid isKindOfClass:NSString.class],9);
    NSUUID *privateID=[[NSUUID alloc] initWithUUIDString:uuid];
    Need(selectedID && privateID && nmBytes.size()==36 && uuid.length==36 &&
        ReviewStringEqual(publicID,selectedID.UUIDString) && ReviewStringEqual(uuid,privateID.UUIDString) &&
        ![selectedID isEqual:privateID],9);
    // Finite measured encoding, AND the original public-producer getter is
    // captured/checked before import in AnnotationService. Candidate copies
    // cannot manufacture that independent witness; verifySaved retains it.
    Need([objects[3] isKindOfClass:NSString.class] && ReviewStringEqual(objects[3],@"Laurent Dubertrand"),9);
    for(H d:{annotation,duplicate}) {
        for(auto const& key:standard)Need(!d.getKey(key).isIndirect(),9);
        Need(d.getKey("/Subtype").isNameAndEquals("/Circle") && d.getKey("/NM").isString() &&
            d.getKey("/NM").getStringValue()==nmBytes && d.getKey("/T").isString() &&
            d.getKey("/T").getStringValue()=="Laurent Dubertrand" &&
            d.getKey("/F").isInteger() && d.getKey("/F").getIntValue()==4,9);
        integers(d.getKey("/Rect"),{38,38,142,82});integers(d.getKey("/RD"),{2,2,2,2});integers(d.getKey("/C"),{1,0,0});
        H bs=d.getKey("/BS"),w=bs.getKey("/W");
        Need(keys(bs)==std::set<std::string>{"/W"} && !w.isIndirect() && w.isInteger() && w.getIntValue()==2,9);
    }
    // Complete 26-key oval root and all 19 semantic rows/22 UID edges.
    // ALL 115 physical tokens close kinds, extents and both alias layers:
    // rectangle values[10,11,12,12], real104/44/sharedXY38; class13..18,
    // cornerRadius ABSENT, exact312-byte inert RTF and empty attributes.
    // Only private UUID slot62 varies canonically; no class/RTF execution.
    auto R=[](auto const& literal){return ReviewProfileToken(literal);};
    std::vector<std::string> tokens={
        /*0*/ R("\xd4\x01\x02\x03\x04\x05\x06\x07\x0a"),
        /*1*/ R("\x58\x24\x76\x65\x72\x73\x69\x6f\x6e"),
        /*2*/ R("\x59\x24\x61\x72\x63\x68\x69\x76\x65\x72"),
        /*3*/ R("\x54\x24\x74\x6f\x70"),
        /*4*/ R("\x58\x24\x6f\x62\x6a\x65\x63\x74\x73"),
        /*5*/ R("\x12\x00\x01\x86\xa0"),
        /*6*/ R("\x5f\x10\x0f\x4e\x53\x4b\x65\x79\x65\x64\x41\x72\x63\x68\x69\x76\x65\x72"),
        /*7*/ R("\xd1\x08\x09"),
        /*8*/ R("\x54\x72\x6f\x6f\x74"),
        /*9*/ R("\x80\x01"),
        /*10*/ R("\xaf\x10\x13\x0b\x0c\x3e\x3f\x40\x41\x4f\x50\x51\x52\x53\x54\x55\x56\x5d\x61\x65\x69\x6b"),
        /*11*/ R("\x55\x24\x6e\x75\x6c\x6c"),
        /*12*/ R("\xdf\x10\x1a\x0d\x0e\x0f\x10\x11\x12\x13\x14\x15\x16\x17\x18\x19\x1a\x1b\x1c\x1d\x1e\x1f\x20\x21\x22\x23\x24\x25\x26\x27\x27\x29\x27\x2b\x2c\x2d\x2c\x2e\x2f\x30\x31\x2b\x2f\x33\x2d\x35\x36\x2b\x37\x2f\x27\x2f\x2d\x3c\x3d"),
        /*13*/ R("\x5f\x10\x18\x73\x68\x6f\x75\x6c\x64\x55\x73\x65\x50\x6c\x61\x63\x65\x68\x6f\x6c\x64\x65\x72\x54\x65\x78\x74"),
        /*14*/ R("\x5f\x10\x11\x74\x65\x78\x74\x49\x73\x46\x69\x78\x65\x64\x48\x65\x69\x67\x68\x74"),
        /*15*/ R("\x5f\x10\x13\x74\x79\x70\x69\x6e\x67\x41\x74\x74\x72\x69\x62\x75\x74\x65\x73\x52\x54\x46"),
        /*16*/ R("\x5f\x10\x10\x74\x65\x78\x74\x49\x73\x46\x69\x78\x65\x64\x57\x69\x64\x74\x68"),
        /*17*/ R("\x5f\x10\x17\x6f\x72\x69\x67\x69\x6e\x61\x6c\x45\x78\x69\x66\x4f\x72\x69\x65\x6e\x74\x61\x74\x69\x6f\x6e"),
        /*18*/ R("\x5f\x10\x1c\x6f\x72\x69\x67\x69\x6e\x61\x6c\x4d\x6f\x64\x65\x6c\x42\x61\x73\x65\x53\x63\x61\x6c\x65\x46\x61\x63\x74\x6f\x72"),
        /*19*/ R("\x5f\x10\x12\x66\x6f\x72\x65\x67\x72\x6f\x75\x6e\x64\x43\x6f\x6c\x6f\x72\x53\x44\x52"),
        /*20*/ R("\x5d\x72\x6f\x74\x61\x74\x69\x6f\x6e\x41\x6e\x67\x6c\x65"),
        /*21*/ R("\x56\x61\x6b\x56\x65\x72\x73"),
        /*22*/ R("\x5f\x10\x10\x41\x4b\x49\x73\x46\x6f\x72\x6d\x46\x69\x65\x6c\x64\x4b\x65\x79"),
        /*23*/ R("\x56\x24\x63\x6c\x61\x73\x73"),
        /*24*/ R("\x5b\x73\x74\x72\x6f\x6b\x65\x57\x69\x64\x74\x68"),
        /*25*/ R("\x5a\x62\x72\x75\x73\x68\x53\x74\x79\x6c\x65"),
        /*26*/ R("\x5d\x74\x65\x78\x74\x49\x73\x43\x6c\x69\x70\x70\x65\x64"),
        /*27*/ R("\x56\x61\x6b\x50\x6c\x61\x74"),
        /*28*/ R("\x5f\x10\x0f\x66\x69\x6c\x6c\x43\x6f\x6c\x6f\x72\x53\x74\x72\x69\x6e\x67"),
        /*29*/ R("\x59\x72\x65\x63\x74\x61\x6e\x67\x6c\x65"),
        /*30*/ R("\x5f\x10\x11\x73\x74\x72\x6f\x6b\x65\x43\x6f\x6c\x6f\x72\x53\x74\x72\x69\x6e\x67"),
        /*31*/ R("\x5f\x10\x0f\x66\x6f\x72\x6d\x43\x6f\x6e\x74\x65\x6e\x74\x54\x79\x70\x65"),
        /*32*/ R("\x54\x55\x55\x49\x44"),
        /*33*/ R("\x59\x68\x61\x73\x53\x68\x61\x64\x6f\x77"),
        /*34*/ R("\x5f\x10\x1e\x65\x64\x69\x74\x73\x44\x69\x73\x61\x62\x6c\x65\x41\x70\x70\x65\x61\x72\x61\x6e\x63\x65\x4f\x76\x65\x72\x72\x69\x64\x65"),
        /*35*/ R("\x56\x64\x61\x73\x68\x65\x64"),
        /*36*/ R("\x5f\x10\x15\x63\x75\x73\x74\x6f\x6d\x50\x6c\x61\x63\x65\x68\x6f\x6c\x64\x65\x72\x54\x65\x78\x74"),
        /*37*/ R("\x5f\x10\x10\x74\x79\x70\x69\x6e\x67\x41\x74\x74\x72\x69\x62\x75\x74\x65\x73"),
        /*38*/ R("\x56\x61\x75\x74\x68\x6f\x72"),
        /*39*/ R("\x09"),
        /*40*/ R("\x09"),
        /*41*/ R("\x80\x0e"),
        /*42*/ R("\x09"),
        /*43*/ R("\x10\x00"),
        /*44*/ R("\x23\x00\x00\x00\x00\x00\x00\x00\x00"),
        /*45*/ R("\x80\x00"),
        /*46*/ R("\x10\x02"),
        /*47*/ R("\x08"),
        /*48*/ R("\x80\x12"),
        /*49*/ R("\x23\x40\x00\x00\x00\x00\x00\x00\x00"),
        /*50*/ R("\x08"),
        /*51*/ R("\x10\x01"),
        /*52*/ R("\x80\x00"),
        /*53*/ R("\x80\x05"),
        /*54*/ R("\x80\x04"),
        /*55*/ R("\x80\x02"),
        /*56*/ R("\x08"),
        /*57*/ R("\x09"),
        /*58*/ R("\x08"),
        /*59*/ R("\x80\x00"),
        /*60*/ R("\x80\x10"),
        /*61*/ R("\x80\x03"),
        /*62*/ ReviewProfileASCII(uuid),
        /*63*/ R("\x5f\x10\x12\x4c\x61\x75\x72\x65\x6e\x74\x20\x44\x75\x62\x65\x72\x74\x72\x61\x6e\x64"),
        /*64*/ R("\x5f\x10\x3e\x31\x2e\x30\x30\x30\x30\x30\x30\x20\x30\x2e\x30\x30\x30\x30\x30\x30\x20\x30\x2e\x30\x30\x30\x30\x30\x30\x20\x31\x2e\x30\x30\x30\x30\x30\x30\x20\x6b\x43\x47\x43\x6f\x6c\x6f\x72\x53\x70\x61\x63\x65\x53\x52\x47\x42\x20\x31\x2e\x30\x30\x30\x30\x30\x30"),
        /*65*/ R("\xd3\x42\x43\x17\x44\x49\x4e"),
        /*66*/ R("\x57\x4e\x53\x2e\x6b\x65\x79\x73"),
        /*67*/ R("\x5a\x4e\x53\x2e\x6f\x62\x6a\x65\x63\x74\x73"),
        /*68*/ R("\xa4\x45\x46\x47\x48"),
        /*69*/ R("\x80\x06"),
        /*70*/ R("\x80\x07"),
        /*71*/ R("\x80\x08"),
        /*72*/ R("\x80\x09"),
        /*73*/ R("\xa4\x4a\x4b\x4c\x4c"),
        /*74*/ R("\x80\x0a"),
        /*75*/ R("\x80\x0b"),
        /*76*/ R("\x80\x0c"),
        /*77*/ R("\x80\x0c"),
        /*78*/ R("\x80\x0d"),
        /*79*/ R("\x55\x57\x69\x64\x74\x68"),
        /*80*/ R("\x56\x48\x65\x69\x67\x68\x74"),
        /*81*/ R("\x51\x59"),
        /*82*/ R("\x51\x58"),
        /*83*/ R("\x23\x40\x5a\x00\x00\x00\x00\x00\x00"),
        /*84*/ R("\x23\x40\x46\x00\x00\x00\x00\x00\x00"),
        /*85*/ R("\x23\x40\x43\x00\x00\x00\x00\x00\x00"),
        /*86*/ R("\xd2\x57\x58\x59\x5a"),
        /*87*/ R("\x5a\x24\x63\x6c\x61\x73\x73\x6e\x61\x6d\x65"),
        /*88*/ R("\x58\x24\x63\x6c\x61\x73\x73\x65\x73"),
        /*89*/ R("\x5f\x10\x13\x4e\x53\x4d\x75\x74\x61\x62\x6c\x65\x44\x69\x63\x74\x69\x6f\x6e\x61\x72\x79"),
        /*90*/ R("\xa3\x59\x5b\x5c"),
        /*91*/ R("\x5c\x4e\x53\x44\x69\x63\x74\x69\x6f\x6e\x61\x72\x79"),
        /*92*/ R("\x58\x4e\x53\x4f\x62\x6a\x65\x63\x74"),
        /*93*/ R("\xd2\x5e\x17\x5f\x60"),
        /*94*/ R("\x57\x4e\x53\x2e\x64\x61\x74\x61"),
        /*95*/ R("\x4f\x11\x01\x38\x7b\x5c\x72\x74\x66\x31\x5c\x61\x6e\x73\x69\x5c\x61\x6e\x73\x69\x63\x70\x67\x31\x32\x35\x32\x5c\x63\x6f\x63\x6f\x61\x72\x74\x66\x32\x39\x30\x38\x0a\x5c\x63\x6f\x63\x6f\x61\x74\x65\x78\x74\x73\x63\x61\x6c\x69\x6e\x67\x30\x5c\x63\x6f\x63\x6f\x61\x70\x6c\x61\x74\x66\x6f\x72\x6d\x30\x7b\x5c\x66\x6f\x6e\x74\x74\x62\x6c\x5c\x66\x30\x5c\x66\x73\x77\x69\x73\x73\x5c\x66\x63\x68\x61\x72\x73\x65\x74\x30\x20\x48\x65\x6c\x76\x65\x74\x69\x63\x61\x3b\x7d\x0a\x7b\x5c\x63\x6f\x6c\x6f\x72\x74\x62\x6c\x3b\x5c\x72\x65\x64\x32\x35\x35\x5c\x67\x72\x65\x65\x6e\x32\x35\x35\x5c\x62\x6c\x75\x65\x32\x35\x35\x3b\x7d\x0a\x7b\x5c\x2a\x5c\x65\x78\x70\x61\x6e\x64\x65\x64\x63\x6f\x6c\x6f\x72\x74\x62\x6c\x3b\x3b\x7d\x0a\x5c\x70\x61\x72\x64\x5c\x74\x78\x35\x36\x30\x5c\x74\x78\x31\x31\x32\x30\x5c\x74\x78\x31\x36\x38\x30\x5c\x74\x78\x32\x32\x34\x30\x5c\x74\x78\x32\x38\x30\x30\x5c\x74\x78\x33\x33\x36\x30\x5c\x74\x78\x33\x39\x32\x30\x5c\x74\x78\x34\x34\x38\x30\x5c\x74\x78\x35\x30\x34\x30\x5c\x74\x78\x35\x36\x30\x30\x5c\x74\x78\x36\x31\x36\x30\x5c\x74\x78\x36\x37\x32\x30\x5c\x70\x61\x72\x64\x69\x72\x6e\x61\x74\x75\x72\x61\x6c\x5c\x70\x61\x72\x74\x69\x67\x68\x74\x65\x6e\x66\x61\x63\x74\x6f\x72\x30\x0a\x0a\x5c\x66\x30\x5c\x66\x73\x32\x34\x20\x5c\x63\x66\x30\x20\x61\x7d"),
        /*96*/ R("\x80\x0f"),
        /*97*/ R("\xd2\x57\x58\x62\x63"),
        /*98*/ R("\x5d\x4e\x53\x4d\x75\x74\x61\x62\x6c\x65\x44\x61\x74\x61"),
        /*99*/ R("\xa3\x62\x64\x5c"),
        /*100*/ R("\x56\x4e\x53\x44\x61\x74\x61"),
        /*101*/ R("\xd3\x42\x43\x17\x66\x67\x68"),
        /*102*/ R("\xa0"),
        /*103*/ R("\xa0"),
        /*104*/ R("\x80\x11"),
        /*105*/ R("\xd2\x57\x58\x5b\x6a"),
        /*106*/ R("\xa2\x5b\x5c"),
        /*107*/ R("\xd2\x57\x58\x6c\x6d"),
        /*108*/ R("\x5f\x10\x10\x41\x4b\x4f\x76\x61\x6c\x41\x6e\x6e\x6f\x74\x61\x74\x69\x6f\x6e"),
        /*109*/ R("\xa6\x6e\x6f\x70\x71\x72\x5c"),
        /*110*/ R("\x5f\x10\x10\x41\x4b\x4f\x76\x61\x6c\x41\x6e\x6e\x6f\x74\x61\x74\x69\x6f\x6e"),
        /*111*/ R("\x5f\x10\x1c\x41\x4b\x52\x65\x63\x74\x61\x6e\x67\x75\x6c\x61\x72\x53\x68\x61\x70\x65\x41\x6e\x6e\x6f\x74\x61\x74\x69\x6f\x6e"),
        /*112*/ R("\x5f\x10\x11\x41\x4b\x53\x68\x61\x70\x65\x41\x6e\x6e\x6f\x74\x61\x74\x69\x6f\x6e"),
        /*113*/ R("\x5f\x10\x13\x41\x4b\x53\x74\x72\x6f\x6b\x65\x64\x41\x6e\x6e\x6f\x74\x61\x74\x69\x6f\x6e"),
        /*114*/ R("\x5c\x41\x4b\x41\x6e\x6e\x6f\x74\x61\x74\x69\x6f\x6e"),
    };
    reader.requireMeasuredTokens(tokens,9); // exact09x3/08x3/8000x2/800cx1; not a budget change
    H ap=annotation.getKey("/AP");Need(!ap.isIndirect() && keys(ap)==std::set<std::string>{"/N"},9);
    H normal=ap.getKey("/N");Need(normal.isIndirect() && normal.isStream(),9);H form=normal.getDict();
    Need(keys(form)==std::set<std::string>{"/BBox","/Filter","/Length","/Resources","/Subtype","/Type"},9);
    for(auto const& key:keys(form))Need(!form.getKey(key).isIndirect(),9);
    Need(form.getKey("/Type").isNameAndEquals("/XObject") && form.getKey("/Subtype").isNameAndEquals("/Form") &&
        form.getKey("/Filter").isNameAndEquals("/FlateDecode") && form.getKey("/Length").isInteger() && form.getKey("/Length").getIntValue()==135,9);
    integers(form.getKey("/BBox"),{0,0,104,44}); // absent Matrix; default butt/miter, no GS; only clipping re, four cubic ellipse quadrants
    H resources=form.getKey("/Resources"),spaces=resources.getKey("/ColorSpace"),cs=spaces.getKey("/CS1");
    Need(!resources.isIndirect() && keys(resources)==std::set<std::string>{"/ColorSpace"} &&
        !spaces.isIndirect() && keys(spaces)==std::set<std::string>{"/CS1"} && !cs.isIndirect() &&
        cs.isArray() && cs.getArrayNItems()==2 && !cs.getArrayItem(0).isIndirect() && cs.getArrayItem(0).isNameAndEquals("/ICCBased"),9);
    H profile=cs.getArrayItem(1);Need(profile.isIndirect() && profile.isStream() && !profile.isSameObjectAs(normal),9);
    H icc=profile.getDict();Need(keys(icc)==std::set<std::string>{"/Alternate","/Filter","/Length","/N"},9);
    for(auto const& key:keys(icc))Need(!icc.getKey(key).isIndirect(),9);
    Need(icc.getKey("/Alternate").isNameAndEquals("/DeviceRGB") && icc.getKey("/Filter").isNameAndEquals("/FlateDecode") &&
        icc.getKey("/N").isInteger() && icc.getKey("/N").getIntValue()==3 &&
        icc.getKey("/Length").isInteger() && icc.getKey("/Length").getIntValue()==2612,9);
    const std::string program="q Q q 0 0 104 44 re W n 2 w /CS1 CS 1 0 0 SC q 1 0 0 1 -38 -38 cm 140 60 m\n140 71.04569 117.6142 80 90 80 c 62.38576 80 40 71.04569 40 60 c 40 48.95431\n62.38576 40 90 40 c 117.6142 40 140 48.95431 140 60 c h S Q Q";
    const auto encoded=Stream(normal),decoded=Stream(normal,true),iccEncoded=Stream(profile),iccDecoded=Stream(profile,true);
    Need(encoded.size()==135 && decoded==program && decoded.size()==213 && iccEncoded.size()==2612 && iccDecoded.size()==3144,9);
    ReviewDigest(encoded,"464bdb129d3495d2e1677d8c3782a713e05d1eadcc207581f659a63593921c3c");
    ReviewDigest(decoded,"93fa609545390fed552367023a83d41394fe65bccade1444e3d118dafde2dab0");
    ReviewDigest(iccEncoded,"80e79ecf6f2fbcc7641c08a003c5a2331c0e703281d8d934be5643eaa558bbdb");
    ReviewDigest(iccDecoded,"2b3aa1645779a9e634744faf9b01e9102b0c9b88fd6deced7934df86b949af7e");
    Safe(checkpoint); // closure/copy/Write/strictBytes/native/mask remain mandatory
}

// END FamilyEllipse12 finite measured profile

// B1: complete expected physical-role grammar for the existing public box
// producer. Selection is by immutable intent, never by class/count/candidate
// geometry. These comparison tokens are not serialized into a PDF or archive.
struct ReviewBoxTokenPlan {
    std::vector<std::string> tokens;
    std::map<std::string,size_t> strings,reals;
    std::map<unsigned,size_t> uids,booleans;
    size_t unused=0;
    size_t add(std::string value) {Need(tokens.size()<128,2);tokens.push_back(std::move(value));return tokens.size()-1;}
    size_t reserve() {return add("");}
    std::string header(unsigned kind,size_t count) {
        Need(count<=128,2);if(count<15)return std::string(1,char(kind+count));
        std::string h;h+=char(kind+15);h+=char(0x10);h+=char(count);return h;
    }
    size_t string(NSString *value,bool fresh=false) {
        std::string token=ReviewProfileASCII(value);
        if(!fresh){auto i=strings.find(token);if(i!=strings.end())return i->second;}
        size_t i=add(token);if(!fresh)strings[token]=i;return i;
    }
    size_t uid(unsigned value) {
        Need(value<128,9);std::string token;token+=char(0x80);token+=char(value);size_t i=add(token);
        auto old=uids.find(value);if(old!=uids.end()){++unused;return old->second;}uids[value]=i;return i;
    }
    size_t boolean(bool value) {
        size_t i=add(std::string(1,value?char(9):char(8)));auto old=booleans.find(value);
        if(old!=booleans.end()){++unused;return old->second;}booleans[value]=i;return i;
    }
    static std::string realToken(double value) {
        Need(std::isfinite(value),9);uint64_t bits;std::memcpy(&bits,&value,8);
        std::string token(1,char(0x23));for(int i=7;i>=0;--i)token+=char(bits>>(i*8));return token;
    }
    size_t real(double value) {
        auto token=realToken(value);auto old=reals.find(token);if(old!=reals.end())return old->second;
        size_t i=add(token);reals[token]=i;return i;
    }
    void container(size_t index,unsigned kind,std::vector<size_t> const& refs) {
        Need(index<tokens.size() && tokens[index].empty(),9);
        std::string token=header(kind,kind==0xd0?refs.size()/2:refs.size());
        for(size_t r:refs){Need(r<128,9);token+=char(r);}tokens[index]=token;
    }
    size_t array(std::vector<size_t> const& refs) {size_t i=reserve();container(i,0xa0,refs);return i;}
    void dictionary(size_t index,std::vector<size_t> const& keys,std::vector<size_t> const& values) {
        Need(keys.size()==values.size(),9);auto refs=keys;refs.insert(refs.end(),values.begin(),values.end());container(index,0xd0,refs);
    }
    ReviewBoxTokenPlan(bool ellipse,double x,double y,double width,double height,double stroke,
                       NSString *author,NSString *uuid,NSString *color) {
        size_t envelope=reserve();std::vector<size_t> envelopeKeys;
        for(NSString *s in @[@"$version",@"$archiver",@"$top",@"$objects"])envelopeKeys.push_back(string(s));
        size_t version=add(ReviewProfileToken("\x12\x00\x01\x86\xa0")),archiver=string(@"NSKeyedArchiver");
        size_t top=reserve(),rootKey=string(@"root"),rootUID=uid(1);dictionary(top,{rootKey},{rootUID});
        size_t objects=reserve(),null=string(@"$null"),root=reserve();
        NSMutableArray<NSString *> *rootNames=[@[@"shouldUsePlaceholderText",@"textIsFixedHeight",@"typingAttributesRTF",
            @"textIsFixedWidth",@"originalExifOrientation",@"originalModelBaseScaleFactor",@"foregroundColorSDR",@"rotationAngle",
            @"akVers",@"AKIsFormFieldKey",@"$class",@"strokeWidth",@"brushStyle",@"textIsClipped",@"akPlat",@"fillColorString",
            @"rectangle",@"strokeColorString",@"formContentType",@"UUID",@"hasShadow",@"editsDisableAppearanceOverride",
            @"dashed",@"customPlaceholderText",@"typingAttributes"] mutableCopy];
        if(!ellipse)[rootNames addObject:@"cornerRadius"];[rootNames addObject:@"author"];
        std::vector<size_t> keys;for(NSString *s in rootNames)keys.push_back(string(s));
        // Semantic interning is confined to the four geometry scalar roles,
        // in Width,Height,Y,X discovery order. REAL64 bits (not NSNumber's
        // bool/numeric equality) determine all equal-coordinate/dimension
        // partitions, including cross-role coincidences. Classes stay distinct.
        std::vector<double> scalars;std::vector<unsigned> roles;
        for(double n:{width,height,y,x}) {
            auto bits=realToken(n);size_t i=0;for(;i<scalars.size();++i)if(realToken(scalars[i])==bits)break;
            if(i==scalars.size())scalars.push_back(n);roles.push_back(unsigned(10+i));
        }
        unsigned cls=unsigned(10+scalars.size());
        std::vector<size_t> values={boolean(true),boolean(true),uid(cls+1),boolean(true)};
        size_t zero=add(ReviewProfileToken("\x10\x00"));
        values.insert(values.end(),{zero,real(0),uid(0),real(0)});size_t two=add(ReviewProfileToken("\x10\x02"));
        values.insert(values.end(),{two,boolean(false),uid(cls+5),real(stroke),zero,boolean(false)});
        size_t one=add(ReviewProfileToken("\x10\x01"));
        values.insert(values.end(),{one,uid(0),uid(5),uid(4),zero,uid(2),boolean(false),boolean(true),boolean(false),uid(0),uid(cls+3)});
        if(!ellipse)values.push_back(real(0));values.push_back(uid(3));dictionary(root,keys,values);
        size_t privateID=string(uuid),publicAuthor=string(author),paint=string(color),rectangle=reserve();
        size_t nsKeys=string(@"NS.keys"),nsObjects=string(@"NS.objects"),keyArray=reserve();
        std::vector<size_t> geometryKeys;for(unsigned i=6;i<10;++i)geometryKeys.push_back(uid(i));container(keyArray,0xa0,geometryKeys);
        size_t valueArray=reserve();std::vector<size_t> geometryValues;for(unsigned role:roles)geometryValues.push_back(uid(role));
        container(valueArray,0xa0,geometryValues);size_t rectangleClass=uid(cls);
        dictionary(rectangle,{nsKeys,nsObjects,string(@"$class")},{keyArray,valueArray,rectangleClass});
        std::vector<size_t> semantic={null,root,privateID,publicAuthor,paint,rectangle};
        for(NSString *s in @[@"Width",@"Height",@"Y",@"X"])semantic.push_back(string(s));
        for(double n:scalars)semantic.push_back(real(n));
        size_t mutableClass=reserve(),className=string(@"$classname"),classes=string(@"$classes"),mutableName=string(@"NSMutableDictionary");
        size_t mutableChain=reserve();container(mutableChain,0xa0,{mutableName,string(@"NSDictionary"),string(@"NSObject")});
        dictionary(mutableClass,{className,classes},{mutableName,mutableChain});
        size_t rtf=reserve(),nsData=string(@"NS.data");
        NSData *rtfBytes=[[ReviewRTFPrefix() stringByAppendingString:@"\\f0\\fs24 \\cf0 a}"] dataUsingEncoding:NSASCIIStringEncoding];
        Need(rtfBytes.length==312,9);std::string data=ReviewProfileToken("\x4f\x11\x01\x38");
        data.append(static_cast<char const *>(rtfBytes.bytes),rtfBytes.length);size_t dataValue=add(data),dataUID=uid(cls+2);
        dictionary(rtf,{nsData,string(@"$class")},{dataValue,dataUID});
        size_t dataClass=reserve(),dataName=string(@"NSMutableData"),dataChain=reserve();
        container(dataChain,0xa0,{dataName,string(@"NSData"),string(@"NSObject")});dictionary(dataClass,{className,classes},{dataName,dataChain});
        size_t attributes=reserve(),emptyKeys=array({}),emptyValues=array({}),attributesUID=uid(cls+4);
        dictionary(attributes,{nsKeys,nsObjects,string(@"$class")},{emptyKeys,emptyValues,attributesUID});
        size_t attributesClass=reserve(),attributesChain=array({string(@"NSDictionary"),string(@"NSObject")});
        dictionary(attributesClass,{className,classes},{string(@"NSDictionary"),attributesChain});
        size_t kindClass=reserve();NSString *kind=ellipse?@"AKOvalAnnotation":@"AKRectAnnotation";
        size_t kindName=string(kind),kindChain=reserve();
        container(kindChain,0xa0,{string(kind,true),string(@"AKRectangularShapeAnnotation"),string(@"AKShapeAnnotation"),
            string(@"AKStrokedAnnotation"),string(@"AKAnnotation"),string(@"NSObject")});
        dictionary(kindClass,{className,classes},{kindName,kindChain});
        semantic.insert(semantic.end(),{mutableClass,rtf,dataClass,attributes,attributesClass,kindClass});
        container(objects,0xa0,semantic);dictionary(envelope,envelopeKeys,{version,archiver,top,objects});
    }
};

void ReviewExactNumber(H value,double expected);
std::set<std::string> ReviewRawKeys(H dictionary);
// Exact measured decimal emission for the box producer's path operands.
// This is a request-only expected token constructor, not a numeric tolerance.
// Unsupported exponent spellings/precision profiles refuse rather than retry.
std::string ReviewBoxOperand(double value) {
    Need(std::isfinite(value),9);
    NSString *s=[NSString stringWithFormat:@"%.7g",value];
    NSData *ascii=[s dataUsingEncoding:NSASCIIStringEncoding];Need(ascii && ascii.length<=32,9);
    std::string result(static_cast<char const *>(ascii.bytes),ascii.length);
    Need(result.find_first_not_of("-0123456789.")==std::string::npos,9);return result;
}
void ReviewPracticalBox(H annotation,H boundIntent,ReviewArchive& reader,NSArray *objects,
                        LDUPdfSDKReviewMetadata *metadata,BOOL (^checkpoint)(void)) {
    Safe(checkpoint);Need(metadata && metadata.kind==LDUPdfSDKReviewMetadataKindBoxGeometry,9);
    const bool ellipse=ReviewStringEqual(metadata.shapeKind,@"ellipse");
    Need(ellipse || ReviewStringEqual(metadata.shapeKind,@"rectangle"),9);
    auto points=metadata.shapePoints;Need(points.count>=4 && points.count<=512 && points.count%2==0,9);
    double left=points[0].doubleValue,right=left,bottom=points[1].doubleValue,top=bottom;
    for(NSUInteger i=0;i<points.count;i+=2) {
        left=std::min(left,points[i].doubleValue);right=std::max(right,points[i].doubleValue);
        bottom=std::min(bottom,points[i+1].doubleValue);top=std::max(top,points[i+1].doubleValue);
    }
    double stroke=metadata.shapeWidth,x=left-stroke,y=bottom-stroke,width=(right-left)+2*stroke,height=(top-bottom)+2*stroke;
    Need(right>left && top>bottom && width>0 && height>0,9);
    Need(boundIntent.isArray() && boundIntent.getArrayNItems()==4,9);
    auto numbers=[](H a,std::vector<double> const& n) {
        Need(!a.isIndirect() && a.isArray() && a.getArrayNItems()==int(n.size()),9);
        for(size_t i=0;i<n.size();++i)ReviewExactNumber(a.getArrayItem(int(i)),n[i]);
    };
    numbers(boundIntent,{x,y,x+width,y+height});
    const std::set<std::string> standard={"/BS","/C","/F","/NM","/RD","/Rect","/Subtype","/T"};
    auto all=standard;all.insert("/AP");all.insert("/AAPL:AKExtras");Need(ReviewRawKeys(annotation)==all,9);
    H extras=annotation.getKey("/AAPL:AKExtras");
    Need(!extras.isIndirect() && ReviewRawKeys(extras)==std::set<std::string>{"/AAPL:AKAnnotationObject","/AAPL:AKPDFAnnotationDictionary"},9);
    H duplicate=extras.getKey("/AAPL:AKPDFAnnotationDictionary");Need(!duplicate.isIndirect() && ReviewRawKeys(duplicate)==standard,9);
    H nm=annotation.getKey("/NM");Need(!nm.isIndirect() && nm.isString(),9);
    auto nmBytes=nm.getStringValue();NSString *publicID=[[NSString alloc] initWithBytes:nmBytes.data() length:nmBytes.size() encoding:NSASCIIStringEncoding];
    NSUUID *selectedID=[[NSUUID alloc] initWithUUIDString:publicID];
    Need(objects.count>2 && [objects[2] isKindOfClass:NSString.class],9);NSString *uuid=objects[2];
    NSUUID *privateID=[[NSUUID alloc] initWithUUIDString:uuid];
    Need(selectedID && privateID && nmBytes.size()==36 && uuid.length==36 &&
        ReviewStringEqual(publicID,selectedID.UUIDString) && ReviewStringEqual(uuid,privateID.UUIDString) && ![selectedID isEqual:privateID],9);
    auto rgba=metadata.shapeColor;Need(rgba.count==4 && rgba[3].doubleValue==1,9);
    NSString *color=[NSString stringWithFormat:@"%.6f %.6f %.6f 1.000000 kCGColorSpaceSRGB 1.000000",
        rgba[0].doubleValue,rgba[1].doubleValue,rgba[2].doubleValue];
    // The profile is exact: decimal color emission must retain the request.
    NSArray<NSString *> *components=[color componentsSeparatedByString:@" "];
    for(unsigned i=0;i<3;++i)Need(components[i].doubleValue==rgba[i].doubleValue,9);
    NSData *author=[metadata.producerAuthor dataUsingEncoding:NSUTF8StringEncoding];Need(author,9);
    std::string authorBytes(static_cast<char const *>(author.bytes),author.length);
    for(H d:{annotation,duplicate}) {
        for(auto const& key:standard)Need(!d.getKey(key).isIndirect(),9);
        Need(d.getKey("/Subtype").isNameAndEquals(ellipse?"/Circle":"/Square") &&
            d.getKey("/NM").isString() && d.getKey("/NM").getStringValue()==nmBytes &&
            d.getKey("/T").isString() && d.getKey("/T").getUTF8Value()==authorBytes &&
            d.getKey("/F").isInteger() && d.getKey("/F").getIntValue()==4,9);
        numbers(d.getKey("/Rect"),{x,y,x+width,y+height});numbers(d.getKey("/RD"),{stroke,stroke,stroke,stroke});
        numbers(d.getKey("/C"),{rgba[0].doubleValue,rgba[1].doubleValue,rgba[2].doubleValue});
        H bs=d.getKey("/BS");Need(ReviewRawKeys(bs)==std::set<std::string>{"/W"},9);ReviewExactNumber(bs.getKey("/W"),stroke);
    }
    ReviewBoxTokenPlan expected(ellipse,x,y,width,height,stroke,metadata.producerAuthor,uuid,color);
    // read() already validates framing/extents/trailer; this closes every
    // physical node, marker, representation width, alias and unused primitive.
    reader.requireMeasuredTokens(expected.tokens,expected.unused);
    H ap=annotation.getKey("/AP");Need(!ap.isIndirect() && ReviewRawKeys(ap)==std::set<std::string>{"/N"},9);
    H normal=ap.getKey("/N");Need(normal.isIndirect() && normal.isStream(),9);H form=normal.getDict();
    Need(ReviewRawKeys(form)==std::set<std::string>{"/BBox","/Filter","/Length","/Resources","/Subtype","/Type"},9);
    for(auto const& entry:form.getDictAsMap())Need(!entry.second.isIndirect(),9);
    auto encoded=Stream(normal),decoded=Stream(normal,true);
    Need(encoded.size()>0 && encoded.size()<=4096 && decoded.size()<=4096 &&
        form.getKey("/Type").isNameAndEquals("/XObject") && form.getKey("/Subtype").isNameAndEquals("/Form") &&
        form.getKey("/Filter").isNameAndEquals("/FlateDecode") && form.getKey("/Length").isInteger() &&
        form.getKey("/Length").getIntValue()==encoded.size(),9);
    numbers(form.getKey("/BBox"),{0,0,width,height});
    H resources=form.getKey("/Resources"),spaces=resources.getKey("/ColorSpace"),cs=spaces.getKey("/CS1");
    Need(!resources.isIndirect() && ReviewRawKeys(resources)==std::set<std::string>{"/ColorSpace"} &&
        !spaces.isIndirect() && ReviewRawKeys(spaces)==std::set<std::string>{"/CS1"} && !cs.isIndirect() &&
        cs.isArray() && cs.getArrayNItems()==2 && !cs.getArrayItem(0).isIndirect() && cs.getArrayItem(0).isNameAndEquals("/ICCBased"),9);
    H profile=cs.getArrayItem(1);Need(profile.isIndirect() && profile.isStream() && !profile.isSameObjectAs(normal),9);
    H icc=profile.getDict();Need(ReviewRawKeys(icc)==std::set<std::string>{"/Alternate","/Filter","/Length","/N"},9);
    for(auto const& entry:icc.getDictAsMap())Need(!entry.second.isIndirect(),9);
    Need(icc.getKey("/Alternate").isNameAndEquals("/DeviceRGB") && icc.getKey("/Filter").isNameAndEquals("/FlateDecode") &&
        icc.getKey("/N").isInteger() && icc.getKey("/N").getIntValue()==3 &&
        icc.getKey("/Length").isInteger() && icc.getKey("/Length").getIntValue()==2612,9);
    auto iccEncoded=Stream(profile),iccDecoded=Stream(profile,true);Need(iccEncoded.size()==2612 && iccDecoded.size()==3144,9);
    ReviewDigest(iccEncoded,"80e79ecf6f2fbcc7641c08a003c5a2331c0e703281d8d934be5643eaa558bbdb");
    ReviewDigest(iccDecoded,"2b3aa1645779a9e634744faf9b01e9102b0c9b88fd6deced7934df86b949af7e");
    std::vector<std::string> program;
    auto ops=[&](std::initializer_list<char const *> words){for(auto word:words)program.emplace_back(word);};
    auto nums=[&](std::initializer_list<double> values){for(double n:values)program.push_back(ReviewBoxOperand(n));};
    ops({"q","Q","q"});nums({0,0,width,height});ops({"re","W","n"});nums({stroke});ops({"w","/CS1","CS"});
    nums({rgba[0].doubleValue,rgba[1].doubleValue,rgba[2].doubleValue});ops({"SC","q"});nums({1,0,0,1,-x,-y});ops({"cm"});
    if(!ellipse) {nums({left,bottom,right-left,top-bottom});ops({"re","S"});}
    else {
        const double cx=(left+right)/2,cy=(bottom+top)/2,rx=(right-left)/2,ry=(top-bottom)/2;
        const double k=0.5522847498307936,dx=rx*k,dy=ry*k;
        nums({right,cy});ops({"m"});
        nums({right,cy+dy,cx+dx,top,cx,top});ops({"c"});
        nums({cx-dx,top,left,cy+dy,left,cy});ops({"c"});
        nums({left,cy-dy,cx-dx,bottom,cx,bottom});ops({"c"});
        nums({cx+dx,bottom,right,cy-dy,right,cy});ops({"c","h","S"});
    }
    ops({"Q","Q"});
    BufferInputSource input("selected-box-program",decoded);QPDFTokenizer lexer;lexer.allowEOF();
    for(auto const& word:program) {Safe(checkpoint);auto t=lexer.readToken(input,"selected-box-program",false,4096);
        Need(t.getType()!=QPDFTokenizer::tt_bad && t.getType()!=QPDFTokenizer::tt_eof && t.getRawValue()==word,9);}
    Need(lexer.readToken(input,"selected-box-program",false,4096).getType()==QPDFTokenizer::tt_eof,9);Safe(checkpoint);
}

void ReviewPracticalLine(H annotation,ReviewArchive& reader,NSArray *objects,LDUPdfSDKReviewMetadata *m,BOOL (^checkpoint)(void)) {
    Need(m && m.kind==LDUPdfSDKReviewMetadataKindLineGeometry && objects.count>=4,9);Safe(checkpoint);
    const bool head=ReviewStringEqual(m.shapeKind,@"arrow");Need(head || ReviewStringEqual(m.shapeKind,@"line"),9);
    NSString *uuid=objects[2],*author=m.producerAuthor;NSUUID *privateID=[[NSUUID alloc] initWithUUIDString:uuid];
    Need([uuid isKindOfClass:NSString.class] && privateID && ReviewStringEqual(uuid,privateID.UUIDString) && ReviewStringEqual(objects[3],author),9);
    H nm=annotation.getKey("/NM");Need(nm.isString() && !nm.isIndirect(),9);auto publicRaw=nm.getStringValue();NSString *publicName=[[NSString alloc] initWithBytes:publicRaw.data() length:publicRaw.size() encoding:NSASCIIStringEncoding];
    NSUUID *publicID=[[NSUUID alloc] initWithUUIDString:publicName];Need(publicID && ReviewStringEqual(publicName,publicID.UUIDString) && ![privateID isEqual:publicID],9);
    NSData *authorBytes=[author dataUsingEncoding:NSASCIIStringEncoding allowLossyConversion:NO];Need(authorBytes && authorBytes.length>0 && authorBytes.length<=128,9);
    const std::set<std::string> standard={"/BS","/C","/F","/L","/LE","/NM","/Rect","/Subtype","/T"};auto keys=standard;keys.insert("/AP");keys.insert("/AAPL:AKExtras");Need(ReviewRawKeys(annotation)==keys,9);
    for(auto const& key:standard)Need(!annotation.getKey(key).isIndirect(),9);
    Need(annotation.getKey("/T").isString() && annotation.getKey("/T").getStringValue()==std::string(static_cast<char const *>(authorBytes.bytes),authorBytes.length),9);
    H extras=annotation.getKey("/AAPL:AKExtras"),duplicate=extras.getKey("/AAPL:AKPDFAnnotationDictionary");
    Need(!extras.isIndirect() && ReviewRawKeys(extras)==std::set<std::string>{"/AAPL:AKPDFAnnotationDictionary","/AAPL:AKAnnotationObject"} && !duplicate.isIndirect() && ReviewRawKeys(duplicate)==standard,9);
    Exact match(checkpoint);for(auto const& key:standard)match.compare(duplicate.getKey(key),annotation.getKey(key));
    double x0=m.shapePoints[0].doubleValue,y0=m.shapePoints[1].doubleValue,x1=m.shapePoints[2].doubleValue,y1=m.shapePoints[3].doubleValue,w=m.shapeWidth;
    double length=std::hypot(x1-x0,y1-y0);Need(std::isfinite(length) && length>0,9);double pad=head?std::max(w,8.0):w;
    // Request min/max plus positive stroke padding is the complete two-point
    // carrier law, including a horizontal/vertical segment. No epsilon extent.
    double bx=std::min(x0,x1)-pad,by=std::min(y0,y1)-pad,bw=std::abs(x1-x0)+2*pad,bh=std::abs(y1-y0)+2*pad;
    auto numbers=[&](H a,std::vector<double> const& values){Need(!a.isIndirect() && a.isArray() && a.getArrayNItems()==values.size(),9);for(size_t i=0;i<values.size();++i)ReviewExactNumber(a.getArrayItem(int(i)),values[i]);};
    numbers(annotation.getKey("/L"),{x0,y0,x1,y1});numbers(annotation.getKey("/Rect"),{bx,by,bx+bw,by+bh});
    numbers(annotation.getKey("/C"),{m.shapeColor[0].doubleValue,m.shapeColor[1].doubleValue,m.shapeColor[2].doubleValue});
    H bs=annotation.getKey("/BS"),ends=annotation.getKey("/LE");Need(ReviewRawKeys(bs)==std::set<std::string>{"/W"},9);ReviewExactNumber(bs.getKey("/W"),w);
    Need(annotation.getKey("/F").isInteger() && annotation.getKey("/F").getIntValue()==4 && annotation.getKey("/Subtype").isNameAndEquals("/Line") &&
        ends.isArray() && ends.getArrayNItems()==2 && !ends.getArrayItem(0).isIndirect() && !ends.getArrayItem(1).isIndirect() &&
        ends.getArrayItem(0).isNameAndEquals("/None") && ends.getArrayItem(1).isNameAndEquals(head?"/OpenArrow":"/None"),9);
    std::string typing=[[ReviewRTFPrefix() stringByAppendingString:@"\\f0\\fs24 \\cf0 a}"] UTF8String];
    auto R=[](auto const& literal){return ReviewProfileToken(literal);};auto S=[](NSString *literal){return ReviewProfileASCII(literal);};
    std::vector<std::string> tokens={
        /*0*/ R("\xd4\x01\x02\x03\x04\x05\x06\x07\x0a"),        /*1*/ S(@"$version"),        /*2*/ S(@"$archiver"),
        /*3*/ S(@"$top"),        /*4*/ S(@"$objects"),        /*5*/ R("\x12\x00\x01\x86\xa0"),
        /*6*/ S(@"NSKeyedArchiver"),        /*7*/ R("\xd1\x08\x09"),        /*8*/ S(@"root"),
        /*9*/ R("\x80\x01"),        /*10*/ R("\xaf\x10\x15\x0b\x0c\x42\x43\x44\x45\x4f\x50\x51\x52\x59\x61\x62\x63\x6b\x6c\x6d\x71\x75\x79\x7b"),        /*11*/ S(@"$null"),
        /*12*/ R("\xdf\x10\x1c\x0d\x0e\x0f\x10\x11\x12\x13\x14\x15\x16\x17\x18\x19\x1a\x1b\x1c\x1d\x1e\x1f\x20\x21\x22\x23\x24\x25\x26\x27\x28\x29\x2a\x2b\x2a\x2d\x2e\x2f\x30\x31\x2a\x33\x2d\x34\x2f\x2d\x36\x2a\x38\x2d\x39\x2a\x29\x2a\x2f\x3e\x3f\x40\x41"),        /*13*/ S(@"shouldUsePlaceholderText"),        /*14*/ S(@"textIsFixedHeight"),
        /*15*/ S(@"endPoint"),        /*16*/ S(@"textIsFixedWidth"),        /*17*/ S(@"originalExifOrientation"),
        /*18*/ S(@"originalModelBaseScaleFactor"),        /*19*/ S(@"foregroundColorSDR"),        /*20*/ S(@"typingAttributesRTF"),
        /*21*/ S(@"akVers"),        /*22*/ S(@"AKIsFormFieldKey"),        /*23*/ S(@"$class"),
        /*24*/ S(@"arrowHeadStyle"),        /*25*/ S(@"strokeWidth"),        /*26*/ S(@"fillColorString"),
        /*27*/ S(@"brushStyle"),        /*28*/ S(@"akPlat"),        /*29*/ S(@"textIsClipped"),
        /*30*/ S(@"strokeColorString"),        /*31*/ S(@"formContentType"),        /*32*/ S(@"UUID"),
        /*33*/ S(@"hasShadow"),        /*34*/ S(@"editsDisableAppearanceOverride"),        /*35*/ S(@"dashed"),
        /*36*/ S(@"customPlaceholderText"),        /*37*/ S(@"typingAttributes"),        /*38*/ S(@"startPoint"),
        /*39*/ S(@"midPoint"),        /*40*/ S(@"author"),        /*41*/ R("\x09"),
        /*42*/ R("\x08"),        /*43*/ R("\x80\x0a"),        /*44*/ R("\x08"),
        /*45*/ R("\x10\x00"),        /*46*/ R("\x23\x00\x00\x00\x00\x00\x00\x00\x00"),        /*47*/ R("\x80\x00"),
        /*48*/ R("\x80\x10"),        /*49*/ R("\x10\x02"),        /*50*/ R("\x08"),
        /*51*/ R("\x80\x14"),        /*52*/ R("\x23\x40\x00\x00\x00\x00\x00\x00\x00"),        /*53*/ R("\x80\x00"),
        /*54*/ R("\x10\x01"),        /*55*/ R("\x08"),        /*56*/ R("\x80\x04"),
        /*57*/ R("\x80\x02"),        /*58*/ R("\x08"),        /*59*/ R("\x09"),
        /*60*/ R("\x08"),        /*61*/ R("\x80\x00"),        /*62*/ R("\x80\x12"),
        /*63*/ R("\x80\x05"),        /*64*/ R("\x80\x0d"),        /*65*/ R("\x80\x03"),
        /*66*/ S(uuid),        /*67*/ S(author),        /*68*/ S(@"1.000000 0.000000 0.000000 1.000000 kCGColorSpaceSRGB 1.000000"),
        /*69*/ R("\xd3\x46\x47\x17\x48\x4b\x4e"),        /*70*/ S(@"NS.keys"),        /*71*/ S(@"NS.objects"),
        /*72*/ R("\xa2\x49\x4a"),        /*73*/ R("\x80\x06"),        /*74*/ R("\x80\x07"),
        /*75*/ R("\xa2\x4c\x4c"),        /*76*/ R("\x80\x08"),        /*77*/ R("\x80\x08"),
        /*78*/ R("\x80\x09"),        /*79*/ S(@"X"),        /*80*/ S(@"Y"),
        /*81*/ R("\x23\x40\x44\x00\x00\x00\x00\x00\x00"),        /*82*/ R("\xd2\x53\x54\x55\x56"),        /*83*/ S(@"$classname"),
        /*84*/ S(@"$classes"),        /*85*/ S(@"NSMutableDictionary"),        /*86*/ R("\xa3\x55\x57\x58"),
        /*87*/ S(@"NSDictionary"),        /*88*/ S(@"NSObject"),        /*89*/ R("\xd3\x46\x47\x17\x5a\x5d\x4e"),
        /*90*/ R("\xa2\x49\x4a"),        /*91*/ R("\x80\x06"),        /*92*/ R("\x80\x07"),
        /*93*/ R("\xa2\x5e\x5f"),        /*94*/ R("\x80\x0b"),        /*95*/ R("\x80\x0c"),
        /*96*/ R("\x80\x09"),        /*97*/ R("\x23\x40\x61\x80\x00\x00\x00\x00\x00"),        /*98*/ R("\x23\x40\x54\x00\x00\x00\x00\x00\x00"),
        /*99*/ R("\xd3\x46\x47\x17\x64\x67\x4e"),        /*100*/ R("\xa2\x49\x4a"),        /*101*/ R("\x80\x06"),
        /*102*/ R("\x80\x07"),        /*103*/ R("\xa2\x68\x69"),        /*104*/ R("\x80\x0e"),
        /*105*/ R("\x80\x0f"),        /*106*/ R("\x80\x09"),        /*107*/ R("\x23\x40\x56\x80\x00\x00\x00\x00\x00"),
        /*108*/ R("\x23\x40\x4e\x00\x00\x00\x00\x00\x00"),        /*109*/ R("\xd2\x6e\x17\x6f\x70"),        /*110*/ S(@"NS.data"),
        /*111*/ R("\x4f\x11\x01\x38")+typing,        /*112*/ R("\x80\x11"),        /*113*/ R("\xd2\x53\x54\x72\x73"),
        /*114*/ S(@"NSMutableData"),        /*115*/ R("\xa3\x72\x74\x58"),        /*116*/ S(@"NSData"),
        /*117*/ R("\xd3\x46\x47\x17\x76\x77\x78"),        /*118*/ R("\xa0"),        /*119*/ R("\xa0"),
        /*120*/ R("\x80\x13"),        /*121*/ R("\xd2\x53\x54\x57\x7a"),        /*122*/ R("\xa2\x57\x58"),
        /*123*/ R("\xd2\x53\x54\x7c\x7d"),        /*124*/ S(@"AKArrowAnnotation"),        /*125*/ R("\xa5\x7e\x7f\x80\x81\x58"),
        /*126*/ S(@"AKArrowAnnotation"),        /*127*/ S(@"AKShapeAnnotation"),        /*128*/ S(@"AKStrokedAnnotation"),
        /*129*/ S(@"AKAnnotation")
    };
    if(head){Need(tokens[12].size()==59,9);tokens[12][42]=49;}
    std::set<size_t> fresh;std::set<std::string> previous;
    for(size_t i=0;i<tokens.size();++i)if((uint8_t(tokens[i][0])>>4)==5)if(!previous.insert(tokens[i]).second)fresh.insert(i);
    std::ostringstream paint;paint.imbue(std::locale::classic());paint<<std::fixed<<std::setprecision(6)<<m.shapeColor[0].doubleValue<<" "<<m.shapeColor[1].doubleValue<<" "<<m.shapeColor[2].doubleValue<<" 1.000000 kCGColorSpaceSRGB 1.000000";
    tokens[68]=ReviewCountToken(0x50,paint.str().size())+paint.str();tokens[52]=ReviewTypedRealToken(w);
    tokens[81]=ReviewTypedRealToken(x0);tokens[97]=ReviewTypedRealToken(x1);tokens[98]=ReviewTypedRealToken(y1);tokens[107]=ReviewTypedRealToken((x0+x1)/2);tokens[108]=ReviewTypedRealToken((y0+y1)/2);
    // Expand the declared shared-start role to independent X/Y first; the
    // common expected-graph interner then predicts ALL numeric partitions.
    // This is one schema, never a candidate-chosen21/22 count union.
    for(auto& t:tokens){unsigned k=uint8_t(t[0])>>4;if(k==0xa || k==0xd){size_t count=uint8_t(t[0])&15,header=1;if(count==15){Need(uint8_t(t[1])==0x10,9);count=uint8_t(t[2]);header=3;}size_t n=count*(k==0xd?2:1);
        for(size_t j=0;j<n;++j)if(uint8_t(t[header+j])>=82)t[header+j]=char(uint8_t(t[header+j])+1);}
        if(k==8 && uint8_t(t[1])>=9)t[1]=char(uint8_t(t[1])+1);
    }
    tokens.insert(tokens.begin()+82,ReviewTypedRealToken(y0));tokens[77][1]=9;tokens[75][2]=77;
    Need((uint8_t(tokens[10][0])>>4)==0xa && uint8_t(tokens[10][2])==21,9);
    auto oldObjects=tokens[10].substr(3);oldObjects.insert(oldObjects.begin()+9,char(82));tokens[10]=ReviewCountToken(0xa0,22)+oldObjects;
    std::set<size_t> adjusted;for(size_t i:fresh)adjusted.insert(i>=82?i+1:i);
    auto expected=ReviewNormalizeTokens(std::move(tokens),adjusted,{66,67});reader.requireMeasuredTokens(expected.first,expected.second);
    // This named new-line route has proved EVERY physical token and its exact
    // request-derived unused Bool/UID inventory above. The legacy coarse16
    // check is not its authority. All reader/input/physical bounds and all
    // remaining whole AP/resource/style checks still apply; legacy routes
    // retain their unchanged requireUnusedBudget calls.
    H ap=annotation.getKey("/AP"),normal=ap.getKey("/N");Need(!ap.isIndirect() && ReviewRawKeys(ap)==std::set<std::string>{"/N"} && normal.isIndirect() && normal.isStream(),9);
    H form=normal.getDict();Need(ReviewRawKeys(form)==std::set<std::string>{"/BBox","/Filter","/Length","/Resources","/Subtype","/Type"},9);
    for(auto const& e:form.getDictAsMap())Need(!e.second.isIndirect(),9);
    Need(form.getKey("/Type").isNameAndEquals("/XObject") && form.getKey("/Subtype").isNameAndEquals("/Form") && form.getKey("/Filter").isNameAndEquals("/FlateDecode"),9);
    auto encoded=Stream(normal),program=Stream(normal,true);Need(form.getKey("/Length").isInteger() && form.getKey("/Length").getIntValue()==encoded.size(),9);
    numbers(form.getKey("/BBox"),{0,0,bw,bh});H resources=form.getKey("/Resources"),spaces=resources.getKey("/ColorSpace"),cs=spaces.getKey("/CS1");
    Need(!resources.isIndirect() && ReviewRawKeys(resources)==std::set<std::string>{"/ColorSpace"} && !spaces.isIndirect() && ReviewRawKeys(spaces)==std::set<std::string>{"/CS1"} &&
        !cs.isIndirect() && cs.isArray() && cs.getArrayNItems()==2 && !cs.getArrayItem(0).isIndirect() && cs.getArrayItem(0).isNameAndEquals("/ICCBased"),9);
    H icc=cs.getArrayItem(1);Need(icc.isIndirect() && icc.isStream() && icc.getObjGen()!=normal.getObjGen(),9);H d=icc.getDict();
    Need(ReviewRawKeys(d)==std::set<std::string>{"/Alternate","/Filter","/Length","/N"},9);for(auto const& e:d.getDictAsMap())Need(!e.second.isIndirect(),9);
    Need(d.getKey("/Alternate").isNameAndEquals("/DeviceRGB") && d.getKey("/Filter").isNameAndEquals("/FlateDecode") && d.getKey("/Length").isInteger() && d.getKey("/Length").getIntValue()==2612 && d.getKey("/N").isInteger() && d.getKey("/N").getIntValue()==3,9);
    ReviewDigest(Stream(icc),"80e79ecf6f2fbcc7641c08a003c5a2331c0e703281d8d934be5643eaa558bbdb");ReviewDigest(Stream(icc,true),"2b3aa1645779a9e634744faf9b01e9102b0c9b88fd6deced7934df86b949af7e");
    std::vector<std::string> words;auto op=[&](std::initializer_list<char const *> v){for(auto t:v)words.emplace_back(t);};auto nums=[&](std::initializer_list<double> v){for(double n:v)words.push_back(ReviewBoxOperand(n));};
    op({"q","Q","q"});nums({0,0,bw,bh});op({"re","W","n"});nums({w});op({"w"});nums({1});op({"J"});nums({1});op({"j","/CS1","CS"});nums({m.shapeColor[0].doubleValue,m.shapeColor[1].doubleValue,m.shapeColor[2].doubleValue});op({"SC","q"});nums({1,0,0,1,-bx,-by});op({"cm"});nums({x0,y0});op({"m"});nums({x1,y1});op({"l","S","Q"});
    if(head){double size=std::min(12.0,std::max(6.0,w*4)),ux=(x1-x0)/length,uy=(y1-y0)/length;op({"q"});nums({1,0,0,1,-bx,-by});op({"cm"});nums({x1-size*ux-size*uy/2,y1-size*uy+size*ux/2});op({"m"});nums({x1,y1});op({"l"});nums({x1-size*ux+size*uy/2,y1-size*uy-size*ux/2});op({"l","S","Q"});}
    op({"Q"});BufferInputSource input("practical-line",program);QPDFTokenizer lexer;lexer.allowEOF();for(auto const& word:words){Safe(checkpoint);auto t=lexer.readToken(input,"practical-line",false,4096);Need(t.getRawValue()==word,9);}Need(lexer.readToken(input,"practical-line",false,4096).getType()==QPDFTokenizer::tt_eof,9);
}

std::string ReviewTextBoxRTF(NSString *text) {
    NSData *data=[text dataUsingEncoding:NSWindowsCP1252StringEncoding allowLossyConversion:NO];Need(data,9);
    std::string s=[ReviewRTFPrefix() UTF8String];s+="\\f0\\fs24 \\cf0 ";static char const hex[]="0123456789abcdef";auto b=static_cast<uint8_t const *>(data.bytes);
    for(NSUInteger i=0;i<data.length;++i){Need(b[i]>=32 && b[i]!=127,9);if(b[i]>=128){s+="\\'";s+=hex[b[i]>>4];s+=hex[b[i]&15];}else {if(b[i]=='\\' || b[i]=='{' || b[i]=='}')s+='\\';s+=char(b[i]);}}s+='}';return s;
}
void ReviewPracticalTextBox(H annotation,ReviewArchive& reader,NSArray *objects,LDUPdfSDKReviewMetadata *m,BOOL (^checkpoint)(void)) {
    Need(m && m.kind==LDUPdfSDKReviewMetadataKindTextBox && m.fontSize==12 && objects.count>=4,9);
    NSString *uuid=objects[2],*author=m.producerAuthor;Need([uuid isKindOfClass:NSString.class] && [objects[3] isKindOfClass:NSString.class] && ReviewStringEqual(objects[3],author),9);
    NSUUID *privateID=[[NSUUID alloc] initWithUUIDString:uuid];Need(privateID && ReviewStringEqual(uuid,privateID.UUIDString),9);
    H nm=annotation.getKey("/NM");Need(!nm.isIndirect() && nm.isString(),9);auto name=nm.getStringValue();NSString *publicName=[[NSString alloc] initWithBytes:name.data() length:name.size() encoding:NSASCIIStringEncoding];NSUUID *publicID=[[NSUUID alloc] initWithUUIDString:publicName];Need(publicID && ReviewStringEqual(publicName,publicID.UUIDString) && ![privateID isEqual:publicID],9);
    const std::set<std::string> standard={"/BS","/C","/Contents","/DA","/F","/NM","/Rect","/Subtype","/T"};auto keys=standard;keys.insert("/AP");keys.insert("/AAPL:AKExtras");Need(ReviewRawKeys(annotation)==keys,9);
    for(auto const& key:standard)Need(!annotation.getKey(key).isIndirect(),9);
    NSData *ascii=[m.text dataUsingEncoding:NSASCIIStringEncoding allowLossyConversion:NO],*authorData=[author dataUsingEncoding:NSASCIIStringEncoding allowLossyConversion:NO];Need(authorData && authorData.length>0 && authorData.length<=128,9);
    std::string content;if(ascii)content.assign(static_cast<char const *>(ascii.bytes),ascii.length);else{NSData *u=[m.text dataUsingEncoding:NSUTF16BigEndianStringEncoding allowLossyConversion:NO];Need(u,9);content.assign("\xfe\xff",2);content.append(static_cast<char const *>(u.bytes),u.length);}
    Need(annotation.getKey("/Contents").isString() && annotation.getKey("/Contents").getStringValue()==content && annotation.getKey("/T").isString() && annotation.getKey("/T").getStringValue()==std::string(static_cast<char const *>(authorData.bytes),authorData.length) &&
        annotation.getKey("/Subtype").isNameAndEquals("/FreeText") && annotation.getKey("/F").isInteger() && annotation.getKey("/F").getIntValue()==4 && ReviewRawKeys(annotation.getKey("/BS")).empty(),9);
    H da=annotation.getKey("/DA"),c=annotation.getKey("/C");Need((da.isNameAndEquals("/Helvetica#2012#20Tf#200#20g") || (da.isString() && da.getStringValue()=="/Helvetica 12 Tf 0 g")) && c.isArray() && c.getArrayNItems()==1,9);ReviewExactNumber(c.getArrayItem(0),1);
    double x=m.textBounds[0].doubleValue,y=m.textBounds[1].doubleValue,w=m.textBounds[2].doubleValue,h=m.textBounds[3].doubleValue;H rect=annotation.getKey("/Rect");Need(rect.isArray() && rect.getArrayNItems()==4,9);double xy[4]={x,y,x+w,y+h};for(int i=0;i<4;++i)ReviewExactNumber(rect.getArrayItem(i),xy[i]);
    H extras=annotation.getKey("/AAPL:AKExtras"),dup=extras.getKey("/AAPL:AKPDFAnnotationDictionary");Need(!extras.isIndirect() && ReviewRawKeys(extras)==std::set<std::string>{"/AAPL:AKPDFAnnotationDictionary","/AAPL:AKAnnotationObject"} && !dup.isIndirect() && ReviewRawKeys(dup)==standard,9);
    Exact mirrored(checkpoint);for(auto const& key:standard)mirrored.compare(dup.getKey(key),annotation.getKey(key));
    std::string typing=ReviewTextBoxRTF(@"a"),annotationRTF=ReviewTextBoxRTF(m.text);
    auto R=[](auto const& literal){return ReviewProfileToken(literal);};auto S=[](NSString *literal){return ReviewProfileASCII(literal);};
        std::vector<std::string> tokens={
            /*0*/ R("\xd4\x01\x02\x03\x04\x05\x06\x07\x0a"), /*1*/ S(@"$version"), /*2*/ S(@"$archiver"),
            /*3*/ S(@"$top"), /*4*/ S(@"$objects"), /*5*/ R("\x12\x00\x01\x86\xa0"),
            /*6*/ S(@"NSKeyedArchiver"), /*7*/ R("\xd1\x08\x09"), /*8*/ S(@"root"),
            /*9*/ R("\x80\x01"), /*10*/ R("\xaf\x10\x1e\x0b\x0c\x42\x43\x44\x45\x53\x54\x55\x56\x57\x58\x59\x60\x64\x68\x6e\x6f\x77\x78\x79\x81\x82\x85\x8b\x8e\x90\x94\x97\x9f"), /*11*/ S(@"$null"),
            /*12*/ R("\xdf\x10\x1c\x0d\x0e\x0f\x10\x11\x12\x13\x14\x15\x16\x17\x18\x19\x1a\x1b\x1c\x1d\x1e\x1f\x20\x21\x22\x23\x24\x25\x26\x27\x28\x29\x2a\x2b\x2a\x2d\x2e\x2f\x2e\x30\x2a\x32\x33\x2d\x2a\x35\x36\x37\x2f\x2d\x39\x2a\x29\x2a\x2f\x3e\x3f\x40\x41"), /*13*/ S(@"shouldUsePlaceholderText"), /*14*/ S(@"textIsFixedHeight"),
            /*15*/ S(@"typingAttributesRTF"), /*16*/ S(@"textIsFixedWidth"), /*17*/ S(@"originalExifOrientation"),
            /*18*/ S(@"originalModelBaseScaleFactor"), /*19*/ S(@"foregroundColorSDR"), /*20*/ S(@"rotationAngle"),
            /*21*/ S(@"akVers"), /*22*/ S(@"AKIsFormFieldKey"), /*23*/ S(@"$class"),
            /*24*/ S(@"strokeWidth"), /*25*/ S(@"brushStyle"), /*26*/ S(@"textIsClipped"),
            /*27*/ S(@"akPlat"), /*28*/ S(@"fillColorString"), /*29*/ S(@"rectangle"),
            /*30*/ S(@"strokeColorString"), /*31*/ S(@"formContentType"), /*32*/ S(@"UUID"),
            /*33*/ S(@"hasShadow"), /*34*/ S(@"editsDisableAppearanceOverride"), /*35*/ S(@"dashed"),
            /*36*/ S(@"customPlaceholderText"), /*37*/ S(@"attributedString"), /*38*/ S(@"typingAttributes"),
            /*39*/ S(@"author"), /*40*/ S(@"annotationTextRTF"), /*41*/ R("\x09"),
            /*42*/ R("\x08"), /*43*/ R("\x80\x1b"), /*44*/ R("\x08"),
            /*45*/ R("\x10\x00"), /*46*/ R("\x23\x00\x00\x00\x00\x00\x00\x00\x00"), /*47*/ R("\x80\x00"),
            /*48*/ R("\x10\x02"), /*49*/ R("\x08"), /*50*/ R("\x80\x1d"),
            /*51*/ R("\x23\x3f\xf0\x00\x00\x00\x00\x00\x00"), /*52*/ R("\x08"), /*53*/ R("\x10\x01"),
            /*54*/ R("\x80\x04"), /*55*/ R("\x80\x05"), /*56*/ R("\x80\x00"),
            /*57*/ R("\x80\x02"), /*58*/ R("\x08"), /*59*/ R("\x09"),
            /*60*/ R("\x08"), /*61*/ R("\x80\x00"), /*62*/ R("\x80\x0f"),
            /*63*/ R("\x80\x1c"), /*64*/ R("\x80\x03"), /*65*/ R("\x80\x0d"),
            /*66*/ S(uuid), /*67*/ S(author), /*68*/ S(@"1.000000 1.000000 kCGColorSpaceGenericGrayGamma2_2 1.000000"),
            /*69*/ R("\xd3\x46\x47\x17\x48\x4d\x52"), /*70*/ S(@"NS.keys"), /*71*/ S(@"NS.objects"),
            /*72*/ R("\xa4\x49\x4a\x4b\x4c"), /*73*/ R("\x80\x06"), /*74*/ R("\x80\x07"),
            /*75*/ R("\x80\x08"), /*76*/ R("\x80\x09"), /*77*/ R("\xa4\x4e\x4f\x4f\x4f"),
            /*78*/ R("\x80\x0a"), /*79*/ R("\x80\x0b"), /*80*/ R("\x80\x0b"),
            /*81*/ R("\x80\x0b"), /*82*/ R("\x80\x0c"), /*83*/ S(@"Width"),
            /*84*/ S(@"Height"), /*85*/ S(@"Y"), /*86*/ S(@"X"),
            /*87*/ R("\x23\x40\x59\x00\x00\x00\x00\x00\x00"), /*88*/ R("\x23\x40\x44\x00\x00\x00\x00\x00\x00"), /*89*/ R("\xd2\x5a\x5b\x5c\x5d"),
            /*90*/ S(@"$classname"), /*91*/ S(@"$classes"), /*92*/ S(@"NSMutableDictionary"),
            /*93*/ R("\xa3\x5c\x5e\x5f"), /*94*/ S(@"NSDictionary"), /*95*/ S(@"NSObject"),
            /*96*/ R("\xd2\x61\x17\x62\x63"), /*97*/ S(@"NS.data"), /*98*/ R("\x4f\x11\x01\x43")+annotationRTF,
            /*99*/ R("\x80\x0e"), /*100*/ R("\xd2\x5a\x5b\x65\x66"), /*101*/ S(@"NSMutableData"),
            /*102*/ R("\xa3\x65\x67\x5f"), /*103*/ S(@"NSData"), /*104*/ R("\xd3\x69\x17\x6a\x6b\x6c\x6d"),
            /*105*/ S(@"NSString"), /*106*/ S(@"NSAttributes"), /*107*/ R("\x80\x10"),
            /*108*/ R("\x80\x1a"), /*109*/ R("\x80\x11"), /*110*/ S(@"T041 visible"),
            /*111*/ R("\xd3\x46\x47\x17\x70\x73\x76"), /*112*/ R("\xa2\x71\x72"), /*113*/ R("\x80\x12"),
            /*114*/ R("\x80\x13"), /*115*/ R("\xa2\x74\x75"), /*116*/ R("\x80\x14"),
            /*117*/ R("\x80\x17"), /*118*/ R("\x80\x19"), /*119*/ S(@"NSFont"),
            /*120*/ S(@"NSColor"), /*121*/ R("\xd4\x7a\x7b\x7c\x17\x7d\x7e\x7f\x80"), /*122*/ S(@"NSSize"),
            /*123*/ S(@"NSfFlags"), /*124*/ S(@"NSName"), /*125*/ R("\x23\x40\x28\x00\x00\x00\x00\x00\x00"),
            /*126*/ R("\x10\x10"), /*127*/ R("\x80\x15"), /*128*/ R("\x80\x16"),
            /*129*/ S(@"Helvetica"), /*130*/ R("\xd2\x5a\x5b\x83\x84"), /*131*/ S(@"NSFont"),
            /*132*/ R("\xa2\x83\x5f"), /*133*/ R("\xd3\x86\x87\x17\x88\x89\x8a"), /*134*/ S(@"NSWhite"),
            /*135*/ S(@"NSColorSpace"), /*136*/ R("\x42\x30\x00"), /*137*/ R("\x10\x03"),
            /*138*/ R("\x80\x18"), /*139*/ R("\xd2\x5a\x5b\x8c\x8d"), /*140*/ S(@"NSColor"),
            /*141*/ R("\xa2\x8c\x5f"), /*142*/ R("\xd2\x5a\x5b\x5e\x8f"), /*143*/ R("\xa2\x5e\x5f"),
            /*144*/ R("\xd2\x5a\x5b\x91\x92"), /*145*/ S(@"NSAttributedString"), /*146*/ R("\xa2\x93\x5f"),
            /*147*/ S(@"NSAttributedString"), /*148*/ R("\xd2\x61\x17\x95\x63"), /*149*/ R("\x4f\x11\x01\x38")+typing,
            /*150*/ R("\x80\x0e"), /*151*/ R("\xd3\x46\x47\x17\x98\x9b\x76"), /*152*/ R("\xa2\x72\x71"),
            /*153*/ R("\x80\x13"), /*154*/ R("\x80\x12"), /*155*/ R("\xa2\x75\x74"),
            /*156*/ R("\x80\x17"), /*157*/ R("\x80\x14"), /*158*/ R("\x80\x19"),
            /*159*/ R("\xd2\x5a\x5b\xa0\xa1"), /*160*/ S(@"AKTextBoxAnnotation"), /*161*/ R("\xa6\xa2\xa3\xa4\xa5\xa6\x5f"),
            /*162*/ S(@"AKTextBoxAnnotation"), /*163*/ S(@"AKRectangularShapeAnnotation"), /*164*/ S(@"AKShapeAnnotation"),
            /*165*/ S(@"AKStrokedAnnotation"), /*166*/ S(@"AKAnnotation")
        };
    std::set<size_t> fresh;std::set<std::string> previous;for(size_t i=0;i<tokens.size();++i)if((uint8_t(tokens[i][0])>>4)==5)if(!previous.insert(tokens[i]).second)fresh.insert(i);
    tokens[87]=ReviewTypedRealToken(w);tokens[88]=ReviewTypedRealToken(h);tokens[98]=ReviewDataToken(annotationRTF);tokens[110]=ReviewStringToken(m.text);tokens[149]=ReviewDataToken(typing);
    // Height/Y/X are separate expected roles BEFORE semantic interning. The
    // unchanged old30 template is their equal-value partition, not an admitted
    // count. Width/font size/coordinate coincidences also intern by value/type.
    for(auto& t:tokens){unsigned k=uint8_t(t[0])>>4;if(k==0xa || k==0xd){size_t count=uint8_t(t[0])&15,head=1;if(count==15){Need(uint8_t(t[1])==0x10,9);count=uint8_t(t[2]);head=3;}
        for(size_t j=0;j<count*(k==0xd?2:1);++j)if(uint8_t(t[head+j])>=89)t[head+j]=char(uint8_t(t[head+j])+2);}
        if(k==8 && uint8_t(t[1])>=12)t[1]=char(uint8_t(t[1])+2);
    }
    tokens.insert(tokens.begin()+89,ReviewTypedRealToken(y));tokens.insert(tokens.begin()+90,ReviewTypedRealToken(x));
    tokens[80][1]=12;tokens[81][1]=13;tokens[77][3]=80;tokens[77][4]=81;
    Need(uint8_t(tokens[10][2])==30,9);auto list=tokens[10].substr(3);list.insert(list.begin()+12,char(89));list.insert(list.begin()+13,char(90));tokens[10]=ReviewCountToken(0xa0,32)+list;
    std::set<size_t> adjusted;for(size_t i:fresh)adjusted.insert(i>=89?i+2:i);auto expected=ReviewNormalizeTokens(std::move(tokens),adjusted,{66,67,112,131});
    // The named practical textbox, like the named practical line, has a
    // complete request-derived physical/unused inventory proof. Combinations
    // of independently shared numeric/value roles must not borrow the legacy
    // coarse16 classifier. Unknown slots/types/aliases still fail exact tokens;
    // input, archive, physical-node and field bounds remain unchanged.
    reader.requireMeasuredTokens(expected.first,expected.second);Safe(checkpoint);
}

void ReviewAppleExtras(H annotation,H boundIntent,BOOL (^checkpoint)(void),LDUPdfSDKReviewMetadata *metadata=nullptr,SelectedFontPrograms *fonts=nullptr) {
    const bool practicalBox=metadata && metadata.kind==LDUPdfSDKReviewMetadataKindBoxGeometry;
    const bool practicalLine=metadata && metadata.kind==LDUPdfSDKReviewMetadataKindLineGeometry;
    if(practicalLine){auto e=annotation.getDictAsMap();auto f=e.find("/AAPL:AKExtras");Need(f!=e.end() && !f->second.isNull(),9);}
    if(practicalBox) {auto entries=annotation.getDictAsMap();auto e=entries.find("/AAPL:AKExtras");Need(e!=entries.end() && !e->second.isNull(),9);}
    // The expected Circle subtype has already been checked by ReviewSelected.
    const bool familyEllipse12=annotation.getKey("/Subtype").isNameAndEquals("/Circle") && ReviewFamilyEllipse12BoundIntent(boundIntent);
    if(familyEllipse12){auto entries=annotation.getDictAsMap();auto e=entries.find("/AAPL:AKExtras");Need(e!=entries.end() && !e->second.isNull(),9);}
    const bool familyRectangle11=annotation.getKey("/Subtype").isNameAndEquals("/Square") && ReviewFamilyRectangle11BoundIntent(boundIntent);
    if(familyRectangle11){auto entries=annotation.getDictAsMap();auto e=entries.find("/AAPL:AKExtras");Need(e!=entries.end() && !e->second.isNull(),9);}
    // Select only the new FIXED measured domain. This is a dispatch guard,
    // never acceptance: a split-start22 clone cannot escape to legacy22.
    // Both known22 40,80->160,140 profiles remain on their unchanged branch.
    auto sharedLineDomain=[](H a){
        if(!a.getKey("/Subtype").isNameAndEquals("/Line"))return false;
        auto same=[](H v,std::vector<int> const& n){if(!v.isArray() || v.getArrayNItems()!=int(n.size()))return false;
            for(size_t i=0;i<n.size();++i)if(!v.getArrayItem(int(i)).isNumber() || v.getArrayItem(int(i)).getNumericValue()!=n[i])return false;return true;};
        return same(a.getKey("/L"),{40,40,140,80});
    };
    const bool measuredSharedStart=sharedLineDomain(annotation);
    if(measuredSharedStart){auto entries=annotation.getDictAsMap();auto found=entries.find("/AAPL:AKExtras");Need(found!=entries.end() && !found->second.isNull(),9);}
    // hasKey/getKeys may hide explicit nulls. A present Circle wrapper must
    // enter the measured proof rather than masquerade as absent metadata.
    if(annotation.getKey("/Subtype").isNameAndEquals("/Circle")) {
        auto entries=annotation.getDictAsMap();auto found=entries.find("/AAPL:AKExtras");
        if(found!=entries.end())Need(!found->second.isNull(),9);
    }
    if(ReviewSingleLineIntent(metadata) || ReviewPracticalIntent(metadata)) {
        auto entries=annotation.getDictAsMap();auto e=entries.find("/AAPL:AKExtras");Need(e!=entries.end() && !e->second.isNull(),9);
    }
    if(!annotation.hasKey("/AAPL:AKExtras"))return;
    H extras=annotation.getKey("/AAPL:AKExtras");Need(!extras.isIndirect() && extras.isDictionary() && extras.getKeys()==std::set<std::string>{"/AAPL:AKPDFAnnotationDictionary","/AAPL:AKAnnotationObject"},9);
    H duplicate=extras.getKey("/AAPL:AKPDFAnnotationDictionary"),encoded=extras.getKey("/AAPL:AKAnnotationObject");
    Need(!duplicate.isIndirect() && duplicate.isDictionary() && encoded.isString() && !encoded.isIndirect(),9);
    const bool text=annotation.getKey("/Subtype").isNameAndEquals("/FreeText");
    const bool line=annotation.getKey("/Subtype").isNameAndEquals("/Line");
    const bool measuredSquare=annotation.getKey("/Subtype").isNameAndEquals("/Square");
    const bool measuredCircle=annotation.getKey("/Subtype").isNameAndEquals("/Circle");
    Need(text || line || measuredSquare || measuredCircle || annotation.getKey("/Subtype").isNameAndEquals("/Ink") || annotation.getKey("/Subtype").isNameAndEquals("/Stamp"),9);
    std::set<std::string> standard=annotation.getKeys();for(auto key:{"/Type","/P","/AP","/AAPL:AKExtras"})standard.erase(key);
    Need(duplicate.getKeys()==standard,9);Exact proof(checkpoint);
    for(auto const& key:standard)proof.compare(duplicate.getKey(key),annotation.getKey(key));
    auto base64=encoded.getStringValue();Need(!base64.empty() && base64.size()<=90000,2);
    NSData *encodedData=[NSData dataWithBytes:base64.data() length:base64.size()];
    NSData *binary=[[NSData alloc] initWithBase64EncodedData:encodedData options:0];Need(binary && [[binary base64EncodedDataWithOptions:0] isEqualToData:encodedData],9);
    ReviewArchive reader(binary,checkpoint);NSDictionary *archive=reader.read();
    Need([NSSet setWithArray:archive.allKeys].count==4 && archive.count==4 && [archive[@"$version"] isEqual:@100000] && [archive[@"$archiver"] isEqual:@"NSKeyedArchiver"],9);
    NSArray *objects=archive[@"$objects"];NSDictionary *top=archive[@"$top"];
    Need([objects isKindOfClass:NSArray.class],9);
    if(practicalLine){ReviewPracticalLine(annotation,reader,objects,metadata,checkpoint);return;}
    if(practicalBox){ReviewPracticalBox(annotation,boundIntent,reader,objects,metadata,checkpoint);return;}
    if(metadata && metadata.kind==LDUPdfSDKReviewMetadataKindTextBox){ReviewPracticalTextBox(annotation,reader,objects,metadata,checkpoint);return;}
    if(metadata && metadata.kind==LDUPdfSDKReviewMetadataKindPracticalText){ReviewMeasuredSingleLine36(annotation,reader,objects,metadata,checkpoint);return;}
    if(ReviewSingleLineIntent(metadata)) {
        // Size dispatch alone grants nothing. Fresh43 must close the COMPLETE
        // private/public/request/AP/font/ICC recipe; all other sizes still
        // enter unchanged36 and refuse there. No legacy/nil-author fallback.
        if(objects.count==43) {
            Need(fonts,9);
            if(ReviewStringEqual(metadata.text,@"Ada"))
                ReviewMeasuredPlainAda43(annotation,reader,objects,metadata,*fonts,checkpoint);
            else ReviewMeasuredFreshCanary43(annotation,reader,objects,metadata,*fonts,checkpoint);
        } else ReviewMeasuredSingleLine36(annotation,reader,objects,metadata,checkpoint);
        return;
    }
    // Dispatching here does not admit a count/subtype: the complete closed
    // physical/semantic + public-field + AP profile must return successfully.
    if(line && (measuredSharedStart || objects.count==21)) {
        H ends=annotation.getKey("/LE");
        // Choice only: unknown, split22 and wide-UID variants cannot fall
        // through to legacy22, regardless of class/count/private head flags.
        if(ends.isArray() && ends.getArrayNItems()==2 && ends.getArrayItem(1).isNameAndEquals("/OpenArrow"))
            ReviewMeasuredSharedStartHead21(annotation,reader,objects,checkpoint);
        else ReviewMeasuredSharedStartLine21(annotation,reader,objects,checkpoint);
        return;
    }
    if(familyRectangle11){ReviewMeasuredFamilyRectangle11_AKRect19_116Slots_SharedXY38_SRGB3144(annotation,boundIntent,reader,objects,checkpoint);return;}
    if(familyEllipse12){ReviewMeasuredFamilyEllipse12_AKOval19_115Slots_SharedXY38_SRGB3144(annotation,boundIntent,reader,objects,checkpoint);return;}
    if(measuredCircle) {ReviewMeasuredCircle20(annotation,reader,objects,checkpoint);return;}
    if(measuredSquare || (text && objects.count==30)) {ReviewMeasuredTextBoxSquare(annotation,reader,objects,text);return;}
    Need([objects isKindOfClass:NSArray.class] && (text?(objects.count==31 || objects.count==29):line?objects.count==22:(objects.count==14 || objects.count==15)) && [objects[0] isEqual:@"$null"] && [top isKindOfClass:NSDictionary.class] && top.count==1,9);
    const bool ordinarySharedText=text && objects.count==29;
    std::set<NSUInteger> reached;
    auto finish=[&](){Need(reached.size()==objects.count,9);reader.requireUnusedBudget(ordinarySharedText);};
    auto deref=[&](id ref)->id {Need([ref isMemberOfClass:LDUPdfReviewArchiveUID.class],9);NSUInteger index=((LDUPdfReviewArchiveUID *)ref).index;Need(index<objects.count,9);reached.insert(index);return objects[index];};
    NSDictionary *root=deref(top[@"root"]);Need([root isKindOfClass:NSDictionary.class],9);
    NSSet *common=[NSSet setWithArray:@[@"shouldUsePlaceholderText",@"textIsFixedHeight",@"textIsFixedWidth",@"originalExifOrientation",@"originalModelBaseScaleFactor",@"$class",@"rotationAngle",@"akVers",@"AKIsFormFieldKey",@"textIsClipped",@"rectangle",@"akPlat",@"verticallyFlipped",@"formContentType",@"UUID",@"editsDisableAppearanceOverride",@"horizontallyFlipped",@"customPlaceholderText",@"hasShadow",@"author"]];
    NSMutableSet *allowed=[common mutableCopy];
    if(text){[allowed removeObject:@"verticallyFlipped"];[allowed removeObject:@"horizontallyFlipped"];[allowed addObjectsFromArray:@[@"typingAttributesRTF",@"foregroundColorSDR",@"strokeWidth",@"brushStyle",@"fillColorString",@"strokeColorString",@"dashed",@"attributedString",@"typingAttributes",@"annotationTextRTF"]];}
    if(line){[allowed minusSet:[NSSet setWithArray:@[@"rectangle",@"rotationAngle",@"verticallyFlipped",@"horizontallyFlipped"]]];[allowed addObjectsFromArray:@[@"startPoint",@"endPoint",@"midPoint",@"arrowHeadStyle",@"foregroundColorSDR",@"typingAttributesRTF",@"strokeWidth",@"brushStyle",@"fillColorString",@"strokeColorString",@"dashed",@"typingAttributes"]];}
    Need([[NSSet setWithArray:root.allKeys] isEqual:allowed],9);
    auto number=[&](NSString *key,double expected){id n=root[key];Need([n isKindOfClass:NSNumber.class] && std::isfinite([n doubleValue]) && [n doubleValue]==expected,9);};
    for(NSString *key in @[@"originalExifOrientation",@"originalModelBaseScaleFactor",@"AKIsFormFieldKey",@"textIsClipped",@"formContentType",@"hasShadow",@"textIsFixedHeight",@"textIsFixedWidth"])number(key,0);
    if(!line)number(@"rotationAngle",0);
    number(@"akVers",2);number(@"akPlat",1);number(@"shouldUsePlaceholderText",1);number(@"editsDisableAppearanceOverride",1);
    Need([deref(root[@"customPlaceholderText"]) isEqual:@"$null"],9);
    id uuid=deref(root[@"UUID"]);Need([uuid isKindOfClass:NSString.class] && [[NSUUID alloc] initWithUUIDString:uuid],9); // AK UUID is distinct from standard NM.
    id author=deref(root[@"author"]);Need([author isKindOfClass:NSString.class] && annotation.getKey("/T").isString() && ReviewStringEqual(author,[NSString stringWithUTF8String:annotation.getKey("/T").getUTF8Value().c_str()]),9);
    auto className=[&](id ref,NSArray *classes){id c=deref(ref);Need([c isKindOfClass:NSDictionary.class] && [c count]==2 && [c[@"$classes"] isEqual:classes] && [c[@"$classname"] isEqual:classes[0]],9);};
    className(root[@"$class"],text?@[@"AKTextBoxAnnotation",@"AKRectangularShapeAnnotation",@"AKShapeAnnotation",@"AKStrokedAnnotation",@"AKAnnotation",@"NSObject"]:line?@[@"AKArrowAnnotation",@"AKShapeAnnotation",@"AKStrokedAnnotation",@"AKAnnotation",@"NSObject"]:@[@"AKImageAnnotation",@"AKAnnotation",@"NSObject"]);
    auto pairs=[&](id ref,NSArray *classes)->NSDictionary * {id d=deref(ref);Need([d isKindOfClass:NSDictionary.class] && [d count]==3,9);className(d[@"$class"],classes);NSArray *keys=d[@"NS.keys"],*values=d[@"NS.objects"];Need([keys isKindOfClass:NSArray.class] && [values isKindOfClass:NSArray.class] && keys.count==values.count && keys.count<=4,9);NSMutableDictionary *result=[NSMutableDictionary dictionary];for(NSUInteger i=0;i<keys.count;++i){id key=deref(keys[i]);Need([key isKindOfClass:NSString.class] && !result[key],9);result[key]=deref(values[i]);}return result;};
    if(line) {
        Need(standard==std::set<std::string>{"/F","/Subtype","/T","/Rect","/L","/LE","/BS","/C","/NM"},9);
        H geometry=annotation.getKey("/L"),ends=annotation.getKey("/LE"),border=annotation.getKey("/BS"),color=annotation.getKey("/C"),rect=annotation.getKey("/Rect");
        Need(geometry.isArray() && geometry.getArrayNItems()==4 && ends.isArray() && ends.getArrayNItems()==2 && border.isDictionary() && border.getKeys()==std::set<std::string>{"/W"} && color.isArray() && color.getArrayNItems()==3,9);
        double xy[4];for(int i=0;i<4;++i){H n=geometry.getArrayItem(i);Need(n.isNumber() && std::isfinite(n.getNumericValue()) && std::abs(n.getNumericValue())<=1000000,9);xy[i]=n.getNumericValue();}
        Need(xy[0]!=xy[2] || xy[1]!=xy[3],9);
        H weight=border.getKey("/W");Need(weight.isNumber() && std::isfinite(weight.getNumericValue()) && weight.getNumericValue()>0 && weight.getNumericValue()<=64,9);double width=weight.getNumericValue();number(@"strokeWidth",width);
        id endingCode=root[@"arrowHeadStyle"];Need([endingCode isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)endingCode)!=CFBooleanGetTypeID(),9);
        const bool arrow=[endingCode doubleValue]==2;
        Need(arrow || [endingCode doubleValue]==0,9);number(@"arrowHeadStyle",arrow?2:0);
        Need(ends.getArrayItem(0).isNameAndEquals("/None") && ends.getArrayItem(1).isNameAndEquals(arrow?"/OpenArrow":"/None"),9);
        for(NSString *key in @[@"brushStyle",@"dashed"])number(key,0);
        for(NSString *key in @[@"foregroundColorSDR",@"fillColorString"])Need([deref(root[key]) isEqual:@"$null"],9);
        auto point=[&](NSString *key,double x,double y){NSDictionary *p=pairs(root[key],@[@"NSMutableDictionary",@"NSDictionary",@"NSObject"]);Need(p.count==2,9);for(NSString *axis in @[@"X",@"Y"]){id n=p[axis];Need([n isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)n)!=CFBooleanGetTypeID() && [n doubleValue]==([axis isEqual:@"X"]?x:y),9);}};
        point(@"startPoint",xy[0],xy[1]);point(@"endPoint",xy[2],xy[3]);point(@"midPoint",(xy[0]+xy[2])/2,(xy[1]+xy[3])/2);
        double padding=arrow?std::max(width,8.0):width;
        double box[4]={std::min(xy[0],xy[2])-padding,std::min(xy[1],xy[3])-padding,std::max(xy[0],xy[2])+padding,std::max(xy[1],xy[3])+padding};
        Need(rect.isArray() && rect.getArrayNItems()==4,9);for(int i=0;i<4;++i)Need(rect.getArrayItem(i).isNumber() && rect.getArrayItem(i).getNumericValue()==box[i],9);
        id stroke=deref(root[@"strokeColorString"]);Need([stroke isKindOfClass:NSString.class] && [stroke length]<=128,9);NSArray *parts=[stroke componentsSeparatedByString:@" "];
        Need(parts.count==6 && [parts[4] isEqual:@"kCGColorSpaceSRGB"],9);
        for(NSUInteger i=0;i<6;++i)if(i!=4){double n=[parts[i] doubleValue];Need(std::isfinite(n) && n>=0 && n<=1 && ReviewStringEqual(parts[i],[NSString stringWithFormat:@"%.6f",n]),9);
            if(i<3){H expected=color.getArrayItem(int(i));Need(expected.isNumber() && expected.getNumericValue()==n,9);}else Need(n==1,9);}
        NSDictionary *typing=pairs(root[@"typingAttributes"],@[@"NSDictionary",@"NSObject"]);Need(typing.count==0,9);
        NSDictionary *rtf=deref(root[@"typingAttributesRTF"]);Need([rtf isKindOfClass:NSDictionary.class] && rtf.count==2,9);className(rtf[@"$class"],@[@"NSMutableData",@"NSData",@"NSObject"]);
        NSString *expected=[ReviewRTFPrefix() stringByAppendingString:@"\\f0\\fs24 \\cf0 a}"];Need([rtf[@"NS.data"] isEqual:[expected dataUsingEncoding:NSASCIIStringEncoding]],9);
        finish();return;
    }
    NSDictionary *rectangle=pairs(root[@"rectangle"],@[@"NSMutableDictionary",@"NSDictionary",@"NSObject"]);Need(rectangle.count==4,9);
    H box=annotation.getKey("/Rect");double rect[4];for(int i=0;i<4;++i){Need(box.getArrayItem(i).isNumber(),9);rect[i]=box.getArrayItem(i).getNumericValue();}
    NSArray *names=@[@"X",@"Y",@"Width",@"Height"];double desired[4]={rect[0],rect[1],rect[2]-rect[0],rect[3]-rect[1]};
    for(int i=0;i<4;++i){id n=rectangle[names[i]];Need([n isKindOfClass:NSNumber.class] && [n doubleValue]==desired[i],9);}
    if(ordinarySharedText) {
        // Exact measured sharing shape: Height, X and Y are the SAME semantic
        // numeric entry; Width is a distinct entry. Merely having 29 objects is
        // insufficient, and every remaining class/text/RTF edge closes below.
        NSDictionary *record=deref(root[@"rectangle"]);NSArray *keys=record[@"NS.keys"],*refs=record[@"NS.objects"];
        NSMutableDictionary *ids=[NSMutableDictionary dictionary];
        for(NSUInteger i=0;i<keys.count;++i){id name=deref(keys[i]),ref=refs[i];Need([ref isMemberOfClass:LDUPdfReviewArchiveUID.class],9);ids[name]=@(((LDUPdfReviewArchiveUID *)ref).index);}
        Need([ids[@"Height"] isEqual:ids[@"X"]] && [ids[@"X"] isEqual:ids[@"Y"]] && ![ids[@"Width"] isEqual:ids[@"Height"]],9);
        for(NSString *key in names)Need(CFGetTypeID((__bridge CFTypeRef)rectangle[key])!=CFBooleanGetTypeID(),9);
    }
    if(!text){number(@"verticallyFlipped",0);number(@"horizontallyFlipped",0);finish();return;}
    for(NSString *key in @[@"strokeWidth",@"brushStyle",@"dashed"])number(key,0);
    for(NSString *key in @[@"foregroundColorSDR",@"fillColorString",@"strokeColorString"])Need([deref(root[key]) isEqual:@"$null"],9);
    NSDictionary *attributed=deref(root[@"attributedString"]);Need([attributed isKindOfClass:NSDictionary.class] && attributed.count==3,9);className(attributed[@"$class"],@[@"NSAttributedString",@"NSObject"]);
    id literal=deref(attributed[@"NSString"]);Need([literal isKindOfClass:NSString.class] && annotation.getKey("/Contents").isString() && ReviewStringEqual(literal,[NSString stringWithUTF8String:annotation.getKey("/Contents").getUTF8Value().c_str()]),9);
    NSDictionary *attributes=pairs(attributed[@"NSAttributes"],@[@"NSDictionary",@"NSObject"]),*typing=pairs(root[@"typingAttributes"],@[@"NSDictionary",@"NSObject"]);Need(attributes.count==2 && [attributes isEqual:typing],9);
    NSDictionary *font=attributes[@"NSFont"],*color=attributes[@"NSColor"];Need([font isKindOfClass:NSDictionary.class] && font.count==4 && [color isKindOfClass:NSDictionary.class] && color.count==3,9);
    className(font[@"$class"],@[@"NSFont",@"NSObject"]);className(color[@"$class"],@[@"NSColor",@"NSObject"]);
    id size=font[@"NSSize"],name=deref(font[@"NSName"]);Need([name isEqual:@"Helvetica"] && [size isKindOfClass:NSNumber.class] && [size doubleValue]>=4 && [size doubleValue]<=72 && [font[@"NSfFlags"] isEqual:@16] && [color[@"NSColorSpace"] isEqual:@3] && [color[@"NSWhite"] isEqual:[NSData dataWithBytes:"0\0" length:2]],9);
    if(ordinarySharedText)Need([size doubleValue]==12,9);
    H da=annotation.getKey("/DA");NSString *wanted=[NSString stringWithFormat:@"/Helvetica#20%@#20Tf#200#20g",size];
    if(da.isString()) {
        // Already-correct STRING is distinct from the measured malformed NAME.
        // Only typed intent can select it, and the independent AP proof below
        // must still close before any new selected field is imported.
        Need(metadata && metadata.kind==LDUPdfSDKReviewMetadataKindTypedText &&
             [size doubleValue]==metadata.fontSize && ReviewStringEqual(name,metadata.fontName) &&
             ReviewStringEqual(literal,metadata.text) && !da.isIndirect() &&
             da.getStringValue()==[[NSString stringWithFormat:@"/Helvetica %@ Tf 0 g",size] UTF8String],9);
    } else Need(da.isName() && da.getName()==wanted.UTF8String,9);
    // Close the measured RTF representation too, without executing an RTF or
    // keyed-object decoder. The one captured decomposed e-acute is represented
    // by CP1252 e9 in this PRIVATE duplicate only. Standard Contents and the
    // attributed NSString above remain exact UTF-16 and are never normalized.
    auto rtfLiteral=[&](NSString *input)->NSString * {
        NSMutableString *result=[NSMutableString string];
        for(NSUInteger i=0;i<input.length;++i){unichar c=[input characterAtIndex:i];
            if(i%64==0)Safe(checkpoint);
            if(c=='e' && i+1<input.length && [input characterAtIndex:i+1]==0x301){[result appendString:@"\\'e9"];++i;}
            else {Need(c>=32 && c<=126,9);if(c=='\\' || c=='{' || c=='}')[result appendString:@"\\"];[result appendFormat:@"%C",c];}
        }return result;
    };
    NSString *prefix=ReviewRTFPrefix();
    for(NSString *key in @[@"annotationTextRTF",@"typingAttributesRTF"]){NSDictionary *rtf=deref(root[key]);Need([rtf isKindOfClass:NSDictionary.class] && rtf.count==2 && [rtf[@"NS.data"] isKindOfClass:NSData.class],9);className(rtf[@"$class"],@[@"NSMutableData",@"NSData",@"NSObject"]);
        NSString *body=[key isEqual:@"annotationTextRTF"]?rtfLiteral(literal):@"a";
        NSString *expected=[prefix stringByAppendingFormat:@"\\f0\\fs%@ \\cf0 %@}",@([size doubleValue]*2),body];
        Need([rtf[@"NS.data"] isEqual:[expected dataUsingEncoding:NSASCIIStringEncoding]],9);
    }
    finish();
}
H ReviewSelected(QPDF& generated,std::vector<QPDFPageObjectHelper>& nextPages,int pageIndex,
                 NSString *identity,NSString *subtype,H bounds,BOOL (^checkpoint)(void),SelectedFontPrograms *fonts=nullptr,LDUPdfSDKReviewMetadata *metadata=nullptr) {
    Need(ReviewSubtype(subtype));ReviewIdentity(identity);
    auto all=Annotations(nextPages[pageIndex].getObjectHandle()).getArrayAsVector();Need(!all.empty(),9);
    H a=all.back();Need(a.isIndirect() && a.isDictionary(),9);
    if(a.hasKey("/Type"))Need(a.getKey("/Type").isNameAndEquals("/Annot"),9);
    Need(a.getKey("/Subtype").isNameAndEquals("/"+std::string(subtype.UTF8String)),9);
    Need(a.getKey("/NM").isString() && a.getKey("/NM").getUTF8Value()==identity.UTF8String,9);
    H box=a.getKey("/Rect");Need(box.isArray() && box.getArrayNItems()==4,9);
    for(int i=0;i<4;++i)Need(box.getArrayItem(i).isNumber() && box.getArrayItem(i).getNumericValue()==bounds.getArrayItem(i).getNumericValue(),9);
    H flags=a.getKey("/F");Need(flags.isInteger(),9);auto f=flags.getIntValue();
    Need(f>=0 && f<=1023 && (f&4)!=0 && (f&(1|2|32|64|128|512))==0,9);
    if([subtype isEqual:@"PolyLine"] || [subtype isEqual:@"Polygon"]) {
        H vertices=a.getKey("/Vertices");Need(vertices.isArray() && vertices.getArrayNItems()>=([subtype isEqual:@"Polygon"]?6:4) && vertices.getArrayNItems()<=512 && vertices.getArrayNItems()%2==0,9);
        for(H n:vertices.getArrayAsVector())Need(n.isNumber() && std::isfinite(n.getNumericValue()) && std::abs(n.getNumericValue())<=1000000,9);
        if(a.hasKey("/LE")){H ends=a.getKey("/LE");Need(ends.isArray() && ends.getArrayNItems()==2,9);for(H e:ends.getArrayAsVector())Need(e.isNameAndEquals("/None") || e.isNameAndEquals("/OpenArrow"),9);}
    }
    ReviewAppleExtras(a,bounds,checkpoint,metadata,fonts);
    static const std::set<std::string> keys={"/Type","/Subtype","/Rect","/NM","/P","/F","/AP","/AS","/Contents","/T","/M","/CreationDate","/C","/IC","/CA","/Border","/BS","/BE","/QuadPoints","/InkList","/L","/LE","/Vertices","/IT","/CL","/DA","/DS","/Q","/RD","/Name","/Open","/RC","/Rotate","/Cap","/AAPL:AKExtras"};
    if(a.hasKey("/P"))Need(a.getKey("/P").isSameObjectAs(nextPages[pageIndex].getObjectHandle()),9);
    if(metadata)for(auto const& entry:a.getDictAsMap())Need(keys.count(entry.first) && !entry.second.isNull(),9);
    H ap=a.getKey("/AP");Need(ap.isDictionary() && ap.getKeys()==std::set<std::string>{"/N"} && ap.getKey("/N").isStream(),9);
    ReviewClosure closure(checkpoint,nextPages,fonts);
    for(auto const& key:a.getKeys()){Need(keys.count(key),9);if(key!="/P" && key!="/AP" && key!="/AAPL:AKExtras")closure.visit(a.getKey(key),0,key);}
    closure.visit(ap.getKey("/N"),0,"/N");
    if(fonts)Need(fonts->used.size()==fonts->bytes.size(),9); // no unrelated malformed stream exemption
    ReviewFontBoundary(generated,"selected-closure",fonts);
    H copy=a.shallowCopy();copy.removeKey("/P");copy.removeKey("/AAPL:AKExtras");
    ReviewFontBoundary(generated,"selected-shallow-copy",fonts);
    // Keep the closed font-bearing root direct: allocating in generated can
    // resolve its otherwise opaque FontFile2. Only CopyReview's destination
    // graph, containing the exact extracted bytes, receives a new indirect root.
    H detached=(fonts && !fonts->bytes.empty())?copy:generated.makeIndirectObject(copy);
    ReviewFontBoundary(generated,"selected-detached-object",fonts);return detached;
}
// New-selected fields only. These facts never come from the candidate and
// cannot be changed between observe and apply. Nil retains legacy exact import.
bool ReviewOrdinaryIntent(LDUPdfSDKReviewMetadata *m) {
    return m && m.kind==LDUPdfSDKReviewMetadataKindOrdinaryText;
}
bool ReviewCalloutIntent(LDUPdfSDKReviewMetadata *metadata) {
    return ReviewOrdinaryIntent(metadata) && ReviewStringEqual(metadata.ordinaryKind,@"callout");
}
int ReviewFormsSignatureRotation(LDUPdfSDKReviewMetadata *metadata) {
    if(!metadata || metadata.kind!=LDUPdfSDKReviewMetadataKindPracticalText || metadata.glyphLayout.count==metadata.text.length*8)return 0;
    Need(metadata.glyphLayout.count==metadata.text.length*8+1,9);
    id operand=metadata.glyphLayout.lastObject;
    Need([operand isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)operand)!=CFBooleanGetTypeID(),9);
    double value=[operand doubleValue];Need(value==90 || value==180 || value==270,9);
    return static_cast<int>(value);
}
void ReviewMetadata(LDUPdfSDKReviewMetadata *m,NSString *subtype) {
    if(!m)return;
    Need([m isMemberOfClass:LDUPdfSDKReviewMetadata.class],9);
    if(ReviewOrdinaryIntent(m)) {
        const bool callout=ReviewStringEqual(m.ordinaryKind,@"callout");
        Need([subtype isEqual:@"FreeText"] && (callout || ReviewStringEqual(m.ordinaryKind,@"freeText") || ReviewStringEqual(m.ordinaryKind,@"textBox")) &&
             ReviewStringEqual(m.fontName,@"Helvetica") && m.fontSize==12 && m.text.length>0 && m.text.length<=1024 &&
             m.producerAuthor.length>0 && [m.producerAuthor lengthOfBytesUsingEncoding:NSUTF8StringEncoding]<=256 && m.trustedTables.count==13 &&
             m.glyphLayout.count==2*m.text.length && (callout?(m.callout.count==4 || m.callout.count==6):m.callout.count==0),9);
        (void)ReviewBounds(m.textBounds);
        bool visible=false;
        for(NSUInteger index=0;index<m.text.length;++index){
            auto code=[m.text characterAtIndex:index];double glyph=m.glyphLayout[2*index+1].doubleValue;
            Need(code>=32 && code<=126 && m.glyphLayout[2*index].doubleValue==code && glyph>=1 && glyph<=65535 && glyph==std::floor(glyph),9);
            visible|=code!=32;
        }
        Need(visible,9);
        for(NSNumber *coordinate in m.callout)Need(std::isfinite(coordinate.doubleValue) && std::abs(coordinate.doubleValue)<=1e9,9);
        return;
    }
    if(ReviewPracticalIntent(m)) {
        Need(m.kind!=LDUPdfSDKReviewMetadataKindTextBox || m.fontSize==12,9);
        Need([subtype isEqual:@"FreeText"] && !m.shapeKind && !m.shapePoints && !m.shapeColor && m.shapeWidth==0 && m.opacity==0 &&
            ReviewStringEqual(m.fontName,@"Helvetica") && [m.text isKindOfClass:NSString.class] && m.text.length>0 &&
            [m.text lengthOfBytesUsingEncoding:NSUTF8StringEncoding]<=4096 && m.fontSize>0 && m.fontSize<=72 && m.fontSize==std::floor(m.fontSize) &&
            [m.producerAuthor isKindOfClass:NSString.class] && [m.producerAuthor lengthOfBytesUsingEncoding:NSUTF8StringEncoding]>0 &&
            [m.producerAuthor lengthOfBytesUsingEncoding:NSUTF8StringEncoding]<=128 &&
            [m.trustedTables isKindOfClass:NSArray.class] && m.trustedTables.count==13 &&
            [m.textBounds isKindOfClass:NSArray.class] && m.textBounds.count==4 &&
            [m.glyphLayout isKindOfClass:NSArray.class] && (m.glyphLayout.count==m.text.length*8 ||
                (m.kind==LDUPdfSDKReviewMetadataKindPracticalText && m.glyphLayout.count==m.text.length*8+1)),9);
        for(NSArray *values in @[m.textBounds,m.glyphLayout])for(id v in values)
            Need([v isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)v)!=CFBooleanGetTypeID() && std::isfinite([v doubleValue]) && std::abs([v doubleValue])<=1e9,9);
        (void)ReviewFormsSignatureRotation(m);
        Need(m.textBounds[2].doubleValue>4 && m.textBounds[3].doubleValue>4,9);
        NSData *encoded=[m.text dataUsingEncoding:NSMacOSRomanStringEncoding allowLossyConversion:NO];Need(encoded.length==m.text.length,9);
        NSString *roundTrip=[[NSString alloc] initWithData:encoded encoding:NSMacOSRomanStringEncoding];
        Need(ReviewStringEqual(roundTrip,m.text) && [m.text dataUsingEncoding:NSWindowsCP1252StringEncoding allowLossyConversion:NO],9);
        NSData *authorASCII=[m.producerAuthor dataUsingEncoding:NSASCIIStringEncoding allowLossyConversion:NO];Need(authorASCII && authorASCII.length>0 && authorASCII.length<=128,9);
        for(NSUInteger i=0;i<authorASCII.length;++i){unsigned c=static_cast<uint8_t const *>(authorASCII.bytes)[i];Need(c>=32 && c<=126,9);}
        auto codes=static_cast<uint8_t const *>(encoded.bytes);
        for(NSUInteger i=0;i<m.text.length;++i) {
            unichar u=[m.text characterAtIndex:i];Need(u>=32 && u!=127 && ![[NSCharacterSet controlCharacterSet] characterIsMember:u],9);
            auto at=i*8;double gid=m.glyphLayout[at].doubleValue;
            Need(gid>0 && gid<=65535 && gid==std::floor(gid) && m.glyphLayout[at+1].doubleValue==codes[i] &&
                m.glyphLayout[at+2].doubleValue==i && m.glyphLayout[at+3].doubleValue==i+1 &&
                m.glyphLayout[at+6].doubleValue>=0 && m.glyphLayout[at+7].doubleValue==0,9);
        }
        size_t total=0;for(id d in m.trustedTables){Need([d isKindOfClass:NSData.class] && [d length]<=1048576,9);total+=[d length];Need(total<=InputLimit,2);}return;
    }
    Need(!m.trustedTables && !m.textBounds && !m.glyphLayout,9);
    if(m.kind==LDUPdfSDKReviewMetadataKindBoxGeometry || m.kind==LDUPdfSDKReviewMetadataKindLineGeometry) {
        Need(!m.text && !m.fontName && m.fontSize==0 && m.opacity==0 &&
            [m.producerAuthor isKindOfClass:NSString.class] && [m.producerAuthor lengthOfBytesUsingEncoding:NSUTF8StringEncoding]<=256 &&
            ((m.kind==LDUPdfSDKReviewMetadataKindBoxGeometry && ((ReviewStringEqual(m.shapeKind,@"rectangle") && [subtype isEqual:@"Square"]) ||
             (ReviewStringEqual(m.shapeKind,@"ellipse") && [subtype isEqual:@"Circle"]))) ||
             (m.kind==LDUPdfSDKReviewMetadataKindLineGeometry && [subtype isEqual:@"Line"] && (ReviewStringEqual(m.shapeKind,@"line") || ReviewStringEqual(m.shapeKind,@"arrow")))) &&
            [m.shapePoints isKindOfClass:NSArray.class] && m.shapePoints.count>=4 && m.shapePoints.count<=512 && m.shapePoints.count%2==0 &&
            [m.shapeColor isKindOfClass:NSArray.class] && m.shapeColor.count==4 &&
            std::isfinite(m.shapeWidth) && m.shapeWidth>0 && m.shapeWidth<=1296,9);
        for(NSArray *values in @[m.shapePoints,m.shapeColor])for(id value in values)
            Need([value isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)value)!=CFBooleanGetTypeID() &&
                std::isfinite([value doubleValue]) && std::abs([value doubleValue])<=1e9,9);
        for(NSNumber *value in m.shapeColor)Need(value.doubleValue>=0 && value.doubleValue<=1,9);
        Need(m.shapeColor[3].doubleValue==1 && (m.kind!=LDUPdfSDKReviewMetadataKindLineGeometry || m.shapePoints.count==4),9);return;
    }
    Need(!m.shapeKind && !m.shapePoints && !m.shapeColor && m.shapeWidth==0,9);
    if(m.kind==LDUPdfSDKReviewMetadataKindInkOpacity) {
        Need([subtype isEqual:@"Ink"] && (m.opacity==1 || m.opacity==0.5) &&
             !m.text && !m.fontName && m.fontSize==0 && !m.producerAuthor,9);
    } else {
        Need(m.kind==LDUPdfSDKReviewMetadataKindTypedText && [subtype isEqual:@"FreeText"] &&
             m.opacity==0 && ReviewStringEqual(m.fontName,@"Helvetica") && m.fontSize==66 &&
             (ReviewStringEqual(m.text,@"Ada e\u0301") || ReviewStringEqual(m.text,@"Ada")),9);
    }
}
bool ReviewSameMetadata(LDUPdfSDKReviewMetadata *a,LDUPdfSDKReviewMetadata *b) {
    if(!a || !b)return !a && !b;
    if(![a isMemberOfClass:LDUPdfSDKReviewMetadata.class] || ![b isMemberOfClass:LDUPdfSDKReviewMetadata.class])return false;
    if(ReviewOrdinaryIntent(a) || ReviewOrdinaryIntent(b))return ReviewOrdinaryIntent(a) && ReviewOrdinaryIntent(b) &&
        ReviewStringEqual(a.ordinaryKind,b.ordinaryKind) && ReviewStringEqual(a.text,b.text) &&
        ReviewStringEqual(a.producerAuthor,b.producerAuthor) && [a.textBounds isEqualToArray:b.textBounds] &&
        [a.callout isEqualToArray:b.callout] && [a.glyphLayout isEqualToArray:b.glyphLayout] && [a.trustedTables isEqualToArray:b.trustedTables];
    auto scalars=[](NSArray<NSNumber *> *x,NSArray<NSNumber *> *y) {
        if(!x || !y)return !x && !y;if(x.count!=y.count)return false;
        for(NSUInteger i=0;i<x.count;++i)if(ReviewBoxTokenPlan::realToken(x[i].doubleValue)!=ReviewBoxTokenPlan::realToken(y[i].doubleValue))return false;
        return true;
    };
    return a.kind==b.kind && a.opacity==b.opacity && a.fontSize==b.fontSize &&
        scalars(a.textBounds,b.textBounds) && scalars(a.glyphLayout,b.glyphLayout) &&
        ((!a.trustedTables && !b.trustedTables) || [a.trustedTables isEqualToArray:b.trustedTables]) &&
        ReviewBoxTokenPlan::realToken(a.shapeWidth)==ReviewBoxTokenPlan::realToken(b.shapeWidth) &&
        ((!a.shapeKind && !b.shapeKind) || ReviewStringEqual(a.shapeKind,b.shapeKind)) &&
        scalars(a.shapePoints,b.shapePoints) && scalars(a.shapeColor,b.shapeColor) &&
        ((!a.text && !b.text) || ReviewStringEqual(a.text,b.text)) &&
        ((!a.fontName && !b.fontName) || ReviewStringEqual(a.fontName,b.fontName)) &&
        ((!a.producerAuthor && !b.producerAuthor) || ReviewStringEqual(a.producerAuthor,b.producerAuthor));
}
std::set<std::string> ReviewRawKeys(H dictionary) {
    Need(dictionary.isDictionary(),9);std::set<std::string> result;
    for(auto const& entry:dictionary.getDictAsMap())result.insert(entry.first);return result;
}
void ReviewExactNumber(H value,double expected) {
    Need(!value.isIndirect() && value.isNumber() && std::isfinite(value.getNumericValue()) &&
         value.unparseResolved()==H::newReal(expected,17).unparseResolved(),9);
}
int ReviewFormsPageRotation(QPDFPageObjectHelper& page) {
    H value=page.getAttribute("/Rotate",false);
    if(!value.isInteger())return 0;
    auto remainder=value.getIntValue()%360;
    return int((remainder+360)%360);
}
std::array<double,4> ReviewFormsSignatureRect(LDUPdfSDKReviewMetadata *metadata,int rotation) {
    double x=metadata.textBounds[0].doubleValue,y=metadata.textBounds[1].doubleValue;
    double width=metadata.textBounds[2].doubleValue,height=metadata.textBounds[3].doubleValue;
    if(rotation==90 || rotation==270)std::swap(width,height);
    return {x,y,x+width,y+height};
}
std::array<double,6> ReviewFormsSignatureMatrix(double width,double height,int rotation) {
    if(rotation==90)return {0,1,-1,0,height,0};
    if(rotation==180)return {-1,0,0,-1,width,height};
    Need(rotation==270,9);return {0,-1,1,0,0,width};
}
template<size_t Count> H ReviewFormsSignatureNumbers(std::array<double,Count> const& values) {
    std::vector<H> operands;operands.reserve(Count);
    for(double value:values)operands.push_back(H::newReal(value,17));
    return H::newArray(operands);
}
// Prove every actual stroke uses the sole measured GS1 alpha. q/Q restoration
// is interpreted; an unused state or a later opaque stroke cannot certify it.
void ReviewUsedInkOpacity(H normal,double expected,BOOL (^checkpoint)(void)) {
    H form=normal.getDict(),resources=form.getKey("/Resources");
    auto formKeys=ReviewRawKeys(form);Need(!formKeys.count("/Matrix"),9);
    for(auto const& entry:form.getDictAsMap())Need(!entry.second.isNull(),9);
    auto resourceKeys=ReviewRawKeys(resources);
    Need(resourceKeys==std::set<std::string>{"/ColorSpace"} ||
         resourceKeys==std::set<std::string>{"/ColorSpace","/ExtGState"},9);
    bool state=resourceKeys.count("/ExtGState");H gs;
    if(state) {
        H states=resources.getKey("/ExtGState");Need(ReviewRawKeys(states)==std::set<std::string>{"/GS1"},9);
        gs=states.getKey("/GS1");auto keys=ReviewRawKeys(gs);
        Need(keys==std::set<std::string>{"/CA"} || keys==std::set<std::string>{"/Type","/CA"},9);
        if(keys.count("/Type"))Need(gs.getKey("/Type").isNameAndEquals("/ExtGState"),9);
        ReviewExactNumber(gs.getKey("/CA"),expected);
    } else Need(expected==1,9);
    std::string program=Stream(normal,true);BufferInputSource input("selected-ink-opacity",program);
    QPDFTokenizer lexer;lexer.allowEOF();size_t count=0,uses=0,strokes=0;double alpha=1;
    std::vector<double> stack;std::vector<H> operands;
    const std::map<std::string,size_t> arity={{"q",0},{"Q",0},{"re",4},{"W",0},{"n",0},{"w",1},{"J",1},{"j",1},
        {"cm",6},{"CS",1},{"SC",3},{"gs",1},{"m",2},{"l",2},{"c",6},{"v",4},{"y",4},{"h",0},{"S",0}};
    while(true) {
        Safe(checkpoint);Need(++count<=100000,2);auto t=lexer.readToken(input,"selected-ink-opacity",false,InputLimit);
        Need(t.getType()!=QPDFTokenizer::tt_bad,9);if(t.getType()==QPDFTokenizer::tt_eof)break;
        if(t.getType()!=QPDFTokenizer::tt_word) {
            Need(t.getType()==QPDFTokenizer::tt_name || t.isInteger() || t.getType()==QPDFTokenizer::tt_real,9);
            Need(operands.size()<6,9);operands.push_back(H::parse(t.getRawValue()));continue;
        }
        std::string op=t.getValue();auto found=arity.find(op);Need(found!=arity.end() && operands.size()==found->second,9);
        if(op=="gs") {Need(state && operands[0].isNameAndEquals("/GS1"),9);alpha=expected;++uses;}
        else if(op=="CS")Need(operands[0].isNameAndEquals("/CS1"),9);
        else for(H n:operands)Need(n.isNumber() && std::isfinite(n.getNumericValue()),9);
        if(op=="q"){Need(stack.size()<32,2);stack.push_back(alpha);}
        if(op=="Q"){Need(!stack.empty(),9);alpha=stack.back();stack.pop_back();}
        if(op=="S"){Need(alpha==expected,9);++strokes;}
        operands.clear();
    }
    Need(stack.empty() && operands.empty() && strokes>0 && (!state || uses>0),9);
}
void ReviewDigest(std::string const& bytes,std::string const& expected) {
    Need(bytes.size()<=InputLimit,2);unsigned char digest[CC_SHA256_DIGEST_LENGTH];CC_SHA256(bytes.data(),CC_LONG(bytes.size()),digest);
    static const char hex[]="0123456789abcdef";std::string actual;
    for(unsigned char n:digest){actual.push_back(hex[n>>4]);actual.push_back(hex[n&15]);}Need(actual==expected,9);
}
std::string ReviewSeven(double value) {
    Need(std::isfinite(value),9);std::ostringstream out;out.imbue(std::locale::classic());out<<std::setprecision(7)<<std::defaultfloat<<value;
    std::string s=out.str();Need(s.find_first_of("eE")==std::string::npos,9);return s;
}
void ReviewUsedHelvetica(H font,H desc,H file,NSArray<NSData *> *trustedTables,NSArray<NSNumber *> *pairs,
                         SelectedFontPrograms& fonts,BOOL (^checkpoint)(void)) {
    Need(ReviewRawKeys(font)==std::set<std::string>{"/Type","/Subtype","/BaseFont","/Encoding","/FirstChar","/LastChar","/Widths","/FontDescriptor"} &&
        font.getKey("/Type").isNameAndEquals("/Font") && font.getKey("/Subtype").isNameAndEquals("/TrueType") && font.getKey("/BaseFont").isNameAndEquals("/AAAAAA+Helvetica") && font.getKey("/Encoding").isNameAndEquals("/MacRomanEncoding"),9);
    Need(ReviewRawKeys(desc)==std::set<std::string>{"/Type","/FontName","/FontFile2","/AvgWidth","/Descent","/StemH","/CapHeight","/XHeight","/StemV","/Ascent","/MaxWidth","/ItalicAngle","/Flags","/FontBBox"} &&
        desc.getKey("/Type").isNameAndEquals("/FontDescriptor") && desc.getKey("/FontName").isNameAndEquals("/AAAAAA+Helvetica"),9);
    for(auto const& e:font.getDictAsMap())if(e.first!="/FontDescriptor")Need(!e.second.isIndirect(),9);
    for(auto const& e:desc.getDictAsMap())if(e.first!="/FontFile2")Need(!e.second.isIndirect(),9);
    for(auto const& e:std::map<std::string,int>{{"/AvgWidth",441},{"/Descent",-230},{"/StemH",85},{"/CapHeight",717},{"/XHeight",523},{"/StemV",0},{"/Ascent",770},{"/MaxWidth",1500},{"/ItalicAngle",0},{"/Flags",32}}) {
        H n=desc.getKey(e.first);Need(n.isInteger() && n.getIntValue()==e.second,9);
    }
    H fb=desc.getKey("/FontBBox");Need(!fb.isIndirect() && fb.isArray() && fb.getArrayNItems()==4,9);int fs[4]={-951,-481,2396,1603};for(int i=0;i<4;++i)Need(!fb.getArrayItem(i).isIndirect() && fb.getArrayItem(i).isInteger() && fb.getArrayItem(i).getIntValue()==fs[i],9);
    auto found=fonts.bytes.find(file.getObjGen());std::string payload=found==fonts.bytes.end()?Stream(file):found->second;
    if(found==fonts.bytes.end()) {
        H d=file.getDict();Need(ReviewRawKeys(d)==std::set<std::string>{"/Length","/Length1"},9);
        for(auto const& key:{"/Length","/Length1"}){H n=d.getKey(key);Need(!n.isIndirect() && n.isInteger() && n.getIntValue()==payload.size(),9);}
    }
    auto evidence=ReviewProveTrustedSubset(payload,trustedTables,pairs,checkpoint);
    unsigned first=evidence.codeWidth.begin()->first,last=evidence.codeWidth.rbegin()->first;
    Need(font.getKey("/FirstChar").isInteger() && font.getKey("/FirstChar").getIntValue()==first && font.getKey("/LastChar").isInteger() && font.getKey("/LastChar").getIntValue()==last,9);
    H widths=font.getKey("/Widths");Need(!widths.isIndirect() && widths.isArray() && widths.getArrayNItems()==last-first+1,9);
    for(unsigned code=first;code<=last;++code){H n=widths.getArrayItem(int(code-first));auto metric=evidence.codeWidth.find(code);Need(!n.isIndirect() && n.isInteger() && n.getIntValue()==(metric==evidence.codeWidth.end()?0:metric->second),9);}
}
void ReviewPracticalAP(H selected,LDUPdfSDKReviewMetadata *m,SelectedFontPrograms& fonts,BOOL (^checkpoint)(void),int rotation=0) {
    Need(ReviewPracticalIntent(m),9);Safe(checkpoint);
    double x=m.textBounds[0].doubleValue,y=m.textBounds[1].doubleValue;
    double w=m.textBounds[2].doubleValue,h=m.textBounds[3].doubleValue;
    H rect=selected.getKey("/Rect");Need(!rect.isIndirect() && rect.isArray() && rect.getArrayNItems()==4,9);auto coordinates=ReviewFormsSignatureRect(m,rotation);
    for(int i=0;i<4;++i)ReviewExactNumber(rect.getArrayItem(i),coordinates[i]);
    H ap=selected.getKey("/AP"),normal=ap.getKey("/N");Need(!ap.isIndirect() && ReviewRawKeys(ap)==std::set<std::string>{"/N"} && normal.isIndirect() && normal.isStream(),9);
    H form=normal.getDict();std::set<std::string> formKeys={"/BBox","/Filter","/Length","/Resources","/Subtype","/Type"};
    if(rotation) {
        formKeys.insert("/Matrix");H matrix=form.getKey("/Matrix");
        Need(!matrix.isIndirect() && matrix.isArray() && matrix.getArrayNItems()==6,9);
        auto expected=ReviewFormsSignatureMatrix(w,h,rotation);
        for(int i=0;i<6;++i)ReviewExactNumber(matrix.getArrayItem(i),expected[i]);
    }
    Need(ReviewRawKeys(form)==formKeys,9);
    for(auto const& e:form.getDictAsMap())Need(!e.second.isIndirect(),9);
    Need(form.getKey("/Type").isNameAndEquals("/XObject") && form.getKey("/Subtype").isNameAndEquals("/Form") && form.getKey("/Filter").isNameAndEquals("/FlateDecode"),9);
    auto encoded=Stream(normal),program=Stream(normal,true);Need(encoded.size()>0 && encoded.size()<=1048576 && program.size()<=1048576 &&
        form.getKey("/Length").isInteger() && form.getKey("/Length").getIntValue()==encoded.size(),9);
    H box=form.getKey("/BBox");Need(!box.isIndirect() && box.isArray() && box.getArrayNItems()==4,9);double bc[4]={0,0,w,h};for(int i=0;i<4;++i)ReviewExactNumber(box.getArrayItem(i),bc[i]);
    H resources=form.getKey("/Resources"),spaces=resources.getKey("/ColorSpace"),cs=spaces.getKey("/CS1"),table=resources.getKey("/Font");
    Need(!resources.isIndirect() && ReviewRawKeys(resources)==std::set<std::string>{"/ColorSpace","/Font"} &&
        !spaces.isIndirect() && ReviewRawKeys(spaces)==std::set<std::string>{"/CS1"} && !cs.isIndirect() && cs.isArray() && cs.getArrayNItems()==2 &&
        !cs.getArrayItem(0).isIndirect() && cs.getArrayItem(0).isNameAndEquals("/ICCBased") && !table.isIndirect() && ReviewRawKeys(table)==std::set<std::string>{"/TT1"},9);
    H icc=cs.getArrayItem(1),font=table.getKey("/TT1"),desc=font.getKey("/FontDescriptor"),file=desc.getKey("/FontFile2");
    Need(icc.isIndirect() && icc.isStream() && font.isIndirect() && font.isDictionary() && desc.isIndirect() && desc.isDictionary() && file.isIndirect(),9);
    Need(std::set<QPDFObjGen>{normal.getObjGen(),icc.getObjGen(),font.getObjGen(),desc.getObjGen(),file.getObjGen()}.size()==5,9);
    H profile=icc.getDict();Need(ReviewRawKeys(profile)==std::set<std::string>{"/Alternate","/Filter","/Length","/N"},9);
    Need(profile.getKey("/N").isInteger() && profile.getKey("/N").getIntValue()==3 && profile.getKey("/Length").isInteger() && profile.getKey("/Length").getIntValue()==2612 &&
        profile.getKey("/Alternate").isNameAndEquals("/DeviceRGB") && profile.getKey("/Filter").isNameAndEquals("/FlateDecode"),9);
    for(auto const& e:profile.getDictAsMap())Need(!e.second.isIndirect(),9);
    ReviewDigest(Stream(icc),"80e79ecf6f2fbcc7641c08a003c5a2331c0e703281d8d934be5643eaa558bbdb");
    ReviewDigest(Stream(icc,true),"2b3aa1645779a9e634744faf9b01e9102b0c9b88fd6deced7934df86b949af7e");
    NSMutableArray<NSNumber *> *pairs=[NSMutableArray array];for(NSUInteger i=0;i<m.text.length*8;i+=8){[pairs addObject:m.glyphLayout[i+1]];[pairs addObject:m.glyphLayout[i]];}
    ReviewUsedHelvetica(font,desc,file,m.trustedTables,pairs,fonts,checkpoint);
#if DEBUG
    NSLog(@"T042-practical-subset-passed");
#endif
    // A whole public per-glyph skeleton, selected by immutable producer kind.
    // All text-show codes and positions come from fresh trusted request layout.
    // No TJ/kerning/coalescing guesses, candidate deltas or raster retries.
    const bool textBox=m.kind==LDUPdfSDKReviewMetadataKindTextBox;
    std::string expected="q Q q 0 0 "+ReviewSeven(w)+" "+ReviewSeven(h)+" re W n /CS1 cs ";
    if(textBox)expected+="1 1 1 sc 0 0 "+ReviewSeven(w)+" "+ReviewSeven(h)+" re f ";
    expected+="0 0 0 sc ";
    for(NSUInteger i=0;i<m.text.length*8;i+=8) {
        Safe(checkpoint);expected+="q 1 0 0 1 "+ReviewSeven(-x)+" "+ReviewSeven(-y)+" cm BT "+ReviewSeven(m.fontSize)+" 0 0 "+ReviewSeven(m.fontSize)+" "+
            ReviewSeven(m.glyphLayout[i+4].doubleValue)+" "+ReviewSeven(m.glyphLayout[i+5].doubleValue)+" Tm /TT1 1 Tf "+
            H::newString(std::string(1,char(m.glyphLayout[i+1].unsignedIntValue))).unparse()+" Tj ET Q ";
    }
    if(textBox)expected+="/CS1 CS 0 0 0 SC q 1 0 0 1 "+ReviewSeven(-x)+" "+ReviewSeven(-y)+" cm "+ReviewSeven(x+0.5)+" "+ReviewSeven(y+0.5)+" "+ReviewSeven(w-1)+" "+ReviewSeven(h-1)+" re S Q ";
    expected+="Q";BufferInputSource actualInput("practical-text-program",program),expectedInput("practical-text-expectation",expected);
    QPDFTokenizer a,e;a.allowEOF();e.allowEOF();size_t work=0;
    while(true){Safe(checkpoint);Need(++work<=100000,2);auto want=e.readToken(expectedInput,"practical-text-expectation",false,4096);auto got=a.readToken(actualInput,"practical-text-program",false,4096);
        Need(got.getType()!=QPDFTokenizer::tt_bad && got.getType()==want.getType(),9);if(want.getType()==QPDFTokenizer::tt_eof)break;
        if(want.getType()==QPDFTokenizer::tt_string)Need(got.getValue()==want.getValue(),9);else Need(got.getRawValue()==want.getRawValue(),9);
    }
#if DEBUG
    NSLog(@"T042-practical-program-passed");
#endif
}

constexpr size_t ReviewOrdinaryStreamLimit=32768;
bool ReviewOrdinaryFlate(H stream) {
    if(!stream.isIndirect() || !stream.isStream())return false;
    H dictionary=stream.getDict(),filter=dictionary.getKey("/Filter"),length=dictionary.getKey("/Length");
    return !filter.isIndirect() && filter.isNameAndEquals("/FlateDecode") && !length.isIndirect() &&
        length.isInteger() && length.getIntValue()>0 && length.getIntValue()<=ReviewOrdinaryStreamLimit &&
        !dictionary.hasKey("/F") && !dictionary.hasKey("/FFilter") && !dictionary.hasKey("/FDecodeParms") && !dictionary.hasKey("/DecodeParms");
}
std::string ReviewOrdinaryBytes(H stream) {
    if(!ReviewOrdinaryFlate(stream))return {};
    Bytes sink(ReviewOrdinaryStreamLimit);bool attempted=false;
    try {
        if(!stream.pipeStreamData(&sink,&attempted,0,qpdf_dl_generalized,true,false))return {};
    }catch(Refusal const& refusal){if(refusal.code!=2)throw;return {};}
    return std::move(sink.bytes);
}
struct ReviewOrdinaryTokens {
    using Token=QPDFTokenizer::Token;
    BufferInputSource input;
    QPDFTokenizer lexer;
    BOOL (^checkpoint)(void);
    Token token;
    size_t reads=1;
    ReviewOrdinaryTokens(std::string const& program,BOOL (^safePoint)(void)):
        input("selected-ordinary-appearance",program),checkpoint(safePoint),token([&]{
            lexer.allowEOF();Safe(safePoint);return lexer.readToken(input,"selected-ordinary-appearance",true,4096);
        }()) {}
    void next() {
        Safe(checkpoint);Need(++reads<=8192,2);token=lexer.readToken(input,"selected-ordinary-appearance",true,4096);
    }
    bool word(char const *expected) const {return token.getType()==QPDFTokenizer::tt_word && token.getValue()==expected;}
    void op(char const *expected) {Need(word(expected),9);next();}
    bool numeric() const {return token.getType()==QPDFTokenizer::tt_integer || token.getType()==QPDFTokenizer::tt_real;}
    double number(double limit, unsigned caller=__builtin_LINE()) {
        Need(numeric() && token.getRawValue().size()<=32,9);H value=H::parse(token.getRawValue());double result=value.getNumericValue();
        Need(std::isfinite(result) && std::abs(result)<=limit,9,caller);next();return result;
    }
    void exact(double expected) {Need(numeric() && token.getRawValue().size()<=32,9);ReviewExactNumber(H::parse(token.getRawValue()),expected);next();}
    std::string name() {Need(token.getType()==QPDFTokenizer::tt_name,9);auto name=H::parse(token.getRawValue()).getName();next();return name;}
};
bool ReviewOrdinaryFamily(H selected,BOOL (^checkpoint)(void)) {
    H ap=selected.getKey("/AP");if(!ap.isDictionary())return false;
    auto program=ReviewOrdinaryBytes(ap.getKey("/N"));if(program.empty())return false;
    ReviewOrdinaryTokens scan(program,checkpoint);
    auto word=[&](char const *op){if(!scan.word(op))return false;scan.next();return true;};
    auto numbers=[&](unsigned count){while(count--){if(!scan.numeric())return false;scan.next();}return true;};
    auto paintPrefix=[&](){
        if(!word("q") || !numbers(4) || !word("re") || !word("W") || !word("n") || scan.token.getType()!=QPDFTokenizer::tt_name)return false;
        scan.next();return word("cs") && numbers(1) && word("sc");
    };
    if(!word("q") || !word("Q") || !paintPrefix())return false;
    if(scan.numeric() && (!numbers(4) || !word("re") || !word("f") || !word("Q") || !paintPrefix()))return false;
    return word("q") && numbers(6) && word("cm") && scan.word("BT");
}
void ReviewOrdinaryAP(H selected,LDUPdfSDKReviewMetadata *metadata,SelectedFontPrograms& fonts,BOOL (^checkpoint)(void)) {
    const bool box=ReviewStringEqual(metadata.ordinaryKind,@"textBox"),callout=ReviewStringEqual(metadata.ordinaryKind,@"callout");
    auto keys=ReviewRawKeys(selected);for(auto optional:{"/Type","/P","/M","/CreationDate"})keys.erase(optional);
    std::set<std::string> wanted={"/AP","/BS","/Contents","/DA","/F","/NM","/Rect","/Subtype","/T"};
    if(box)wanted.insert("/C");if(callout){wanted.insert("/IT");wanted.insert("/CL");}
    Need(keys==wanted,9);
    auto text=[&](char const *key,NSString *expected){H value=selected.getKey(key);Need(!value.isIndirect() && value.isString(),9);
        auto bytes=value.getUTF8Value();Need(ReviewStringEqual([[NSString alloc] initWithBytes:bytes.data() length:bytes.size() encoding:NSUTF8StringEncoding],expected),9);};
    auto numbers=[](H array,std::vector<double> const& values){Need(!array.isIndirect() && array.isArray() && array.getArrayNItems()==values.size(),9);
        for(size_t index=0;index<values.size();++index)ReviewExactNumber(array.getArrayItem(int(index)),values[index]);};
    text("/Contents",metadata.text);text("/T",metadata.producerAuthor);
    std::vector<double> coordinates;for(NSNumber *coordinate in metadata.textBounds)coordinates.push_back(coordinate.doubleValue);
    numbers(selected.getKey("/Rect"),coordinates);
    if(callout){text("/IT",@"FreeTextCallout");coordinates.clear();for(NSNumber *coordinate in metadata.callout)coordinates.push_back(coordinate.doubleValue);numbers(selected.getKey("/CL"),coordinates);}
    H border=selected.getKey("/BS");Need(!border.isIndirect(),9);
    if(box){Need(ReviewRawKeys(border).empty(),9);numbers(selected.getKey("/C"),{1});}
    else {Need(ReviewRawKeys(border)==std::set<std::string>{"/W"},9);ReviewExactNumber(border.getKey("/W"),0);}
    double width=metadata.textBounds[2].doubleValue-metadata.textBounds[0].doubleValue;
    double height=metadata.textBounds[3].doubleValue-metadata.textBounds[1].doubleValue;
    Need(width>4 && height>4,9);
    H ap=selected.getKey("/AP");Need(!ap.isIndirect() && ReviewRawKeys(ap)==std::set<std::string>{"/N"},9);
    H normal=ap.getKey("/N");auto program=ReviewOrdinaryBytes(normal);Need(!program.empty(),9);
    H form=normal.getDict();Need(ReviewRawKeys(form)==std::set<std::string>{"/BBox","/Filter","/Length","/Resources","/Subtype","/Type"},9);
    for(auto const& entry:form.getDictAsMap())Need(!entry.second.isIndirect(),9);
    Need(form.getKey("/Type").isNameAndEquals("/XObject") && form.getKey("/Subtype").isNameAndEquals("/Form"),9);
    Need(form.getKey("/Length").getIntValue()==Stream(normal).size(),9);
    numbers(form.getKey("/BBox"),{0,0,width,height});
    ReviewOrdinaryTokens scan(program,checkpoint);
    auto rect=[&](double x,double y,double w,double h){scan.exact(x);scan.exact(y);scan.exact(w);scan.exact(h);scan.op("re");};
    auto clip=[&](double x,double y,double w,double h){rect(x,y,w,h);scan.op("W");scan.op("n");};
    scan.op("q");scan.op("Q");
    std::string boxPaint;
    if(box){scan.op("q");clip(0,0,width,height);boxPaint=scan.name();scan.op("cs");scan.exact(1);scan.op("sc");rect(0,0,width,height);scan.op("f");scan.op("Q");}
    scan.op("q");clip(2,2,width-4,height-4);auto textPaint=scan.name();scan.op("cs");scan.exact(0);scan.op("sc");
    std::string fontName,shown;
    auto show=[&](){Need(scan.token.getType()==QPDFTokenizer::tt_string,9);auto bytes=scan.token.getValue();
        Need(!bytes.empty() && bytes.size()<=metadata.text.length-shown.size(),9);shown+=bytes;scan.next();};
    while(scan.word("q")) {
        scan.op("q");
        auto axis=[&](){for(double allowed:{-1,0,1})if(scan.numeric() && scan.token.getRawValue()==std::to_string(int(allowed))){scan.next();return allowed;}Need(false,9);return 0.0;};
        double first=axis(),second=axis(),third=axis(),fourth=axis();
        Need(first*first+second*second==1 && third==-second && fourth==first,9);
        double offsetLimit=std::max(width,height)+12;
        scan.number(offsetLimit);scan.number(offsetLimit);scan.op("cm");scan.op("BT");
        // Both optional Tc and the mandatory Tm start with a number.
        // Disambiguate by the following token, not by the operand type.
        Need(scan.numeric() && scan.token.getRawValue().size()<=32,9);
        H firstOperand=H::parse(scan.token.getRawValue());scan.next();
        if(scan.word("Tc")) {
            double spacing=firstOperand.getNumericValue();
            Need(std::isfinite(spacing) && std::abs(spacing)<=1,9);
            scan.next();scan.exact(12);
        } else ReviewExactNumber(firstOperand,12);
        scan.exact(0);scan.exact(0);scan.exact(12);scan.number(offsetLimit);scan.number(offsetLimit);scan.op("Tm");
        auto usedFont=scan.name();if(fontName.empty())fontName=usedFont;Need(fontName==usedFont,9);
        scan.exact(1);scan.op("Tf");
        if(scan.token.getRawValue()=="["){
            scan.next();show();while(scan.token.getRawValue()!="]") {if(scan.numeric())scan.number(1000);show();}scan.next();scan.op("TJ");
        }else {show();scan.op("Tj");}
        scan.op("ET");scan.op("Q");
    }
    scan.op("Q");
    if(box){scan.op("q");clip(0,0,width,height);Need(scan.name()==boxPaint && boxPaint!=textPaint,9);scan.op("CS");scan.exact(0);scan.op("SC");rect(0.5,0.5,width-1,height-1);scan.op("S");scan.op("Q");}
    Need(scan.token.getType()==QPDFTokenizer::tt_eof && !fontName.empty() && shown.size()==metadata.text.length,9);
    for(size_t index=0;index<shown.size();++index)Need(static_cast<unsigned char>(shown[index])==[metadata.text characterAtIndex:index],9);
    H resources=form.getKey("/Resources");Need(ReviewRawKeys(resources)==std::set<std::string>{"/ColorSpace","/Font"},9);
    H spaces=resources.getKey("/ColorSpace"),table=resources.getKey("/Font");Need(!spaces.isIndirect() && !table.isIndirect(),9);
    std::set<std::string> paintNames={textPaint};if(box)paintNames.insert(boxPaint);
    Need(ReviewRawKeys(spaces)==paintNames && ReviewRawKeys(table)==std::set<std::string>{fontName},9);
    std::set<QPDFObjGen> distinct={normal.getObjGen()};
    auto paint=[&](std::string const& alias,char const *digest){
        H space=spaces.getKey(alias);Need(!space.isIndirect() && space.isArray() && space.getArrayNItems()==2,9);
        H kind=space.getArrayItem(0),icc=space.getArrayItem(1);Need(!kind.isIndirect() && kind.isNameAndEquals("/ICCBased"),9);
        auto decoded=ReviewOrdinaryBytes(icc);Need(!decoded.empty() && distinct.insert(icc.getObjGen()).second,9);
        H profile=icc.getDict();Need(ReviewRawKeys(profile)==std::set<std::string>{"/Alternate","/Filter","/Length","/N"},9);
        for(auto const& entry:profile.getDictAsMap())Need(!entry.second.isIndirect(),9);
        ReviewExactNumber(profile.getKey("/N"),1);Need(profile.getKey("/Alternate").isNameAndEquals("/DeviceGray") && profile.getKey("/Length").getIntValue()==Stream(icc).size(),9);
        ReviewDigest(decoded,digest);
    };
    paint(textPaint,"0ef4da994a2b833d54af2d4ecbb2c6654b7198ad9e6bd80ed86d684e54fd37d3");
    if(box)paint(boxPaint,"73d504558e7d03ef4ff2676ba62c7553ee5bd856b45da2d330e33e012ad61fb3");
    H font=table.getKey(fontName);Need(font.isIndirect() && font.isDictionary() && distinct.insert(font.getObjGen()).second,9);
    H descriptor=font.getKey("/FontDescriptor");Need(descriptor.isIndirect() && descriptor.isDictionary() && distinct.insert(descriptor.getObjGen()).second,9);
    auto edges=descriptor.getDictAsMap();auto edge=edges.find("/FontFile2");Need(edge!=edges.end() && edge->second.isIndirect(),9);
    H file=edge->second;Need(distinct.insert(file.getObjGen()).second && (fonts.bytes.count(file.getObjGen()) || file.isStream()),9);
    ReviewUsedHelvetica(font,descriptor,file,metadata.trustedTables,metadata.glyphLayout,fonts,checkpoint);
}

// Called ONLY after ReviewOrdinaryAP has proved this entire inner program,
// the actual used widths/encoding and the source-derived embedded outlines.
// Evaluate text-space displacements, then Tm, then cm in that order. The
// callout wrapper separately proves the translation into the requested Rect.
// A baseline/translation bound or an intersecting glyph bbox is insufficient:
// every actual advance and the WHOLE trusted glyph bbox must fit the clip.
// This deliberately refuses clipped glyphs/advances, including partial ones.
void ReviewCalloutTextPlacement(H selected,LDUPdfSDKReviewMetadata *metadata,BOOL (^checkpoint)(void)) {
    Need(ReviewCalloutIntent(metadata),9);
    const double width=metadata.textBounds[2].doubleValue-metadata.textBounds[0].doubleValue;
    const double height=metadata.textBounds[3].doubleValue-metadata.textBounds[1].doubleValue;
    H normal=selected.getKey("/AP").getKey("/N"),table=normal.getDict().getKey("/Resources").getKey("/Font");
    ReviewFontBytes head(metadata.trustedTables[0]),glyf(metadata.trustedTables[4]),loca(metadata.trustedTables[6]);
    const double units=head.u16(18);Need(units==2048,9); // same proved source font profile
    auto program=ReviewOrdinaryBytes(normal);Need(!program.empty(),9);
    ReviewOrdinaryTokens scan(program,checkpoint);
    scan.op("q");scan.op("Q");scan.op("q");
    scan.exact(2);scan.exact(2);scan.exact(width-4);scan.exact(height-4);scan.op("re");scan.op("W");scan.op("n");
    (void)scan.name();scan.op("cs");scan.exact(0);scan.op("sc");
    size_t index=0;bool ink=false;
    while(scan.word("q")) {
        scan.op("q");
        double a=scan.number(1),b=scan.number(1),c=scan.number(1),d=scan.number(1);
        double e=scan.number(1e9),f=scan.number(1e9);scan.op("cm");scan.op("BT");
        double first=scan.number(12),spacing=0;
        if(scan.word("Tc")){spacing=first;scan.next();scan.exact(12);}else Need(first==12,9);
        scan.exact(0);scan.exact(0);scan.exact(12);
        double tx=scan.number(1e9),ty=scan.number(1e9);scan.op("Tm");
        H font=table.getKey(scan.name()),widths=font.getKey("/Widths");
        const int firstCode=int(font.getKey("/FirstChar").getIntValue());
        scan.exact(1);scan.op("Tf");
        double cursor=0;
        auto inside=[&](double x,double y) {
            // Inner form has no Matrix; Tm scales by 12 and Tf is exactly 1.
            const double localX=a*x+c*y+e,localY=b*x+d*y+f;
            Need(std::isfinite(localX) && std::isfinite(localY) &&
                 localX>=2 && localX<=width-2 && localY>=2 && localY<=height-2,9);
        };
        auto show=[&]() {
            Need(scan.token.getType()==QPDFTokenizer::tt_string,9);
            auto bytes=scan.token.getValue();Need(!bytes.empty(),9);
            for(unsigned char code:bytes) {
                Safe(checkpoint);Need(index<metadata.text.length && code==[metadata.text characterAtIndex:index],9);
                const unsigned glyph=metadata.glyphLayout[2*index+1].unsignedIntValue;
                Need(int(code)>=firstCode && int(code)-firstCode<widths.getArrayNItems(),9);
                const double advance=widths.getArrayItem(int(code)-firstCode).getNumericValue()/1000.0+spacing;
                inside(tx+12*cursor,ty);inside(tx+12*(cursor+advance),ty);
                const size_t from=loca.u32(4*glyph),to=loca.u32(4*(glyph+1));
                Need(to>=from && to<=glyf.b.size(),9);
                if(to>from) {
                    Need(to-from>=10,9);
                    const int contours=glyf.s16(from);
                    const double left=glyf.s16(from+2),bottom=glyf.s16(from+4),right=glyf.s16(from+6),top=glyf.s16(from+8);
                    if(contours!=0) {
                        Need(contours>=-1 && left<right && bottom<top,9);
                        for(double x:{left,right})for(double y:{bottom,top})
                            inside(tx+12*(cursor+x/units),ty+12*y/units);
                        ink=true;
                    } else Need(code==32,9);
                } else Need(code==32,9);
                cursor+=advance;Need(std::isfinite(cursor),9);++index;
            }
            scan.next();
        };
        if(scan.token.getRawValue()=="[") {
            scan.next();show();
            while(scan.token.getRawValue()!="]") {
                // TJ numbers move the text cursor by -n/1000 at Tf=1,
                // BEFORE the 12x Tm and the outer cm are applied.
                if(scan.numeric())cursor-=scan.number(1000)/1000.0;
                show();
            }
            scan.next();scan.op("TJ");
        } else {show();scan.op("Tj");}
        scan.op("ET");scan.op("Q");
    }
    scan.op("Q");Need(scan.token.getType()==QPDFTokenizer::tt_eof && index==metadata.text.length && ink,9);
}

struct ReviewCalloutGeometry {
    std::vector<double> text,rect,box,insets;
    std::string program;

    explicit ReviewCalloutGeometry(LDUPdfSDKReviewMetadata *metadata) {
        for(NSNumber *coordinate in metadata.textBounds)text.push_back(coordinate.doubleValue);
        rect=text;
        std::vector<double> points;
        for(NSNumber *coordinate in metadata.callout)points.push_back(coordinate.doubleValue);
        for(size_t index=0;index<points.size();index+=2) {
            double horizontal=points[index],vertical=points[index+1];
            Need(index==0 || horizontal!=points[index-2] || vertical!=points[index-1],9);
            rect[0]=std::min(rect[0],horizontal-1);rect[1]=std::min(rect[1],vertical-1);
            rect[2]=std::max(rect[2],horizontal+1);rect[3]=std::max(rect[3],vertical+1);
        }
        box={0,0,rect[2]-rect[0],rect[3]-rect[1]};
        insets={text[0]-rect[0],rect[3]-text[3],rect[2]-text[2],text[1]-rect[1]};
        auto number=[](double value){return H::newReal(value,17).unparseResolved();};
        program="q 0 G 1 w 1 J 1 j [] 0 d";
        for(size_t index=0;index<points.size();index+=2)
            program+=" "+number(points[index]-rect[0])+" "+number(points[index+1]-rect[1])+(index==0?" m":" l");
        program+=" S Q\nq 1 0 0 1 "+number(insets[0])+" "+number(insets[3])+" cm /TextAppearance Do Q\n";
    }

    static H array(std::vector<double> const& values) {
        std::vector<H> entries;
        for(double value:values)entries.push_back(H::newReal(value,17));
        return H::newArray(entries);
    }

    static void prove(H array,std::vector<double> const& values) {
        Need(!array.isIndirect() && array.isArray() && array.getArrayNItems()==values.size(),9);
        for(size_t index=0;index<values.size();++index)ReviewExactNumber(array.getArrayItem(int(index)),values[index]);
    }
};

void ReviewAdaptCalloutAppearance(QPDF& base,H selected,LDUPdfSDKReviewMetadata *metadata) {
    auto geometry=ReviewCalloutGeometry(metadata);
    H normal=base.newStream(geometry.program),form=normal.getDict();
    form.replaceKey("/Type",H::newName("/XObject"));form.replaceKey("/Subtype",H::newName("/Form"));
    form.replaceKey("/BBox",ReviewCalloutGeometry::array(geometry.box));
    H resources=H::newDictionary(),objects=H::newDictionary(),ap=H::newDictionary();
    objects.replaceKey("/TextAppearance",selected.getKey("/AP").getKey("/N"));
    resources.replaceKey("/XObject",objects);form.replaceKey("/Resources",resources);ap.replaceKey("/N",normal);
    selected.replaceKey("/AP",ap);selected.replaceKey("/IT",H::newName("/FreeTextCallout"));
    selected.replaceKey("/Rect",ReviewCalloutGeometry::array(geometry.rect));
    selected.replaceKey("/RD",ReviewCalloutGeometry::array(geometry.insets));
}

void ReviewCalloutAP(H selected,LDUPdfSDKReviewMetadata *metadata,SelectedFontPrograms& fonts,BOOL (^checkpoint)(void)) {
    auto geometry=ReviewCalloutGeometry(metadata);
    H intent=selected.getKey("/IT"),da=selected.getKey("/DA");
    Need(!intent.isIndirect() && intent.isNameAndEquals("/FreeTextCallout") &&
         !da.isIndirect() && da.isString() && da.getStringValue()=="/Helvetica 12 Tf 0 g",9);
    ReviewCalloutGeometry::prove(selected.getKey("/Rect"),geometry.rect);
    ReviewCalloutGeometry::prove(selected.getKey("/RD"),geometry.insets);
    H ap=selected.getKey("/AP");Need(!ap.isIndirect() && ReviewRawKeys(ap)==std::set<std::string>{"/N"},9);
    H normal=ap.getKey("/N");Need(normal.isIndirect() && normal.isStream(),9);
    H form=normal.getDict();
    Need(ReviewRawKeys(form)==std::set<std::string>{"/BBox","/Length","/Resources","/Subtype","/Type"},9);
    for(auto const& entry:form.getDictAsMap())Need(!entry.second.isIndirect(),9);
    H length=form.getKey("/Length");
    Need(form.getKey("/Type").isNameAndEquals("/XObject") && form.getKey("/Subtype").isNameAndEquals("/Form") &&
         length.isInteger() && length.getIntValue()==geometry.program.size() && Stream(normal)==geometry.program,9);
    ReviewCalloutGeometry::prove(form.getKey("/BBox"),geometry.box);
    H resources=form.getKey("/Resources");
    Need(!resources.isIndirect() && ReviewRawKeys(resources)==std::set<std::string>{"/XObject"},9);
    H objects=resources.getKey("/XObject");
    Need(!objects.isIndirect() && ReviewRawKeys(objects)==std::set<std::string>{"/TextAppearance"},9);
    H textView=selected.shallowCopy(),textAP=H::newDictionary();
    textAP.replaceKey("/N",objects.getKey("/TextAppearance"));
    textView.replaceKey("/AP",textAP);textView.replaceKey("/IT",H::newString("FreeTextCallout"));
    textView.replaceKey("/Rect",ReviewCalloutGeometry::array(geometry.text));textView.removeKey("/RD");
    ReviewOrdinaryAP(textView,metadata,fonts,checkpoint);
    ReviewCalloutTextPlacement(textView,metadata,checkpoint);
}

void ReviewTypedAP(H selected,LDUPdfSDKReviewMetadata *metadata,SelectedFontPrograms& fonts,BOOL (^checkpoint)(void)) {
    // Two actual measured Helvetica-66 epochs: Ada and its combining canary.
    // The validated requested text selects the profile, never candidate facts.
    // Exact subset bytes include the glyph outlines/cmap/metrics. The complete
    // program pins glyph codes, kerning, size, clipping, matrix, paint and use.
    if(ReviewPracticalIntent(metadata)){ReviewPracticalAP(selected,metadata,fonts,checkpoint);return;}
    const bool singleLine=ReviewSingleLineIntent(metadata);
    const bool canary=ReviewStringEqual(metadata.text,@"Ada e\u0301");
    H rect=selected.getKey("/Rect");Need(rect.isArray() && rect.getArrayNItems()==4,9);double placed[4];
    for(int i=0;i<4;++i){H n=rect.getArrayItem(i);Need(n.isNumber() && std::isfinite(n.getNumericValue()),9);placed[i]=n.getNumericValue();}
    Need(placed[2]-placed[0]==200 && placed[3]-placed[1]==70,9); // no implicit AP-to-Rect font scaling
    if(singleLine)Need(placed[0]==40 && placed[1]==150 && placed[2]==240 && placed[3]==220,9);
    H ap=selected.getKey("/AP"),normal=ap.getKey("/N"),form=normal.getDict();
    auto formKeys=ReviewRawKeys(form);Need(!formKeys.count("/Matrix"),9);
    if(singleLine) {
        Need(formKeys==std::set<std::string>{"/BBox","/Filter","/Length","/Resources","/Subtype","/Type"},9);
        for(auto const& key:formKeys)Need(!form.getKey(key).isIndirect(),9);
        Need(form.getKey("/Type").isNameAndEquals("/XObject") && form.getKey("/Subtype").isNameAndEquals("/Form") &&
             form.getKey("/Filter").isNameAndEquals("/FlateDecode"),9);
        H length=form.getKey("/Length");Need(length.isInteger() && length.getIntValue()==(canary?136:113),9);
        ReviewDigest(Stream(normal),canary?"3a599e43db7c08c0c03cf3627509d46124bc84eb718f4280cdf41a254977fc45":"2386494f9e1624e3c0fc9a71681e9c4656b26ca39faf99a5b393eb53159cae12");
    }
    for(auto const& entry:form.getDictAsMap())Need(!entry.second.isNull(),9);
    H box=form.getKey("/BBox");
    Need(box.isArray() && box.getArrayNItems()==4,9);double wanted[4]={0,0,200,70};
    for(int i=0;i<4;++i)ReviewExactNumber(box.getArrayItem(i),wanted[i]);
    H resources=form.getKey("/Resources");Need(ReviewRawKeys(resources)==std::set<std::string>{"/ColorSpace","/Font"},9);
    H spaces=resources.getKey("/ColorSpace");Need(ReviewRawKeys(spaces)==std::set<std::string>{"/CS1"},9);
    H color=spaces.getKey("/CS1");Need(color.isArray() && color.getArrayNItems()==2 && color.getArrayItem(0).isNameAndEquals("/ICCBased"),9);
    H profile=color.getArrayItem(1);Need(profile.isIndirect() && profile.isStream(),9);
    if(singleLine) {
        Need(!resources.isIndirect() && !spaces.isIndirect() && !color.isIndirect() && !color.getArrayItem(0).isIndirect(),9);
        H d=profile.getDict();Need(ReviewRawKeys(d)==std::set<std::string>{"/Alternate","/Filter","/Length","/N"},9);
        for(auto const& entry:d.getDictAsMap())Need(!entry.second.isIndirect(),9);
        Need(d.getKey("/N").isInteger() && d.getKey("/N").getIntValue()==3 && d.getKey("/Length").isInteger() &&
             d.getKey("/Length").getIntValue()==2612 && d.getKey("/Alternate").isNameAndEquals("/DeviceRGB") &&
             d.getKey("/Filter").isNameAndEquals("/FlateDecode"),9);
        ReviewDigest(Stream(profile),"80e79ecf6f2fbcc7641c08a003c5a2331c0e703281d8d934be5643eaa558bbdb");
        ReviewDigest(Stream(profile,true),"2b3aa1645779a9e634744faf9b01e9102b0c9b88fd6deced7934df86b949af7e");
    } else {
        ReviewExactNumber(profile.getDict().getKey("/N"),1);Need(profile.getDict().getKey("/Alternate").isNameAndEquals("/DeviceGray"),9);
        ReviewDigest(Stream(profile,true),"0ef4da994a2b833d54af2d4ecbb2c6654b7198ad9e6bd80ed86d684e54fd37d3");
    }
    H table=resources.getKey("/Font");Need(ReviewRawKeys(table)==std::set<std::string>{"/TT1"},9);
    H font=table.getKey("/TT1"),descriptor=font.getKey("/FontDescriptor");
    if(singleLine)Need(!table.isIndirect() && !font.isSameObjectAs(profile) && !descriptor.isSameObjectAs(profile) && !font.isSameObjectAs(descriptor),9);
    Need(font.isIndirect() && font.isDictionary() && font.getKey("/Type").isNameAndEquals("/Font") &&
         font.getKey("/Subtype").isNameAndEquals("/TrueType") && font.getKey("/BaseFont").isNameAndEquals("/AAAAAA+Helvetica") &&
         font.getKey("/Encoding").isNameAndEquals("/MacRomanEncoding") && descriptor.isIndirect() && descriptor.isDictionary() &&
         descriptor.getKey("/FontName").isNameAndEquals("/AAAAAA+Helvetica"),9);
    Need(ReviewRawKeys(font)==std::set<std::string>{"/Type","/Subtype","/BaseFont","/Encoding","/FirstChar","/LastChar","/Widths","/FontDescriptor"},9);
    int first=canary?32:65,last=canary?142:100;
    ReviewExactNumber(font.getKey("/FirstChar"),first);ReviewExactNumber(font.getKey("/LastChar"),last);
    H widths=font.getKey("/Widths");Need(!widths.isIndirect() && widths.isArray() && widths.getArrayNItems()==last-first+1,9);
    for(int c=first;c<=last;++c)ReviewExactNumber(widths.getArrayItem(c-first),c==32?278:c==65?667:(c==97 || c==100 || c==142)?556:0);
    Need(ReviewRawKeys(descriptor)==std::set<std::string>{"/Type","/FontName","/FontFile2","/AvgWidth","/Descent","/StemH","/CapHeight","/XHeight","/StemV","/Ascent","/MaxWidth","/ItalicAngle","/Flags","/FontBBox"} &&
         descriptor.getKey("/Type").isNameAndEquals("/FontDescriptor"),9);
    const std::map<std::string,double> metrics={{"/AvgWidth",441},{"/Descent",-230},{"/StemH",85},{"/CapHeight",717},{"/XHeight",523},
        {"/StemV",0},{"/Ascent",770},{"/MaxWidth",1500},{"/ItalicAngle",0},{"/Flags",32}};
    for(auto const& value:metrics)ReviewExactNumber(descriptor.getKey(value.first),value.second);
    H fontBox=descriptor.getKey("/FontBBox");Need(fontBox.isArray() && fontBox.getArrayNItems()==4,9);double fb[4]={-951,-481,2396,1603};
    for(int i=0;i<4;++i)ReviewExactNumber(fontBox.getArrayItem(i),fb[i]);
    auto entries=descriptor.getDictAsMap();auto edge=entries.find("/FontFile2");Need(edge!=entries.end() && edge->second.isIndirect(),9);
    H program=edge->second;auto captured=fonts.bytes.find(program.getObjGen());
    if(singleLine) {
        Need(program.getObjGen()!=font.getObjGen() && program.getObjGen()!=descriptor.getObjGen() &&
             program.getObjGen()!=profile.getObjGen() && program.getObjGen()!=normal.getObjGen(),9);
        for(auto const& entry:font.getDictAsMap())if(entry.first!="/FontDescriptor")Need(!entry.second.isIndirect(),9);
        for(auto const& entry:descriptor.getDictAsMap())if(entry.first!="/FontFile2")Need(!entry.second.isIndirect(),9);
        Need(font.getKey("/FirstChar").isInteger() && font.getKey("/LastChar").isInteger(),9);
        for(H n:widths.getArrayAsVector())Need(!n.isIndirect() && n.isInteger(),9);
        for(auto const& value:metrics)Need(descriptor.getKey(value.first).isInteger(),9);
        for(H n:fontBox.getArrayAsVector())Need(!n.isIndirect() && n.isInteger(),9);
    }
    std::string payload=captured==fonts.bytes.end()?Stream(program):captured->second;
    Need(payload.size()==(canary?7284u:6488u),9);
    ReviewDigest(payload,canary?"e4fb53056ebe3bd360b121785c477b186fc23b497c07b0adb3660d746b04e74e":
                               "d732c70c6f2022facf2fd2bf02478f136566a4349bbbeb5dfb78899d2ddd99a7");
    const std::string prefix="q Q q 2 2 196 66 re W n /CS1 cs 0 sc q 1 0 0 1 2 68 cm BT 66 0 0 66 0 -52\nTm /TT1 1 Tf ";
    const std::string glyphs=canary?
        "[ (Ad) -0.2 (a) -0.2 ( ) ] TJ ET Q q 1 0 0 1 2 68 cm BT 66 0 0 66 135.7705 -52\nTm /TT1 1 Tf (\x8e) Tj ET Q Q":
        "[ (Ad) -0.2 (a) ] TJ ET Q Q";
    const std::string singlePrefix="q Q q 0 0 200 70 re W n /CS1 cs 0 0 0 sc q 1 0 0 1 -40 -150 cm BT 66 0 0 66 42 167.1787\nTm /TT1 1 Tf ";
    const std::string singleGlyphs=canary?
        "[ (Ad) -0.2 (a) -0.2 ( ) ] TJ ET Q q 1 0 0 1 -40 -150 cm BT 66 0 0 66 177.7705 167.1787\nTm /TT1 1 Tf (\x8e) Tj ET Q Q":
        "[ (Ad) -0.2 (a) ] TJ ET Q Q";
    // Literal program locks every used code/order, TJ/Tm/cm/clip/black paint.
    // Full font payload pins cmap/glyf/hmtx/hints, including the acute, NOT a
    // BaseFont-label certificate. Swift independently pins the request-font
    // outline/advance/cluster witness, actual containment and BOTH rasters.
    Need(Stream(normal,true)==(singleLine?singlePrefix+singleGlyphs:prefix+glyphs),9);
    Safe(checkpoint);
}
H ReviewAdaptMetadata(QPDF& generated,H selected,LDUPdfSDKReviewMetadata *metadata,
                       SelectedFontPrograms& fonts,BOOL (^checkpoint)(void)) {
    if(!metadata || metadata.kind==LDUPdfSDKReviewMetadataKindBoxGeometry || metadata.kind==LDUPdfSDKReviewMetadataKindLineGeometry)return selected;
    std::set<std::string> allowed=metadata.kind==LDUPdfSDKReviewMetadataKindInkOpacity?
        std::set<std::string>{"/Type","/Subtype","/Rect","/NM","/P","/F","/AP","/Contents","/T","/C","/CA","/BS","/Border","/M","/CreationDate","/InkList"}:
        std::set<std::string>{"/Type","/Subtype","/Rect","/NM","/P","/F","/AP","/Contents","/T","/BS","/M","/CreationDate","/DA"};
    if(ReviewSingleLineIntent(metadata) || metadata.kind==LDUPdfSDKReviewMetadataKindPracticalText)allowed.insert("/Q");
    if(metadata.kind==LDUPdfSDKReviewMetadataKindTextBox)allowed.insert("/C");
    if(ReviewOrdinaryIntent(metadata))allowed.insert({"/C","/IT","/CL"});
    for(auto const& entry:selected.getDictAsMap())Need(allowed.count(entry.first) && !entry.second.isNull(),9);
    std::string key;H after;
    if(metadata.kind==LDUPdfSDKReviewMetadataKindInkOpacity) {
        ReviewUsedInkOpacity(selected.getKey("/AP").getKey("/N"),metadata.opacity,checkpoint);
        auto entries=selected.getDictAsMap();auto ca=entries.find("/CA");
        if(ca!=entries.end()){ReviewExactNumber(ca->second,metadata.opacity);return selected;}
        if(metadata.opacity==1)return selected; // PDF's legitimate opaque default.
        key="/CA";after=H::newReal(metadata.opacity,17);
    } else if(ReviewOrdinaryIntent(metadata)) {
        ReviewOrdinaryAP(selected,metadata,fonts,checkpoint);
        key="/DA";H before=selected.getKey(key);Need(!before.isIndirect(),9);
        const std::string correct="/Helvetica 12 Tf 0 g";
        if(before.isString()){Need(before.getStringValue()==correct,9);return selected;}
        Need(before.isNameAndEquals("/Helvetica#2012#20Tf#200#20g"),9);after=H::newString(correct);
    } else {
        H contents=selected.getKey("/Contents");Need(contents.isString() && !contents.isIndirect(),9);
        auto utf8=contents.getUTF8Value();NSString *text=[[NSString alloc] initWithBytes:utf8.data() length:utf8.size() encoding:NSUTF8StringEncoding];
        Need(ReviewStringEqual(text,metadata.text),9);ReviewTypedAP(selected,metadata,fonts,checkpoint);
        key="/DA";H before=selected.getKey(key);Need(!before.isIndirect(),9);
        const std::string correct="/Helvetica "+std::to_string(ReviewPracticalIntent(metadata)?unsigned(metadata.fontSize):66)+" Tf 0 g";
        if(before.isString()){Need(before.getStringValue()==correct,9);return selected;}
        Need(before.isNameAndEquals("/Helvetica#20"+std::to_string(ReviewPracticalIntent(metadata)?unsigned(metadata.fontSize):66)+"#20Tf#200#20g"),9);after=H::newString(correct);
    }
    // Only this operation-selected new root gets one explicit typed delta.
    // Every other key and dependency is compared exactly; the general Exact
    // comparator and all original/retained annotation paths are unchanged.
    H adapted=selected.shallowCopy();adapted.replaceKey(key,after);
    auto beforeKeys=ReviewRawKeys(selected),afterKeys=ReviewRawKeys(adapted);beforeKeys.erase(key);afterKeys.erase(key);Need(beforeKeys==afterKeys,9);
    Exact unchanged(checkpoint);unchanged.opaqueSelectedFonts=!fonts.bytes.empty();
    unchanged.special=[&](H a,H b,unsigned) {
        if(!a.isIndirect() || !fonts.bytes.count(a.getObjGen()))return false;
        Need(b.isSameObjectAs(a),9);return true; // same opaque captured edge, never resolve it
    };
    unchanged.dict(selected,adapted,0,{key});
    Need(adapted.getKey(key).unparseResolved()==after.unparseResolved(),9);
    return selected.isIndirect()?generated.makeIndirectObject(adapted):adapted;
}
struct InkPoint {double x,y;};
double InkDistance(InkPoint a,InkPoint b,InkPoint c,InkPoint d) {
    auto cross=[](InkPoint p,InkPoint q,InkPoint r){return(q.x-p.x)*(r.y-p.y)-(q.y-p.y)*(r.x-p.x);};
    auto point=[](InkPoint p,InkPoint q,InkPoint r){double x=r.x-q.x,y=r.y-q.y,t=std::max(0.0,std::min(1.0,((p.x-q.x)*x+(p.y-q.y)*y)/(x*x+y*y)));return std::hypot(p.x-q.x-t*x,p.y-q.y-t*y);};
    double x=cross(a,b,c),y=cross(a,b,d),u=cross(c,d,a),v=cross(c,d,b);
    if(((x<=0 && y>=0)||(x>=0 && y<=0)) && ((u<=0 && v>=0)||(u>=0 && v<=0)) &&
       std::max(std::min(a.x,b.x),std::min(c.x,d.x))<=std::min(std::max(a.x,b.x),std::max(c.x,d.x)) &&
       std::max(std::min(a.y,b.y),std::min(c.y,d.y))<=std::min(std::max(a.y,b.y),std::max(c.y,d.y)))return 0;
    return std::min({point(a,c,d),point(b,c,d),point(c,a,b),point(d,a,b)});
}
double InkNumber(H value) {Need(value.isNumber(),9);double n=value.getNumericValue();Need(std::isfinite(n) && std::abs(n)<=1000000,9);return n;}
double InkWidth(H a) {
    double width=1;H bs=a.getKey("/BS"),border=a.getKey("/Border");
    if(!bs.isNull()){Need(bs.isDictionary(),9);if(bs.hasKey("/W"))width=InkNumber(bs.getKey("/W"));}
    else if(!border.isNull()){Need(border.isArray() && border.getArrayNItems()==3,9);width=InkNumber(border.getArrayItem(2));}
    Need(width>0 && width<=1296,9);return width;
}
void InkSameNumbers(H a,H b) {
    Need(a.isArray() && b.isArray() && a.getArrayNItems()==b.getArrayNItems(),9);
    for(int i=0;i<a.getArrayNItems();++i)Need(InkNumber(a.getArrayItem(i))==InkNumber(b.getArrayItem(i)),9);
}
struct InkDelta {int index,next;bool changed;std::vector<int> kept;H before,after;};
// Two whole measured programs, whitespace only. This is not an operator
// interpreter or a search for GS1: every byte outside PDF whitespace belongs
// to the fixed original/retained recipe. Unknown/extra/overriding paint refuses.
std::string InkRetainedHalfWords(std::string const& program,BOOL (^checkpoint)(void)) {
    Need(program.size()<=1048576,2);std::string result;bool gap=false;
    for(size_t i=0;i<program.size();++i) {
        if(i%4096==0)Safe(checkpoint);unsigned char c=program[i];
        if(c==0 || c==9 || c==10 || c==12 || c==13 || c==32){gap=!result.empty();continue;}
        if(gap){result.push_back(' ');gap=false;}result.push_back(char(c));
    }
    return result;
}
void InkRetainedHalfNumbers(H value,std::vector<double> const& expected) {
    Need(!value.isIndirect() && value.isArray() && value.getArrayNItems()==expected.size(),9);
    for(size_t i=0;i<expected.size();++i)ReviewExactNumber(value.getArrayItem(int(i)),expected[i]);
}
void InkRetainedHalfPaint(H selected,bool retained,std::vector<QPDFPageObjectHelper>& pages,BOOL (^checkpoint)(void)) {
    Safe(checkpoint);auto keys=ReviewRawKeys(selected);
    Need(!selected.getKey("/Subtype").isIndirect() && selected.getKey("/Subtype").isNameAndEquals("/Ink"),9);
    for(auto key:{"/IC","/BE","/BM","/ca","/AS","/OC","/MK","/RD","/DA","/Border"})Need(!keys.count(key),9);
    // Candidate private metadata is never imported or used as a paint fact.
    // The independently admitted ORIGINAL has no such alternate profile.
    if(!retained)Need(!keys.count("/AAPL:AKExtras"),9);
    InkRetainedHalfNumbers(selected.getKey("/Rect"),{32,92,148,158});
    InkRetainedHalfNumbers(selected.getKey("/C"),{1,0,0});
    H border=selected.getKey("/BS");Need(!border.isIndirect() && ReviewRawKeys(border)==std::set<std::string>{"/W"},9);
    ReviewExactNumber(border.getKey("/W"),8);
    if(keys.count("/CA"))ReviewExactNumber(selected.getKey("/CA"),0.5);
    else Need(retained,9); // Never reconstruct a missing ORIGINAL opacity.
    H list=selected.getKey("/InkList");Need(!list.isIndirect() && list.isArray() && list.getArrayNItems()==(retained?1:2),9);
    if(!retained)InkRetainedHalfNumbers(list.getArrayItem(0),{40,100,140,100});
    InkRetainedHalfNumbers(list.getArrayItem(retained?0:1),{40,150,140,150});
    H ap=selected.getKey("/AP");Need(!ap.isIndirect() && ReviewRawKeys(ap)==std::set<std::string>{"/N"},9);
    H normal=ap.getKey("/N");Need(normal.isIndirect() && normal.isStream(),9);
    H form=normal.getDict();auto formKeys=ReviewRawKeys(form);
    const std::set<std::string> allowed={"/Type","/Subtype","/BBox","/Resources","/Length","/Filter"};
    Need(formKeys==allowed || formKeys==std::set<std::string>{"/Type","/Subtype","/BBox","/Resources","/Length"},9);
    for(auto const& key:formKeys)Need(allowed.count(key) && !form.getKey(key).isNull() && !form.getKey(key).isIndirect(),9);
    Need(form.getKey("/Type").isNameAndEquals("/XObject") && form.getKey("/Subtype").isNameAndEquals("/Form"),9);
    InkRetainedHalfNumbers(form.getKey("/BBox"),{0,0,116,66});
    H resources=form.getKey("/Resources");Need(!resources.isIndirect() &&
        ReviewRawKeys(resources)==std::set<std::string>{"/ColorSpace","/ExtGState"},9);
    H spaces=resources.getKey("/ColorSpace");Need(!spaces.isIndirect() && ReviewRawKeys(spaces)==std::set<std::string>{"/CS1"},9);
    H space=spaces.getKey("/CS1");Need(!space.isIndirect() && space.isArray() && space.getArrayNItems()==2 &&
        !space.getArrayItem(0).isIndirect() && space.getArrayItem(0).isNameAndEquals("/ICCBased"),9);
    H icc=space.getArrayItem(1);Need(icc.isIndirect() && icc.isStream(),9);H profile=icc.getDict();
    const std::set<std::string> profileAllowed={"/N","/Alternate","/Length","/Filter"};
    auto profileKeys=ReviewRawKeys(profile);
    Need(profileKeys==profileAllowed || profileKeys==std::set<std::string>{"/N","/Alternate","/Length"},9);
    for(auto const& entry:profile.getDictAsMap())Need(profileAllowed.count(entry.first) && !entry.second.isNull() && !entry.second.isIndirect(),9);
    ReviewExactNumber(profile.getKey("/N"),3);Need(profile.getKey("/Alternate").isNameAndEquals("/DeviceRGB"),9);
    auto payload=Stream(icc,true);Need(payload.size()==3144,9);
    ReviewDigest(payload,"2b3aa1645779a9e634744faf9b01e9102b0c9b88fd6deced7934df86b949af7e");
    H states=resources.getKey("/ExtGState");Need(!states.isIndirect() && ReviewRawKeys(states)==std::set<std::string>{"/GS1"},9);
    H state=states.getKey("/GS1");Need(!state.isIndirect(),9);auto stateKeys=ReviewRawKeys(state);
    Need(stateKeys==std::set<std::string>{"/CA"} || stateKeys==std::set<std::string>{"/Type","/CA"},9);
    if(stateKeys.count("/Type"))Need(!state.getKey("/Type").isIndirect() && state.getKey("/Type").isNameAndEquals("/ExtGState"),9);
    ReviewExactNumber(state.getKey("/CA"),0.5);
    ReviewClosure closure(checkpoint,pages);closure.visit(normal,0,"/N");
    const std::string header="q Q q 0 0 116 66 re W n 8 w 1 J 1 j /CS1 CS 1 0 0 SC /GS1 gs ";
    const std::string body=retained?"q 1 0 0 1 -32 -92 cm 40 150 m 140 150 l S Q Q":
        "8 8 m 108 8 l S 8 58 m 108 58 l S Q";
    Need(InkRetainedHalfWords(Stream(normal,true),checkpoint)==header+body,9);
    Safe(checkpoint);
}
void InkRetainedHalfIntermediate(InkDelta const& plan,int pageIndex,NSArray<NSNumber *> *indices,
    std::vector<InkPoint> const& sweep,double radius,std::vector<QPDFPageObjectHelper>& pages,
    std::vector<QPDFPageObjectHelper>& nextPages,BOOL (^checkpoint)(void)) {
    // Selection comes from the ORIGINAL-derived erase plan, not candidate
    // opacity, paint, an optional payload flag or a matching raster.
    Need(pageIndex==1 && indices.count==1 && plan.index==7 && plan.next==7 && plan.changed &&
         plan.kept==std::vector<int>{1} && radius==1 && sweep.size()==2 &&
         sweep[0].x==100 && sweep[0].y==90 && sweep[1].x==100 && sweep[1].y==110,9);
    auto name=plan.before.getKey("/NM").getUTF8Value();
    NSString *identity=[[NSString alloc] initWithBytes:name.data() length:name.size() encoding:NSUTF8StringEncoding];
    NSUUID *uuid=[[NSUUID alloc] initWithUUIDString:identity];Need(uuid && [uuid.UUIDString isEqual:identity],9);
    InkRetainedHalfPaint(plan.before,false,pages,checkpoint);
    InkRetainedHalfPaint(plan.after,true,nextPages,checkpoint);
}
std::vector<InkDelta> InkDeltas(QPDF& original,QPDF& generated,int pageIndex,NSArray<NSNumber *> *indices,
    NSArray<NSArray<NSNumber *> *> *path,double radius,BOOL (^checkpoint)(void)) {
    Need([indices isKindOfClass:NSArray.class] && indices.count>0 && indices.count<=128 &&
         [path isKindOfClass:NSArray.class] && path.count>=2 && path.count<=4096 && std::isfinite(radius) && radius>0 && radius<=1296,2);
    auto pages=QPDFPageDocumentHelper(original).getAllPages(),nextPages=QPDFPageDocumentHelper(generated).getAllPages();
    Need(pages.size()==nextPages.size() && pageIndex>=0 && pageIndex<pages.size(),9);
    auto old=Annotations(pages[pageIndex].getObjectHandle()).getArrayAsVector();
    auto next=Annotations(nextPages[pageIndex].getObjectHandle()).getArrayAsVector();
    std::vector<InkPoint> sweep;
    for(NSArray *pair in path){Safe(checkpoint);Need([pair isKindOfClass:NSArray.class] && pair.count==2);double n[2];
        for(int i=0;i<2;++i){id v=pair[i];Need([v isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)v)!=CFBooleanGetTypeID());n[i]=[v doubleValue];Need(std::isfinite(n[i]) && std::abs(n[i])<=1000000);}
        if(!sweep.empty())Need(n[0]!=sweep.back().x || n[1]!=sweep.back().y);sweep.push_back({n[0],n[1]});}
    std::vector<InkDelta> plans;int previous=-1,removed=0;size_t work=0,totalPoints=0;bool any=false;
    for(NSNumber *number in indices) {
        Safe(checkpoint);int i=Integer(number,0,int(old.size())-1);Need(i>previous);previous=i;
        H a=old[i];Need(a.isIndirect() && a.isDictionary() && a.getKey("/Subtype").isNameAndEquals("/Ink"),9);
        for(auto key:{"/IRT","/Popup","/Parent","/A","/AA","/Dest","/FS"})Need(!a.hasKey(key),9);
        if(a.hasKey("/P"))Need(a.getKey("/P").isSameObjectAs(pages[pageIndex].getObjectHandle()),9);
        H nm=a.getKey("/NM"),flags=a.getKey("/F"),box=a.getKey("/Rect"),color=a.getKey("/C"),list=a.getKey("/InkList");
        Need(nm.isString() && !nm.getUTF8Value().empty() && nm.getStringValue().size()<=4096 && flags.isInteger(),9);
        auto f=flags.getIntValue();Need(f>=0 && f<=1023 && (f&(1|2|32|64|128|512))==0,9);
        Need(box.isArray() && box.getArrayNItems()==4 && color.isArray() && color.getArrayNItems()==3 && list.isArray() && list.getArrayNItems()>0 && list.getArrayNItems()<=128,9);
        for(H c:color.getArrayAsVector()){double n=InkNumber(c);Need(n>=0 && n<=1,9);}
        double width=InkWidth(a),opacity=a.hasKey("/CA")?InkNumber(a.getKey("/CA")):1;Need(opacity>0 && opacity<=1,9);
        double rect[4];for(int k=0;k<4;++k)rect[k]=InkNumber(box.getArrayItem(k));Need(rect[2]>rect[0] && rect[3]>rect[1],9);
        size_t occurrences=0,names=0;for(auto& p:pages)for(H item:Annotations(p.getObjectHandle()).getArrayAsVector()){
            Safe(checkpoint);if(item.isSameObjectAs(a))++occurrences;H name=item.getKey("/NM");if(name.isString() && name.getUTF8Value()==nm.getUTF8Value())++names;}
        Need(occurrences==1 && names==1,9);
        InkDelta plan{i,0,false,{},a,H::newNull()};
        for(int s=0;s<list.getArrayNItems();++s) {
            H stroke=list.getArrayItem(s);Need(stroke.isArray() && stroke.getArrayNItems()>=4 && stroke.getArrayNItems()%2==0,9);
            size_t count=stroke.getArrayNItems()/2;totalPoints+=count;Need(totalPoints<=65536 && count<=4096,2);
            Need((count-1)*(sweep.size()-1)<=1000000-work,2);work+=(count-1)*(sweep.size()-1);
            std::vector<InkPoint> points;
            for(int k=0;k<stroke.getArrayNItems();k+=2){InkPoint p{InkNumber(stroke.getArrayItem(k)),InkNumber(stroke.getArrayItem(k+1))};Need(p.x>=rect[0] && p.x<=rect[2] && p.y>=rect[1] && p.y<=rect[3],9);
                if(!points.empty())Need(p.x!=points.back().x || p.y!=points.back().y,9);points.push_back(p);}
            bool hit=false;for(size_t k=1;k<points.size();++k)for(size_t j=1;j<sweep.size();++j){Safe(checkpoint);if(InkDistance(points[k-1],points[k],sweep[j-1],sweep[j])<=radius+width/2)hit=true;}
            if(!hit)plan.kept.push_back(s);
        }
        plan.changed=plan.kept.size()!=list.getArrayNItems();any=any || plan.changed;if(plan.kept.empty())++removed;plans.push_back(plan);
    }
    Need(any,5);Need(next.size()+removed==old.size(),9);
    int offset=0;
    for(auto& plan:plans) {
        H nm=plan.before.getKey("/NM");size_t names=0;for(auto& p:nextPages)for(H item:Annotations(p.getObjectHandle()).getArrayAsVector()){
            Safe(checkpoint);H n=item.getKey("/NM");if(n.isString() && n.getUTF8Value()==nm.getUTF8Value())++names;}
        if(plan.kept.empty()){Need(names==0,9);++offset;plan.next=-1;continue;}
        plan.next=plan.index-offset;Need(plan.next>=0 && plan.next<next.size() && names==1,9);H b=next[plan.next];plan.after=b;
        Need(b.isDictionary() && b.getKey("/Subtype").isNameAndEquals("/Ink") && b.getKey("/NM").isString() && b.getKey("/NM").getUTF8Value()==nm.getUTF8Value(),9);
        for(auto key:{"/IRT","/Popup","/Parent","/A","/AA","/Dest","/FS"})Need(!b.hasKey(key),9);
        if(b.hasKey("/P"))Need(b.getKey("/P").isSameObjectAs(nextPages[pageIndex].getObjectHandle()),9);
        InkSameNumbers(plan.before.getKey("/Rect"),b.getKey("/Rect"));InkSameNumbers(plan.before.getKey("/C"),b.getKey("/C"));Need(InkWidth(plan.before)==InkWidth(b),9);
        double x=plan.before.hasKey("/CA")?InkNumber(plan.before.getKey("/CA")):1;
        auto rawKeys=ReviewRawKeys(b);
        if(x==0.5 && !rawKeys.count("/CA")) {
            // Mandatory on observe AND apply. Complete original/request/RAW
            // used paint must close before absence can replace equality.
            InkRetainedHalfIntermediate(plan,pageIndex,indices,sweep,radius,pages,nextPages,checkpoint);
        } else {
            // The existing correct explicit-opacity route stays exact. Null,
            // mistyped or indirect CA cannot masquerade as measured absence.
            if(x==0.5 && rawKeys.count("/CA"))Need(!b.getKey("/CA").isIndirect() && b.getKey("/CA").isNumber(),9);
            double y=b.hasKey("/CA")?InkNumber(b.getKey("/CA")):1;Need(x==y,9);
        }
        H oldList=plan.before.getKey("/InkList"),newList=b.getKey("/InkList");Need(newList.isArray() && newList.getArrayNItems()==plan.kept.size(),9);
        for(size_t k=0;k<plan.kept.size();++k)InkSameNumbers(oldList.getArrayItem(plan.kept[k]),newList.getArrayItem(k));
        if(plan.changed){H ap=b.getKey("/AP");Need(ap.isDictionary() && ap.getKeys()==std::set<std::string>{"/N"} && ap.getKey("/N").isStream(),9);ReviewClosure closure(checkpoint,nextPages);closure.visit(ap.getKey("/N"),0,"/N");}
    }
    return plans;
}
// The shared writer omits unreferenced objects. sdkReview adds may use it
// only when EVERY effective live source identity is trailer-reachable before
// importing anything. Do not "preserve" a disconnected object by grafting a
// new trailer edge, resolving it to a direct value, or matching its payload.
// Full ObjGen identities keep nonzero generations and distinct aliases apart;
// an unreachable owner of even a reachable dependency still causes refusal.
void ReviewAddRequiresReachableOriginal(QPDF& pdf,BOOL (^checkpoint)(void)) {
    std::set<QPDFObjGen> reachable;size_t nodes=0;
    std::function<void(H,unsigned)> visit=[&](H value,unsigned depth) {
        Safe(checkpoint);Need(++nodes<=200000 && depth<=96,2);
        if(value.isIndirect()) {
            Need(value.getOwningQPDF()==&pdf,9);
            if(!reachable.insert(value.getObjGen()).second)return;
        }
        if(value.isStream())visit(value.getDict(),depth+1);
        else if(value.isDictionary())for(auto const& entry:value.getDictAsMap())visit(entry.second,depth+1);
        else if(value.isArray())for(H item:value.getArrayAsVector())visit(item,depth+1);
    };
    visit(pdf.getTrailer(),0);
    // Read has already checked all physical entries without recovery. Free
    // slots are not live bodies. No exemption based on a claimed /Type is
    // allowed, including /XRef; this bounded add route may refuse such input.
    for(auto const& entry:pdf.getXRefTable()) {
        Safe(checkpoint);
        if(entry.second.getType()==0)continue;
        Need(entry.second.getType()==1 && reachable.count(entry.first),9);
    }
    Need(!pdf.anyWarnings(),9);Safe(checkpoint);
}

NSData *Author(NSData *source,NSDictionary *intent,BOOL (^checkpoint)(void)) {
    Need(source.length<=InputLimit,2); Safe(checkpoint); QPDF base;Read(base,source,checkpoint);
    auto pages=QPDFPageDocumentHelper(base).getAllPages(); Need(!pages.empty() && pages.size()<=1000,2);
    NSString *kind=intent[@"kind"];Need([kind isKindOfClass:NSString.class]);
    if([kind isEqual:@"info"]) {
        Keys(intent,@[@"kind",@"title",@"author",@"subject",@"keywords"]);
        auto old=base.getTrailer().getKey("/Info");Need(old.isNull() || old.isDictionary());
        H info=old.isNull()?H::newDictionary():old.shallowCopy();
        for(NSArray *pair in @[@[@"title",@"/Title"],@[@"author",@"/Author"],@[@"subject",@"/Subject"],@[@"keywords",@"/Keywords"]]) {
            id value=intent[pair[0]]; std::string key=[pair[1] UTF8String];
            if(value==NSNull.null) {info.removeKey(key);continue;}
            if([pair[0] isEqual:@"keywords"]) {Need([value isKindOfClass:NSArray.class] && [value count]<=1024);for(id item in value) Need([item isKindOfClass:NSString.class]);value=[value componentsJoinedByString:@", "];}
            Need([value isKindOfClass:NSString.class] && [value lengthOfBytesUsingEncoding:NSUTF8StringEncoding]<=65536,2);
            info.replaceKey(key,H::newUnicodeString([value UTF8String]));
        }
        if(old.isNull() && info.getKeys().empty()) base.getTrailer().removeKey("/Info");
        else base.getTrailer().replaceKey("/Info",base.makeIndirectObject(info));
        return Write(base,checkpoint);
    }
    const int pageIndex=Integer(intent[@"page"],0,int(pages.size()-1)); H page=pages[pageIndex].getObjectHandle();
    auto annotations=Annotations(page).getArrayAsVector();
    if([kind isEqual:@"reviewAppearance"] || [kind isEqual:@"reviewAppearanceIndex"] || [kind isEqual:@"reviewAppearanceText"]) {
        const bool byIndex=![kind isEqual:@"reviewAppearance"];
        Keys(intent,byIndex?@[@"kind",@"page",@"index"]:@[@"kind",@"page",@"annotationID"]);NSString *identity=intent[@"annotationID"];if(!byIndex)ReviewIdentity(identity);
        H selected;size_t count=0;
        if(byIndex){selected=annotations[Integer(intent[@"index"],0,int(annotations.size())-1)];count=1;}
        else for(H a:annotations){H nm=a.getKey("/NM");if(nm.isString() && nm.getUTF8Value()==identity.UTF8String){selected=a;++count;}}
        Need(count==1,9);H ap=selected.getKey("/AP");Need(ap.isDictionary() && ap.getKeys()==std::set<std::string>{"/N"},9);
        H normal=ap.getKey("/N");ReviewClosure closure(checkpoint,pages);closure.visit(normal,0,"/N");
        H r=selected.getKey("/Rect"),box=normal.getDict().getKey("/BBox"),matrix=normal.getDict().getKey("/Matrix");
        Need(r.isArray() && r.getArrayNItems()==4 && box.isArray() && box.getArrayNItems()==4,9);
        double rect[4],bbox[4],m[6]={1,0,0,1,0,0};
        for(int i=0;i<4;++i){Need(r.getArrayItem(i).isNumber() && box.getArrayItem(i).isNumber(),9);rect[i]=r.getArrayItem(i).getNumericValue();bbox[i]=box.getArrayItem(i).getNumericValue();Need(std::isfinite(rect[i]) && std::isfinite(bbox[i]),9);}
        if(!matrix.isNull()){Need(matrix.isArray() && matrix.getArrayNItems()==6,9);for(int i=0;i<6;++i){Need(matrix.getArrayItem(i).isNumber(),9);m[i]=matrix.getArrayItem(i).getNumericValue();Need(std::isfinite(m[i]),9);}}
        Need(rect[2]>rect[0] && rect[3]>rect[1] && bbox[2]>bbox[0] && bbox[3]>bbox[1],9);
        double loX=INFINITY,loY=INFINITY,hiX=-INFINITY,hiY=-INFINITY;
        for(int i=0;i<4;++i){double x=bbox[(i&1)?2:0],y=bbox[(i&2)?3:1];double a=m[0]*x+m[2]*y+m[4],b=m[1]*x+m[3]*y+m[5];loX=std::min(loX,a);hiX=std::max(hiX,a);loY=std::min(loY,b);hiY=std::max(hiY,b);}
        Need(hiX>loX && hiY>loY,9);double w=rect[2]-rect[0],h=rect[3]-rect[1],sx=w/(hiX-loX),sy=h/(hiY-loY);
        auto number=[](double n){Need(std::isfinite(n) && std::abs(n)<=1e9,9);return H::newReal(n,17).unparse();};
        std::string transform=number(sx)+" 0 0 "+number(sy)+" "+number(-loX*sx)+" "+number(-loY*sy);
        H normalDict=normal.getDict(),border=selected.getKey("/BS");
        if([kind isEqual:@"reviewAppearanceText"] && matrix.isArray() && !matrix.isIndirect() && bbox[0]==0 && bbox[1]==0 &&
           selected.getKey("/Subtype").isNameAndEquals("/FreeText") && selected.getKey("/Q").isInteger() && selected.getKey("/Q").getIntValue()==0 &&
           selected.getKey("/F").isInteger() && selected.getKey("/F").getIntValue()==4 && selected.getKey("/P").isSameObjectAs(page) &&
           border.isDictionary() && !border.isIndirect() && ReviewRawKeys(border)==std::set<std::string>{"/W"} &&
           border.getKey("/W").isInteger() && border.getKey("/W").getIntValue()==0 &&
           ReviewRawKeys(selected)==std::set<std::string>{"/AP","/BS","/Contents","/DA","/F","/NM","/P","/Q","/Rect","/Subtype","/T"} &&
           ReviewRawKeys(normalDict)==std::set<std::string>{"/BBox","/Filter","/Length","/Matrix","/Resources","/Subtype","/Type"} &&
           normalDict.getKey("/Type").isNameAndEquals("/XObject") && normalDict.getKey("/Subtype").isNameAndEquals("/Form")) {
            const int rotation=ReviewFormsPageRotation(pages[pageIndex]);
            if(rotation==90 || rotation==180 || rotation==270) {
                const auto expected=ReviewFormsSignatureMatrix(bbox[2],bbox[3],rotation);
                bool matches=true;
                for(size_t index=0;index<expected.size();++index) {
                    H operand=matrix.getArrayItem(int(index));
                    matches=matches && !operand.isIndirect() && operand.unparseResolved()==H::newReal(expected[index],17).unparseResolved();
                }
                if(matches) {
                    w=bbox[2];h=bbox[3];
                    transform=number(m[0])+" "+number(m[2])+" "+number(m[1])+" "+number(m[3])+" "+
                        number(-m[0]*m[4]-m[1]*m[5])+" "+number(-m[2]*m[4]-m[3]*m[5]);
                }
            }
        }
        QPDF carrier;carrier.emptyPDF();H form=carrier.copyForeignObject(normal);
        H resources=H::newDictionary(),objects=H::newDictionary();objects.replaceKey("/Selected",form);resources.replaceKey("/XObject",objects);
        H p=H::newDictionary();p.replaceKey("/Type",H::newName("/Page"));p.replaceKey("/MediaBox",H::newArray({H::newInteger(0),H::newInteger(0),H::newReal(w,17),H::newReal(h,17)}));p.replaceKey("/Resources",resources);
        p.replaceKey("/Contents",carrier.newStream("q "+transform+" cm /Selected Do Q\n"));
        QPDFPageDocumentHelper(carrier).addPage(QPDFPageObjectHelper(carrier.makeIndirectObject(p)),false);
        return Write(carrier,checkpoint);
    }
    if([kind isEqual:@"sdkInkErase"]) {
        Keys(intent,@[@"kind",@"page",@"candidate",@"observation",@"indices",@"path",@"radius"]);
        LDUPdfSDKInkObservation *o=intent[@"observation"];NSData *candidate=intent[@"candidate"];
        Need([o isMemberOfClass:LDUPdfSDKInkObservation.class] && [candidate isKindOfClass:NSData.class],9);
        Need([o.source isEqualToData:source] && [o.candidate isEqualToData:candidate] && o.page==pageIndex && [o.indices isEqualToArray:intent[@"indices"]] && [o.path isEqualToArray:intent[@"path"]] && o.radius==[intent[@"radius"] doubleValue],9);
        QPDF generated;Read(generated,candidate,checkpoint);auto plans=InkDeltas(base,generated,pageIndex,intent[@"indices"],intent[@"path"],[intent[@"radius"] doubleValue],checkpoint);
        std::map<int,InkDelta> selected;for(auto const& plan:plans)selected.emplace(plan.index,plan);std::vector<H> output;
        for(size_t i=0;i<annotations.size();++i){Safe(checkpoint);auto found=selected.find(int(i));
            if(found==selected.end() || !found->second.changed){output.push_back(annotations[i]);continue;}
            auto& plan=found->second;if(plan.kept.empty())continue;
            H payload=H::newDictionary();payload.replaceKey("/AP",plan.after.getKey("/AP"));payload.replaceKey("/InkList",plan.after.getKey("/InkList"));
            payload=generated.makeIndirectObject(payload);H imported=base.copyForeignObject(payload);Exact proof(checkpoint);proof.compare(payload,imported);
            H replacement=annotations[i].shallowCopy();replacement.replaceKey("/AP",imported.getKey("/AP"));replacement.replaceKey("/InkList",imported.getKey("/InkList"));
            output.push_back(base.makeIndirectObject(replacement));
        }
        annotations=std::move(output);
    } else if([kind isEqual:@"removeAttachment"]) {
        Keys(intent,@[@"kind",@"page",@"index",@"object",@"generation",@"bounds"]);
        int index=Integer(intent[@"index"],0,int(annotations.size())-1);
        H selected=annotations[index],bounds=Rect(intent[@"bounds"]);
        Need(selected.isIndirect() && selected.isDictionary());
        Need(selected.getObjectID()==Integer(intent[@"object"],1,20000) &&
             selected.getGeneration()==Integer(intent[@"generation"],0,65535));
        Need(selected.getKey("/Subtype").isNameAndEquals("/FileAttachment") && selected.getKey("/FS").isDictionary());
        for(auto key:{"/IRT","/Popup","/Parent"})Need(!selected.hasKey(key));
        if(selected.hasKey("/P"))Need(selected.getKey("/P").isSameObjectAs(page));
        if(selected.hasKey("/F")) {
            H flag=selected.getKey("/F");Need(flag.isInteger());auto n=flag.getIntValue();
            Need(n>=0 && n<=1023 && (n&(64|128|512))==0);
        }
        H rect=selected.getKey("/Rect");Need(rect.isArray() && rect.getArrayNItems()==4);PageBounds(pages[pageIndex],bounds);
        for(int i=0;i<4;++i){H n=rect.getArrayItem(i);Need(n.isNumber() && n.getNumericValue()==bounds.getArrayItem(i).getNumericValue());}
        size_t occurrences=0,total=0;
        for(auto& p:pages) {
            Safe(checkpoint);auto values=Annotations(p.getObjectHandle()).getArrayAsVector();total+=values.size();Need(total<=4096,2);
            for(H value:values)if(value.isSameObjectAs(selected))++occurrences;
        }
        Need(occurrences==1);
        // Inventory the ORIGINAL graph before detaching anything. Read already
        // admitted every physical entry through the bounded, no-recovery parser.
        // The shared writer drops unreferenced objects: this route must refuse
        // an unrelated live body (including one pointing into the selection).
        std::set<QPDFObjGen> visited;size_t nodes=0;
        bool detached=false;
        std::function<void(H,unsigned)> retained=[&](H value,unsigned depth) {
            Safe(checkpoint);Need(++nodes<=200000 && depth<=96,2);
            if(value.isIndirect()) {
                if(detached)Need(!value.isSameObjectAs(selected));
                if(!visited.insert(value.getObjGen()).second)return;
            }
            if(value.isStream())retained(value.getDict(),depth+1);
            else if(value.isDictionary())for(auto const& entry:value.getDictAsMap())retained(entry.second,depth+1);
            else if(value.isArray())for(H item:value.getArrayAsVector())retained(item,depth+1);
        };
        retained(base.getTrailer(),0);
        auto xref=base.getXRefTable();
        std::map<qpdf_offset_t,QPDFObjGen> liveOffsets;
        std::set<QPDFObjGen> infrastructure;
        std::vector<H> trailers{base.getTrailer()};
        for(auto const& entry:xref)if(entry.second.getType()==1) {
            Safe(checkpoint);liveOffsets.emplace(entry.second.getOffset(),entry.first);
            H object=base.getObject(entry.first);
            // Only the parser's actual xref trailer dictionary, not an arbitrary
            // user stream claiming /Type /XRef, identifies the current stream.
            if(object.isStream() && object.getDict().isSameObjectAs(trailers.front()) &&
               object.getDict().getKey("/Type").isNameAndEquals("/XRef"))infrastructure.insert(entry.first);
        }
        for(size_t i=0;i<trailers.size();++i)for(auto key:{"/Prev","/XRefStm"}) {
            Safe(checkpoint);H offset=trailers[i].getKey(key);
            if(!offset.isInteger())continue;
            auto found=liveOffsets.find(offset.getIntValue());if(found==liveOffsets.end())continue;
            H object=base.getObject(found->second);
            if(object.isStream() && object.getDict().getKey("/Type").isNameAndEquals("/XRef") &&
               infrastructure.insert(found->second).second)trailers.push_back(object.getDict());
        }
        for(auto const& entry:xref) {
            Safe(checkpoint);
            // The parser's effective table excludes superseded bodies; free
            // entries have no live user object and must never be resolved here.
            if(entry.second.getType()==0)continue;
            Need(visited.count(entry.first) || infrastructure.count(entry.first));
        }
        annotations.erase(annotations.begin()+index);
        // Detach only this page association. Shared FS/EF/AP dependencies stay
        // untouched; the existing writer retains every reachable original alias.
        if(annotations.empty())page.removeKey("/Annots");else page.replaceKey("/Annots",H::newArray(annotations));
        // A retained reply, private graph, trailer or shared old Annots array
        // must not keep the removed annotation reachable. Refuse, never repair.
        visited.clear();nodes=0;detached=true;
        retained(base.getTrailer(),0);
        Safe(checkpoint);return Write(base,checkpoint);
    } else if([kind isEqual:@"uri"] || [kind isEqual:@"removeWebLink"]) {
        const bool remove=[kind isEqual:@"removeWebLink"];
        Keys(intent,remove?@[@"kind",@"page",@"index",@"bounds"]:@[@"kind",@"page",@"index",@"uri",@"bounds"]);
        int index=Integer(intent[@"index"],remove?0:-1,int(annotations.size())-1);
        NSArray *coordinates=intent[@"bounds"];Need([coordinates isKindOfClass:NSArray.class] && coordinates.count==4);
        for(id n in coordinates) Need([n isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)n)!=CFBooleanGetTypeID());
        H bounds=Rect(coordinates);PageBounds(pages[pageIndex],bounds);
        if(remove) {
            H selected=SelectedLink(pages,pageIndex,annotations,index,bounds,checkpoint);
            (void)SelectedAction(selected,pages,true);
            annotations.erase(annotations.begin()+index);
        } else {
            std::string uri=URIText(intent[@"uri"]);H link,action;
            if(index<0) {
                link=H::newDictionary();action=H::newDictionary();
                link.replaceKey("/Type",H::newName("/Annot"));link.replaceKey("/Subtype",H::newName("/Link"));
                link.replaceKey("/Rect",bounds);link.replaceKey("/Border",H::parse("[0 0 0]"));
            } else {
                H selected=SelectedLink(pages,pageIndex,annotations,index,bounds,checkpoint);
                link=selected.shallowCopy();action=SelectedAction(selected,pages,false);
            }
            action.replaceKey("/S",H::newName("/URI"));action.replaceKey("/URI",H::newUnicodeString(uri));
            link.removeKey("/Dest");link.replaceKey("/A",base.makeIndirectObject(action));
            H result=base.makeIndirectObject(link);if(index<0)annotations.push_back(result);else annotations[index]=result;
        }
    } else if([kind isEqual:@"fit"]) {
        Keys(intent,@[@"kind",@"page",@"index",@"target",@"bounds"]);
        int index=Integer(intent[@"index"],-1,int(annotations.size())-1);
        auto target=pages[Integer(intent[@"target"],0,int(pages.size()-1))].getObjectHandle();
        H link=index<0?H::newDictionary():annotations[index].shallowCopy();
        if(index<0) {link.replaceKey("/Type",H::newName("/Annot"));link.replaceKey("/Subtype",H::newName("/Link"));link.replaceKey("/Rect",Rect(intent[@"bounds"]));link.replaceKey("/Border",H::parse("[0 0 0]"));}
        Need(link.getKey("/Subtype").isNameAndEquals("/Link"));link.removeKey("/A");link.replaceKey("/Dest",H::newArray({target,H::newName("/Fit")}));
        H result=base.makeIndirectObject(link);if(index<0)annotations.push_back(result);else annotations[index]=result;
    } else if([kind isEqual:@"xyz"]) {
        Keys(intent,@[@"kind",@"page",@"index",@"target",@"bounds",@"point"]);
        int index=Integer(intent[@"index"],-1,int(annotations.size())-1);
        auto& targetPage=pages[Integer(intent[@"target"],0,int(pages.size()-1))];
        H target=targetPage.getObjectHandle(),media=targetPage.getAttribute("/MediaBox",false);
        NSArray *point=intent[@"point"];
        Need([point isKindOfClass:NSArray.class] && point.count==2 && media.isArray() && media.getArrayNItems()==4);
        double box[4],xy[2];
        for(int i=0;i<4;++i) {auto n=media.getArrayItem(i);Need(n.isNumber());box[i]=n.getNumericValue();Need(std::isfinite(box[i]) && std::abs(box[i])<=1000000);}
        Need(box[2]>box[0] && box[3]>box[1]);
        for(int i=0;i<2;++i) {
            id n=point[i];Need([n isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)n)!=CFBooleanGetTypeID());
            xy[i]=[n doubleValue];Need(std::isfinite(xy[i]) && xy[i]>=box[i] && xy[i]<=box[i+2]);
        }
        // The current manifest ordinal selects the actual SOURCE page object.
        // Zoom is always literal null (unchanged), never an SDK placeholder.
        H link=index<0?H::newDictionary():annotations[index].shallowCopy();
        if(index<0) {link.replaceKey("/Type",H::newName("/Annot"));link.replaceKey("/Subtype",H::newName("/Link"));link.replaceKey("/Rect",Rect(intent[@"bounds"]));link.replaceKey("/Border",H::parse("[0 0 0]"));}
        Need(link.getKey("/Subtype").isNameAndEquals("/Link"));link.removeKey("/A");
        link.replaceKey("/Dest",H::newArray({target,H::newName("/XYZ"),H::newReal(xy[0],17),H::newReal(xy[1],17),H::newNull()}));
        H result=base.makeIndirectObject(link);if(index<0)annotations.push_back(result);else annotations[index]=result;
    } else if([kind isEqual:@"attachment"] || [kind isEqual:@"reviewAttachment"]) {
        const bool review=[kind isEqual:@"reviewAttachment"];
        Keys(intent,review?@[@"kind",@"page",@"name",@"payload",@"bounds",@"annotationID"]:@[@"kind",@"page",@"name",@"payload",@"bounds"]);
        NSString *name=intent[@"name"];NSData *payload=intent[@"payload"];
        Need([name isKindOfClass:NSString.class] && name.length>0 && name.length<=255 &&
            [name rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"/\\:"]].location==NSNotFound && ![name hasPrefix:@"."]);
        Need([payload isKindOfClass:NSData.class] && payload.length>0 && payload.length<=16u*1024u*1024u,2);
        H embedded=base.newStream(std::string(static_cast<char const *>(payload.bytes),payload.length));
        embedded.getDict().replaceKey("/Type",H::newName("/EmbeddedFile"));
        H params=H::newDictionary();params.replaceKey("/Size",H::newInteger(payload.length));embedded.getDict().replaceKey("/Params",params);
        H fs=H::newDictionary(),ef=H::newDictionary();ef.replaceKey("/F",embedded);ef.replaceKey("/UF",embedded);
        fs.replaceKey("/Type",H::newName("/Filespec"));fs.replaceKey("/F",H::newUnicodeString(name.UTF8String));fs.replaceKey("/UF",H::newUnicodeString(name.UTF8String));fs.replaceKey("/EF",ef);
        H annot=H::newDictionary();annot.replaceKey("/Type",H::newName("/Annot"));annot.replaceKey("/Subtype",H::newName("/FileAttachment"));
        annot.replaceKey("/Rect",Rect(intent[@"bounds"]));annot.replaceKey("/FS",base.makeIndirectObject(fs));annot.replaceKey("/F",H::newInteger(4));
        if(review) {
            NSString *identity=intent[@"annotationID"];ReviewIdentity(identity);(void)ReviewBounds(intent[@"bounds"]);PageBounds(pages[pageIndex],annot.getKey("/Rect"));
            Need([name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location==NSNotFound);
            for(auto& p:pages) for(H a:Annotations(p.getObjectHandle()).getArrayAsVector()) {
                Safe(checkpoint);H nm=a.getKey("/NM");Need(!nm.isString() || nm.getUTF8Value()!=identity.UTF8String,9);
            }
            // Preserve the selected name's exact UTF-16 code units, including
            // canonical distinctions. Do not normalize through UTF-8 here.
            NSData *utf16=[name dataUsingEncoding:NSUTF16BigEndianStringEncoding allowLossyConversion:NO];Need(utf16,9);
            std::string exact("\xFE\xFF",2);exact.append(static_cast<char const *>(utf16.bytes),utf16.length);
            fs.replaceKey("/F",H::newString(exact));fs.replaceKey("/UF",H::newString(exact));
            annot.replaceKey("/FS",base.makeIndirectObject(fs));annot.replaceKey("/NM",H::newUnicodeString(identity.UTF8String));annot.replaceKey("/P",page);
            annot.replaceKey("/Name",H::newName("/PushPin"));
        }
        annotations.push_back(base.makeIndirectObject(annot));
    } else if([kind isEqual:@"sdkReview"]) {
        Keys(intent,@[@"kind",@"page",@"candidate",@"observation",@"annotationID",@"subtype",@"bounds",@"metadata"]);
        ReviewAddRequiresReachableOriginal(base,checkpoint);
        LDUPdfSDKReviewObservation *o=intent[@"observation"];
        NSData *candidate=intent[@"candidate"];NSString *identity=intent[@"annotationID"],*subtype=intent[@"subtype"];
        LDUPdfSDKReviewMetadata *metadata=intent[@"metadata"]==NSNull.null?nil:intent[@"metadata"];ReviewMetadata(metadata,subtype);
        Need([o isMemberOfClass:LDUPdfSDKReviewObservation.class] && [candidate isKindOfClass:NSData.class],9);
        Need([o.source isEqualToData:source] && [o.candidate isEqualToData:candidate] && o.page==pageIndex &&
             [o.annotationID isEqual:identity] && [o.subtype isEqual:subtype] && [o.bounds isEqualToArray:intent[@"bounds"]] &&
             ReviewSameMetadata(o.metadata,metadata),9);
        H bounds=ReviewBounds(intent[@"bounds"]);
        const int rotation=ReviewFormsSignatureRotation(metadata);
        H savedBounds=bounds;
        if(rotation) {
            Need(ReviewFormsPageRotation(pages[pageIndex])==rotation,9);
            savedBounds=ReviewFormsSignatureNumbers(ReviewFormsSignatureRect(metadata,rotation));
        }
        PageBounds(pages[pageIndex],savedBounds);
        SelectedFontPrograms fonts;QPDF generated;ReadChecked(generated,candidate,checkpoint,&fonts);
        if(ReviewSingleLineIntent(metadata) || ReviewPracticalIntent(metadata))ReviewSingleLineFontSource(generated,candidate,fonts,metadata,checkpoint);
        ReviewFontBoundary(generated,"read-checked",&fonts);
        auto nextPages=QPDFPageDocumentHelper(generated).getAllPages();ReviewFontBoundary(generated,"page-discovery",&fonts);Need(nextPages.size()==pages.size(),9);
        Need(Annotations(nextPages[pageIndex].getObjectHandle()).getArrayNItems()==annotations.size()+1,9);
        const bool ordinary=ReviewOrdinaryIntent(metadata);
        Need((!o.ordinaryAppearance || ordinary) && (!ReviewCalloutIntent(metadata) || o.ordinaryAppearance),9);
        H selected=ReviewSelected(generated,nextPages,pageIndex,identity,subtype,bounds,checkpoint,&fonts,ordinary?nil:metadata);
        if(ordinary)Need(o.ordinaryAppearance==ReviewOrdinaryFamily(selected,checkpoint),9);
        selected=ReviewAdaptMetadata(generated,selected,ordinary && !o.ordinaryAppearance?nil:metadata,fonts,checkpoint);
        ReviewFontBoundary(generated,"selected-return",&fonts);
        std::map<QPDFObjGen,H> aliases;size_t copied=0;
        H imported=fonts.bytes.empty()?base.copyForeignObject(selected):CopyReview(base,selected,fonts,aliases,copied,checkpoint);
        if(!fonts.bytes.empty()) {
            Need(!selected.isIndirect() && selected.isDictionary() && !imported.isIndirect() && imported.isDictionary(),9);
            imported=base.makeIndirectObject(imported);
        }
        ReviewFontBoundary(generated,"copy-review",&fonts);
        Need(imported.isIndirect() && imported.isDictionary(),9);
#if DEBUG && defined(LDUPDF_HEAD21_JOIN_TEST_TU)
        Head21JoinBeforeCopyProof(selected,imported,checkpoint);
#endif
        Exact selectedProof(checkpoint);
        selectedProof.opaqueSelectedFonts=!fonts.bytes.empty();
        selectedProof.special=[&](H a,H b,unsigned) {
            if(!a.isIndirect() || !fonts.bytes.count(a.getObjGen()))return false;
            auto const& raw=fonts.bytes.at(a.getObjGen());Need(b.isStream() && Stream(b)==raw,9);
            H d=b.getDict();Need(d.getKeys()==std::set<std::string>{"/Length","/Length1"} && d.getKey("/Length").isInteger() && d.getKey("/Length").getIntValue()==raw.size() && d.getKey("/Length1").isInteger() && d.getKey("/Length1").getIntValue()==raw.size(),9);return true;
        };
        if(!fonts.bytes.empty()) {
            // The observed last annotation is the sole selected source root.
            // Bind that actual indirect identity to the fresh destination root;
            // neither root may also occur as a copied dependency. Compare direct
            // root views only here; Exact still checks every dependency's
            // indirection, payload and bijective alias relation unchanged.
            H root=Annotations(nextPages[pageIndex].getObjectHandle()).getArrayItem(int(annotations.size()));
            Need(root.isIndirect() && root.isDictionary() && root.getOwningQPDF()==&generated &&
                 imported.getOwningQPDF()==&base && !aliases.count(root.getObjGen()),9);
            Need(selectedProof.forward.emplace(root.getObjGen(),imported.getObjGen()).second &&
                 selectedProof.reverse.emplace(imported.getObjGen(),root.getObjGen()).second,9);
            selectedProof.compare(selected,imported.shallowCopy(),0);
            Need(selectedProof.forward.size()==aliases.size()+1 && selectedProof.reverse.size()==aliases.size()+1,9);
            for(auto const& entry:aliases) {
                Safe(checkpoint);auto found=selectedProof.forward.find(entry.first);
                Need(entry.second.isIndirect() && entry.second.getOwningQPDF()==&base && !entry.second.isSameObjectAs(imported) &&
                     found!=selectedProof.forward.end() && found->second==entry.second.getObjGen(),9);
            }
        } else selectedProof.compare(selected,imported,0);
#if DEBUG && defined(LDUPDF_HEAD21_JOIN_TEST_TU)
        Head21JoinAfterCopyProof();
#endif
        ReviewFontBoundary(generated,"exact-compare",&fonts);Need(!generated.anyWarnings(),9);
        if(ReviewCalloutIntent(metadata))ReviewAdaptCalloutAppearance(base,imported,metadata);
        if(rotation) {
            imported.replaceKey("/Rect",savedBounds);
            H normal=imported.getKey("/AP").getKey("/N");
            normal.getDict().replaceKey("/Matrix",ReviewFormsSignatureNumbers(
                ReviewFormsSignatureMatrix(metadata.textBounds[2].doubleValue,metadata.textBounds[3].doubleValue,rotation)));
        }
        imported.replaceKey("/P",page);annotations.push_back(imported);
    } else if([kind isEqual:@"sdkLink"]) {
        NSArray *keys=@[@"kind",@"page",@"index",@"change",@"candidate",@"observedIDs"];
        LDUPdfSDKLinkIDs *observation=intent[@"observedIDs"];
        Need([observation isMemberOfClass:LDUPdfSDKLinkIDs.class],9);
#if DEBUG
        if(intent[@"rawIDLoss"]) keys=[keys arrayByAddingObject:@"rawIDLoss"];
#endif
        Keys(intent,keys);
        NSData *candidate=intent[@"candidate"];Need([candidate isKindOfClass:NSData.class]);
#if DEBUG
        // Faults apply to the ACTUAL SDK serialization, before the existing raw
        // conservation proof. Source and selected annotation intent are untouched.
        if(intent[@"rawIDLoss"]) {
            int loss=Integer(intent[@"rawIDLoss"],1,4);QPDF faulted;Read(faulted,candidate,checkpoint);
            H id=faulted.getTrailer().getKey("/ID");Need(id.isArray() && id.getArrayNItems()==2);
            auto first=id.getArrayItem(0),second=id.getArrayItem(1);Need(first.isString() && second.isString());
            if(loss==2) faulted.getTrailer().removeKey("/ID");
            else {
                std::string a=first.getStringValue(),b=second.getStringValue();Need(!a.empty());
                if(loss==1) a[0]=char(static_cast<unsigned char>(a[0])^0xff);
                if(loss==3) {a=std::string(8,'a');b=std::string(8,'b');}
                if(loss==4) {a=std::string(16,'x');if(a==first.getStringValue()) a[0]='y';b=a;}
                faulted.getTrailer().replaceKey("/ID",H::newArray({H::newString(a),H::newString(b)}));
            }
            candidate=Write(faulted,checkpoint);
        }
#endif
        QPDF generated;Read(generated,candidate,checkpoint);
        auto nextPages=QPDFPageDocumentHelper(generated).getAllPages();Need(nextPages.size()==pages.size(),9);
        H nextPage=nextPages[pageIndex].getObjectHandle();auto next=Annotations(nextPage).getArrayAsVector();
        NSString *change=intent[@"change"];Need([@[@"add",@"change",@"remove"] containsObject:change]);
        bool add=[change isEqual:@"add"],remove=[change isEqual:@"remove"];
        int index=Integer(intent[@"index"],0,add?int(annotations.size()):int(annotations.size())-1);Need(!add || index==annotations.size());
        Need(next.size()==annotations.size()+(add?1:(remove?-1:0)),9);
        Exact proof(checkpoint);proof.transport=true;
        proof.special=[&](H a,H b,unsigned depth) {
            if(!a.isSameObjectAs(page)) return false;
            Need(b.isSameObjectAs(nextPage),9);proof.dict(a,b,depth+1,{"/Annots"});
            for(size_t i=0,j=0;i<annotations.size();++i) {
                if(i==size_t(index)) {if(remove) continue;if(!add) {proof.dict(annotations[i],next[j++],depth+1,{"/A","/Dest"});continue;}}
                proof.compare(annotations[i],next[j++],depth+1);
            } return true;
        };
        proof.dict(base.getTrailer(),generated.getTrailer(),0,{"/Size","/ID"});
        NSArray<NSData *> *sourceIDs=IDs(base),*rawIDs=IDs(generated);
        Need(EqualIDs(sourceIDs,observation.sourceIDs) && EqualIDs(rawIDs,observation.generatedIDs),9);
        MeasuredIDs(sourceIDs,rawIDs);
        if(remove) annotations.erase(annotations.begin()+index);
        else {
            H actual=next[index],link=add?H::newDictionary():annotations[index].shallowCopy();Need(actual.getKey("/Subtype").isNameAndEquals("/Link"),9);
            if(add) for(auto const& key:actual.getKeys()) if(key!="/A" && key!="/Dest" && key!="/P") link.replaceKey(key,Import(base,actual.getKey(key),nextPages,pages));
            for(auto key:{"/A","/Dest"}) {link.removeKey(key);if(actual.hasKey(key)) link.replaceKey(key,Import(base,actual.getKey(key),nextPages,pages));}
            if(actual.hasKey("/P")) link.replaceKey("/P",page);
            H result=base.makeIndirectObject(link);if(add)annotations.push_back(result);else annotations[index]=result;
        }
    } else Need(false);
    // Copy the array before changing it: other pages may share the source array.
    if(annotations.empty()) page.removeKey("/Annots");else page.replaceKey("/Annots",H::newArray(annotations));
    Safe(checkpoint);return Write(base,checkpoint);
}
}
LDUPdfSDKReviewObservation *LDUPdfObserveSDKReview(NSData *source,NSData *candidate,NSInteger page,NSString *identity,
    NSString *subtype,NSArray<NSNumber *> *bounds,LDUPdfSDKReviewMetadata *metadata,BOOL (^checkpoint)(void),NSInteger& code) {
    @try {try {
        code=0;Need(source.length>0 && source.length<=InputLimit && candidate.length<=OutputLimit,2);
        ReviewIdentity(identity);Need(ReviewSubtype(subtype));(void)ReviewBounds(bounds);ReviewMetadata(metadata,subtype);
        ReviewCGSelection(source,page,identity,subtype,bounds,false,checkpoint);
        ReviewCGSelection(candidate,page,identity,subtype,bounds,true,checkpoint);
        bool ordinaryAppearance=false;
        if(ReviewOrdinaryIntent(metadata)) {
            QPDF pdf;SelectedFontPrograms fonts;ReadChecked(pdf,candidate,checkpoint,&fonts);
            auto pages=QPDFPageDocumentHelper(pdf).getAllPages();Need(page>=0 && size_t(page)<pages.size(),9);
            H items=Annotations(pages[page].getObjectHandle());auto count=items.getArrayNItems();Need(count>0,9);
            ordinaryAppearance=ReviewOrdinaryFamily(items.getArrayItem(count-1),checkpoint);
        }
        Need(!ReviewCalloutIntent(metadata) || ordinaryAppearance,9);
        return [[LDUPdfSDKReviewObservation alloc] initWithSource:source candidate:candidate page:page annotationID:identity subtype:subtype bounds:bounds metadata:metadata ordinaryAppearance:ordinaryAppearance];
    }catch(Refusal const& e){code=e.code;}catch(...){code=4;}}
    @catch(NSException *){code=4;}return nil;
}
LDUPdfSDKInkObservation *LDUPdfObserveSDKInkErase(NSData *source,NSData *candidate,NSInteger page,NSArray<NSNumber *> *indices,
    NSArray<NSArray<NSNumber *> *> *path,double radius,BOOL (^checkpoint)(void),NSInteger& code) {
    @try {try {code=0;Need(source.length>0 && source.length<=InputLimit && candidate.length>0 && candidate.length<=OutputLimit,2);
        Need(page>=0 && page<1000);
        QPDF original,generated;Read(original,source,checkpoint);Read(generated,candidate,checkpoint);
        (void)InkDeltas(original,generated,int(page),indices,path,radius,checkpoint);Safe(checkpoint);
        return [[LDUPdfSDKInkObservation alloc] initWithSource:source candidate:candidate page:page indices:indices path:path radius:radius];
    }catch(Refusal const& e){code=e.code;}catch(...){code=4;}}@catch(NSException *){code=4;}return nil;
}
LDUPdfSDKLinkIDs *LDUPdfObserveSDKLinkIDs(NSData *source,NSData *candidate,BOOL (^checkpoint)(void),NSInteger& code) {
    @try {try {
        code=0;Need(source.length<=InputLimit,2);
        NSArray<NSData *> *original=CGIDs(source,checkpoint),*generated=CGIDs(candidate,checkpoint);
        MeasuredIDs(original,generated);Safe(checkpoint);
        return [[LDUPdfSDKLinkIDs alloc] initWithObservedSource:original generated:generated];
    }catch(Refusal const& e){code=e.code;}catch(...){code=4;}}
    @catch(NSException *) {code=4;}return nil;
}
NSData *LDUPdfAuthorSelectedContent(NSData *source,NSDictionary *intent,BOOL (^checkpoint)(void),NSInteger& code) {
    @try {try {code=0;return Author(source,intent,checkpoint);}catch(Refusal const& e){code=e.code;}catch(...){code=4;}}
    @catch(NSException *) {code=4;} return nil;
}

BOOL LDUPdfVerifyReviewFont(NSData *subset,NSArray<NSData *> *tables,NSArray<NSNumber *> *pairs,BOOL (^checkpoint)(void),NSInteger& code) {
    @try {try {code=0;Need([subset isKindOfClass:NSData.class] && subset.length<=InputLimit,2);
        (void)ReviewProveTrustedSubset(std::string(static_cast<char const *>(subset.bytes),subset.length),tables,pairs,checkpoint);return YES;
    }catch(Refusal const& e){code=e.code;}catch(...){code=4;}}@catch(NSException *){code=4;}return NO;
}
BOOL LDUPdfVerifyPracticalReview(NSData *bytes,NSInteger page,NSInteger index,NSString *identity,LDUPdfSDKReviewMetadata *metadata,BOOL (^checkpoint)(void),NSInteger& code) {
    @try {try {code=0;Need(ReviewPracticalIntent(metadata),9);ReviewMetadata(metadata,@"FreeText");ReviewIdentity(identity);
        QPDF pdf;SelectedFontPrograms fonts;ReadChecked(pdf,bytes,checkpoint,&fonts);auto pages=QPDFPageDocumentHelper(pdf).getAllPages();
        Need(page>=0 && size_t(page)<pages.size() && index>=0,9);auto items=Annotations(pages[page].getObjectHandle()).getArrayAsVector();Need(size_t(index)<items.size(),9);
        H a=items[index];Need(a.isDictionary() && a.getKey("/Subtype").isNameAndEquals("/FreeText") && a.getKey("/NM").isString() && a.getKey("/NM").getUTF8Value()==identity.UTF8String,9);
        Need(fonts.bytes.empty(),9); // final bytes have ordinary exact Lengths
        const int rotation=ReviewFormsSignatureRotation(metadata);
        if(rotation)Need(ReviewFormsPageRotation(pages[page])==rotation,9);
        ReviewPracticalAP(a,metadata,fonts,checkpoint,rotation);Safe(checkpoint);return YES;
    }catch(Refusal const& e){code=e.code;}catch(...){code=4;}}@catch(NSException *){code=4;}return NO;
}

BOOL LDUPdfVerifyOrdinaryReview(NSData *bytes,NSInteger page,NSInteger index,NSString *identity,LDUPdfSDKReviewMetadata *metadata,BOOL (^checkpoint)(void),NSInteger& code) {
    @try {try {code=0;Need(ReviewOrdinaryIntent(metadata),9);ReviewMetadata(metadata,@"FreeText");ReviewIdentity(identity);
        QPDF pdf;Read(pdf,bytes,checkpoint);SelectedFontPrograms fonts;
        auto pages=QPDFPageDocumentHelper(pdf).getAllPages();Need(page>=0 && size_t(page)<pages.size() && index>=0,9);
        H items=Annotations(pages[page].getObjectHandle());Need(index<items.getArrayNItems(),9);
        H annotation=items.getArrayItem(int(index)),name=annotation.getKey("/NM");
        Need(annotation.isDictionary() && annotation.getKey("/Subtype").isNameAndEquals("/FreeText") && name.isString() && name.getUTF8Value()==identity.UTF8String,9);
        if(ReviewCalloutIntent(metadata)) {
            Need(annotation.getKey("/P").isSameObjectAs(pages[page].getObjectHandle()),9);
            ReviewCalloutAP(annotation,metadata,fonts,checkpoint);
        } else ReviewOrdinaryAP(annotation,metadata,fonts,checkpoint);
        Safe(checkpoint);return YES;
    }catch(Refusal const& e){code=e.code;}catch(...){code=4;}}@catch(NSException *){code=4;}return NO;
}
