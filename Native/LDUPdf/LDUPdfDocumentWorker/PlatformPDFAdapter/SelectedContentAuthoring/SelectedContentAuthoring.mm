#import "SelectedContentAuthoring.h"
#import "../../PDFiumBridge/PDFiumQualificationJob.h"
#import <CoreGraphics/CoreGraphics.h>
#include <qpdf/QPDF.hh>
#include <qpdf/QPDFWriter.hh>
#include <qpdf/QPDFObjectHandle.hh>
#include <qpdf/QPDFPageDocumentHelper.hh>
#include <qpdf/QPDFLogger.hh>
#include <qpdf/QPDFTokenizer.hh>
#include <qpdf/BufferInputSource.hh>
#include <qpdf/Pipeline.hh>
#include <cmath>
#include <functional>
#include <map>
#include <set>
#include <string>
#include <vector>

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

namespace {
using H = QPDFObjectHandle;
constexpr size_t InputLimit = 16u*1024u*1024u, OutputLimit = 32u*1024u*1024u;
struct Refusal { NSInteger code; };
void Need(bool ok, NSInteger code=5) { if (!ok) throw Refusal{code}; }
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
void Extents(QPDF& pdf,NSData *data,BOOL (^checkpoint)(void)) {
    std::string bytes(static_cast<char const *>(data.bytes),data.length);
    SourceScan input(bytes); size_t tokens=0;
    auto xref=pdf.getXRefTable(); Need(xref.size()<=20000,2);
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
        auto start=input.getLastOffset(); unsigned depth=1;
        while (depth) {
            auto t=next();
            if(t.getType()==QPDFTokenizer::tt_dict_open) Need(++depth<=64,2);
            if(t.getType()==QPDFTokenizer::tt_dict_close) --depth;
        }
        auto end=input.tell(); if(!next().isWord("stream")) continue;
        H d=H::parse(&pdf,bytes.substr(size_t(start),size_t(end-start))),n=d.getKey("/Length");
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
void Read(QPDF& pdf,NSData *bytes,BOOL (^checkpoint)(void)) {
    Safe(checkpoint); Need(bytes.length>0 && bytes.length<=OutputLimit,2);
    auto logger=QPDFLogger::create(); logger->setInfo(logger->discard()); logger->setWarn(logger->discard()); logger->setError(logger->discard());
    pdf.setLogger(logger); pdf.setSuppressWarnings(true); pdf.setAttemptRecovery(false); pdf.setMaxWarnings(1);
    pdf.processMemoryFile("selected-content-memory",static_cast<char const *>(bytes.bytes),bytes.length);
    Need(!pdf.isEncrypted(),8); Extents(pdf,bytes,checkpoint);
    auto xref=pdf.getXRefTable(); std::set<QPDFObjGen> visited; size_t nodes=0,budget=64u*1024u*1024u;
    std::function<void(H,unsigned)> visit=[&](H h,unsigned depth) {
        Safe(checkpoint); Need(++nodes<=200000 && depth<=96,2);
        if(h.isIndirect()) { auto entry=xref.find(h.getObjGen()); Need(entry!=xref.end() && entry->second.getType()==1); if(!visited.insert(h.getObjGen()).second) return; }
        if(h.isStream()) {
            auto raw=Stream(h); Need(raw.size()<=budget,2); budget-=raw.size();
            auto length=h.getDict().getKey("/Length"); Need(length.isInteger() && length.getIntValue()==raw.size()); visit(h.getDict(),depth+1);
        } else if(h.isDictionary()) {
            Need(h.getKeys().size()<=4096,2);
            for(auto const& key:h.getKeys()) visit(h.getKey(key),depth+1);
        } else if(h.isArray()) { Need(h.getArrayNItems()<=20000,2); for(auto item:h.getArrayAsVector()) visit(item,depth+1); }
        else Need(!h.isReserved() && !h.isOperator() && !h.isInlineImage());
        Need(!pdf.anyWarnings());
    };
    visit(pdf.getTrailer(),0);
    for(auto const& entry:xref) if(entry.second.getType()!=0) visit(pdf.getObject(entry.first),0);
    Need(!pdf.anyWarnings()); Safe(checkpoint);
}
struct Exact {
    BOOL (^checkpoint)(void);
    std::map<QPDFObjGen,QPDFObjGen> forward,reverse; size_t nodes=0;
    std::function<bool(H,H,unsigned)> special;
    bool transport=false;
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
        auto keys=a.getKeys(),other=b.getKeys(); for(auto const& key:skip) {keys.erase(key);other.erase(key);}
        Need(keys==other,9); for(auto const& key:keys) compare(a.getKey(key),b.getKey(key),depth+1);
    }
};
// qpdf 12.4.2 always synthesizes/updates /ID. Its public writer has no
// preserve-absence control. Only its OWN classic-xref trailer is rewritten here.
// The suffix is outside every stream/object/xref offset. Reparse + exact graph
// and encoded-stream proof follows; no regex/search through PDF payload bytes.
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
    NSData *result=[NSData dataWithBytes:s.data() length:s.size()]; QPDF checked; Read(checked,result,checkpoint);
    Exact proof(checkpoint); proof.dict(pdf.getTrailer(),checked.getTrailer(),0,{"/Size"});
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
    if([kind isEqual:@"uri"] || [kind isEqual:@"removeWebLink"]) {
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
    } else if([kind isEqual:@"attachment"]) {
        Keys(intent,@[@"kind",@"page",@"name",@"payload",@"bounds"]);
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
        annotations.push_back(base.makeIndirectObject(annot));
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
