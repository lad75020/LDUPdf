#import "EditingConservation.h"
#include <qpdf/QPDF.hh>
#include <qpdf/QPDFWriter.hh>
#include <qpdf/QPDFObjectHandle.hh>
#include <qpdf/QPDFPageDocumentHelper.hh>
#include <qpdf/QPDFLogger.hh>
#include <qpdf/QPDFTokenizer.hh>
#include <qpdf/BufferInputSource.hh>
#include <qpdf/Pipeline.hh>
#include <cmath>
#include <cstdint>
#include <algorithm>
#include <functional>
#include <map>
#include <set>
#include <string>
#include <vector>
#if DEBUG
#include <os/log.h>
#endif

namespace {
using H = QPDFObjectHandle;
constexpr size_t InputLimit = 16u*1024u*1024u, OutputLimit = 32u*1024u*1024u;
struct Refusal { NSInteger code; };
void Need(bool ok, NSInteger code=5) { if (!ok) throw Refusal{code}; }
void Safe(BOOL (^checkpoint)(void)) { Need(checkpoint && checkpoint(),3); }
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
bool Same(H a,H b,BOOL (^checkpoint)(void)) {
    try { Exact proof(checkpoint);proof.transport=true;proof.compare(a,b);return true; }
    catch(Refusal const& e) { if(e.code==2 || e.code==3) throw;return false; }
}
H Resources(QPDFPageObjectHelper& page) {
    H r=page.getAttribute("/Resources",false);Need(r.isDictionary());return r;
}
void SelectedSourceStreams(H page) {
    H contents=page.getKey("/Contents");if(contents.isNull()) return;
    std::vector<H> streams;
    if(contents.isStream()) streams.push_back(contents);
    else {Need(contents.isArray());Need(contents.getArrayNItems()<=32,2);streams=contents.getArrayAsVector();}
    for(H stream:streams) {
        Need(stream.isStream());
        for(auto const& key:stream.getDict().getKeys())
            Need(key=="/Length" || key=="/Filter" || key=="/DecodeParms");
    }
}
bool Neutral(H state) {
    if(!state.isDictionary()) return false;
    auto keys=state.getKeys();for(auto const& key:keys) if(key!="/Type" && key!="/BM" && key!="/CA" && key!="/ca") return false;
    if(state.hasKey("/Type") && !state.getKey("/Type").isNameAndEquals("/ExtGState")) return false;
    return state.getKey("/BM").isNameAndEquals("/Normal") && state.getKey("/CA").isNumber() && state.getKey("/CA").getNumericValue()==1 &&
        state.getKey("/ca").isNumber() && state.getKey("/ca").getNumericValue()==1;
}
// A parser over the actual generated stream. T033 may finish ONLY its new
// selected font's measured W/TJ serialization; retained tokens are not rebuilt.
// Otherwise only proven resource operands change spelling. Neutral gs removal is admitted
// exclusively for T033, whose source/actual independent observer proves default
// alpha and whose actual new text requires opaque paint.
class QPDF_DLL_CLASS Tokens final:public H::ParserCallbacks {
public:
    using H::ParserCallbacks::handleObject;
    struct Use {size_t operand,op;std::string category,name;};
    struct Show {size_t operand,op;std::string font;};
    std::vector<H> tokens;std::vector<size_t> operands;std::vector<Use> uses;
    std::vector<Show> shows;
    std::string font;std::vector<std::string> fontStack;
    void contentSize(size_t n) override {Need(n<=4u*1024u*1024u,2);}
    void handleObject(H h) override {
        Need(tokens.size()<100000 && operands.size()<64,2);tokens.push_back(h);
        if(!h.isOperator()) {Need(!h.isInlineImage() && !h.isStream());operands.push_back(tokens.size()-1);return;}
        auto op=h.getOperatorValue();
        if(op=="Tf" || op=="Do" || op=="gs") {
            Need(operands.size()==(op=="Tf"?2:1) && tokens[operands[0]].isName());
            uses.push_back({operands[0],tokens.size()-1,op=="Tf"?"/Font":op=="Do"?"/XObject":"/ExtGState",tokens[operands[0]].getName()});
            if(op=="Tf") font=tokens[operands[0]].getName();
        }
        if(op=="q") {Need(fontStack.size()<64,2);fontStack.push_back(font);}
        if(op=="Q") {Need(!fontStack.empty());font=fontStack.back();fontStack.pop_back();}
        if(op=="Tj" || op=="TJ") {Need(operands.size()==1);shows.push_back({operands[0],tokens.size()-1,font});}
        Need(op!="BI" && op!="ID" && op!="EI");operands.clear();
    }
    void handleEOF() override {Need(operands.empty());}
    bool used(std::string const& category,std::string const& name) const {
        for(auto const& u:uses) if(u.category==category && u.name==name) return true;return false;
    }
    std::string write(std::map<std::pair<std::string,std::string>,std::string> const& names,std::set<std::string> const& omit) {
        std::set<size_t> skipped;
        for(auto const& u:uses) {
            if(u.category=="/ExtGState" && omit.count(u.name)) {skipped.insert(u.operand);skipped.insert(u.op);continue;}
            auto found=names.find({u.category,u.name});Need(found!=names.end(),9);tokens[u.operand]=H::newName(found->second);
        }
        Bytes output(4u*1024u*1024u);
        for(size_t i=0;i<tokens.size();++i) if(!skipped.count(i)) {
            auto s=tokens[i].unparseBinary();output.write(reinterpret_cast<unsigned char const *>(s.data()),s.size());output.write(reinterpret_cast<unsigned char const *>("\n"),1);
        }
        return std::move(output.bytes);
    }
};
Tokens Parse(H page) {
    Tokens parser;QPDFPageObjectHelper(page).parseContents(&parser);return parser;
}
// Complete the bounded TrueType producer, not the independent verifier. The
// pinned LoadCidType2Font serializes integer advances. Bind the newly introduced
// used font by exact program/CID map/ToUnicode bytes, then write precise SFNT
// widths and dependent TJ numbers. No source font/resource is rewritten.
struct TextFont {H cid;std::string name;};
TextFont NewTextFont(H original,H page,Tokens const& parsed,NSDictionary *packet,BOOL (^checkpoint)(void)) {
    NSDictionary *plan=packet[@"plan"];NSData *font=packet[@"font"],*map=plan[@"gidMap"];NSString *cmap=plan[@"cmap"];
    Need([plan isKindOfClass:NSDictionary.class] && [font isKindOfClass:NSData.class] && font.length>0 && font.length<=262144 &&
         [map isKindOfClass:NSData.class] && map.length>=4 && map.length<=8194 && map.length%2==0 && [cmap isKindOfClass:NSString.class],9);
    auto bytes=[](NSData *d){return std::string(static_cast<char const *>(d.bytes),d.length);};
    H fonts=QPDFPageObjectHelper(page).getAttribute("/Resources",false).getKey("/Font");Need(fonts.isDictionary(),9);
    H oldFonts=QPDFPageObjectHelper(original).getAttribute("/Resources",false).getKey("/Font");
    NSArray *lines=plan[@"lines"];Need([lines isKindOfClass:NSArray.class] && lines.count>0 && lines.count<=256 && parsed.shows.size()>=lines.count,9);
    size_t first=parsed.shows.size()-lines.count;std::string name=parsed.shows[first].font;
    for(size_t i=first;i<parsed.shows.size();++i) Need(parsed.shows[i].font==name,9);
    H f=fonts.getKey(name);Need(f.isDictionary() && f.isIndirect() && f.getKey("/Subtype").isNameAndEquals("/Type0"),9);
    // Exact new binding, never a source-name rewrite or a font still used by
    // retained text. Identity comes from the real appended shows and map bytes,
    // not a font name/prefix heuristic or an assumed object number.
    Need(!oldFonts.isDictionary() || !oldFonts.hasKey(name),9);
    for(size_t i=0;i<first;++i) Need(!fonts.getKey(parsed.shows[i].font).isSameObjectAs(f),9);
    if(oldFonts.isDictionary()) for(auto const& oldName:oldFonts.getKeys()) Need(!Same(oldFonts.getKey(oldName),f,checkpoint),9);
    H descendants=f.getKey("/DescendantFonts");Need(descendants.isArray() && descendants.getArrayNItems()==1,9);
    H cid=descendants.getArrayItem(0);Need(cid.isDictionary() && cid.isIndirect(),9);
    H descriptor=cid.getKey("/FontDescriptor");Need(descriptor.isDictionary(),9);
    H program=descriptor.getKey("/FontFile2"),actualMap=cid.getKey("/CIDToGIDMap"),actualUnicode=f.getKey("/ToUnicode");
    Need(cid.getKey("/Subtype").isNameAndEquals("/CIDFontType2") && f.getKey("/Encoding").isNameAndEquals("/Identity-H") &&
         program.isStream() && Stream(program,true)==bytes(font) && actualMap.isStream() && Stream(actualMap,true)==bytes(map) &&
         actualUnicode.isStream() && Stream(actualUnicode,true)==bytes([cmap dataUsingEncoding:NSUTF8StringEncoding]),9);
    Safe(checkpoint);return {cid,name};
}
std::vector<double> SFNTWidths(NSData *font,NSData *map,BOOL (^checkpoint)(void)) {
    auto p=static_cast<uint8_t const *>(font.bytes);size_t n=font.length;
    auto u16=[&](size_t at){Need(at<=n && n-at>=2,9);return unsigned(p[at])*256+unsigned(p[at+1]);};
    auto u32=[&](size_t at){return uint32_t(u16(at))*65536+u16(at+2);};
    Need(n>=12 && u32(0)==0x00010000,9);unsigned count=u16(4);Need(count>0 && count<=128 && 12+count*16<=n,9);
    std::map<uint32_t,std::pair<size_t,size_t>> tables;
    for(unsigned i=0;i<count;++i) {
        Safe(checkpoint);size_t at=12+i*16,start=u32(at+8),length=u32(at+12);
        Need(start<=n && length<=n-start && tables.emplace(u32(at),std::make_pair(start,length)).second,9);
    }
    auto table=[&](uint32_t tag,size_t minimum){auto it=tables.find(tag);Need(it!=tables.end() && it->second.second>=minimum,9);return it->second;};
    auto head=table(0x68656164,54),hhea=table(0x68686561,36),maxp=table(0x6d617870,6),hmtx=table(0x686d7478,4);
    unsigned units=u16(head.first+18),metrics=u16(hhea.first+34),glyphs=u16(maxp.first+4);
    Need(units>0 && metrics>0 && metrics<=glyphs && metrics*4<=hmtx.second,9);
    auto gids=static_cast<uint8_t const *>(map.bytes);std::vector<double> widths;
    for(size_t i=0;i<map.length;i+=2) {
        Safe(checkpoint);unsigned gid=unsigned(gids[i])*256+unsigned(gids[i+1]);Need(gid<glyphs,9);
        widths.push_back(double(u16(hmtx.first+std::min(gid,metrics-1)*4))*1000/double(units));
    }
    return widths;
}
TextFont AuthorTextMetrics(H original,H page,Tokens& parsed,NSDictionary *packet,BOOL (^checkpoint)(void)) {
    TextFont font=NewTextFont(original,page,parsed,packet,checkpoint);
    NSDictionary *plan=packet[@"plan"];NSArray *lines=plan[@"lines"];NSNumber *size=packet[@"size"];
    Need([lines isKindOfClass:NSArray.class] && lines.count>0 && lines.count<=256 && [size isKindOfClass:NSNumber.class],9);
    double points=size.doubleValue;Need(std::isfinite(points) && points>0 && points<=1296,9);
    auto widths=SFNTWidths(packet[@"font"],plan[@"gidMap"],checkpoint);
    size_t lineIndex=0;
    for(auto const& show:parsed.shows) if(show.font==font.name) {
        Safe(checkpoint);Need(lineIndex<lines.count,9);NSDictionary *line=lines[lineIndex++];
        NSArray *codes=line[@"codes"],*positions=line[@"positions"];
        Need([codes isKindOfClass:NSArray.class] && codes.count>0 && codes.count<=4096 &&
             [positions isKindOfClass:NSArray.class] && positions.count+1==codes.count,9);
        H payload=parsed.tokens[show.operand];std::vector<H> parts;
        if(parsed.tokens[show.op].getOperatorValue()=="Tj") {Need(payload.isString(),9);parts.push_back(payload);}
        else {Need(payload.isArray(),9);parts=payload.getArrayAsVector();}
        // Prove actual generated glyphs before finishing their serialization.
        // TJ is authored from the same accepted Core Text plan because its
        // numbers depend on W. Retained operators are never reconstructed.
        size_t index=0;
        for(auto part:parts) {
            if(part.isNumber()){Need(std::isfinite(part.getNumericValue()),9);continue;}
            Need(part.isString(),9);auto bytes=part.getStringValue();Need(bytes.size()%2==0,9);
            for(size_t i=0;i<bytes.size();i+=2) {
                Safe(checkpoint);unsigned cid=unsigned(uint8_t(bytes[i]))*256+unsigned(uint8_t(bytes[i+1]));
                Need(index<codes.count && cid>0 && cid<widths.size() && [codes[index] unsignedIntValue]==cid,9);
                ++index;
            }
        }
        Need(index==codes.count,9);
        H exact=H::newArray();double previous=0;
        for(NSUInteger i=0;i<codes.count;++i) {
            if(i%64==0) Safe(checkpoint);
            unsigned cid=[codes[i] unsignedIntValue];Need(cid>0 && cid<widths.size(),9);
            double position=i?[positions[i-1] doubleValue]:0;Need(std::isfinite(position),9);
            if(i) {unsigned prior=[codes[i-1] unsignedIntValue];exact.appendItem(H::newReal(widths[prior]-(position-previous)*1000/points,10));}
            std::string bytes;bytes.push_back(char(cid>>8));bytes.push_back(char(cid&255));exact.appendItem(H::newString(bytes));previous=position;
        }
        parsed.tokens[show.operand]=exact;parsed.tokens[show.op]=H::newOperator("TJ");
    }
    Need(lineIndex==lines.count,9);
    // CID 0 plus 4096 admitted glyphs needs 4097 precise widths. Keep
    // every W subarray within the existing independent verifier's 4096 cap.
    H w=H::newArray();
    for(size_t start=0;start<widths.size();start+=4096) {
        H list=H::newArray();size_t end=std::min(start+4096,widths.size());
        for(size_t i=start;i<end;++i) {if(i%64==0) Safe(checkpoint);list.appendItem(H::newReal(widths[i],10));}
        w.appendItem(H::newInteger(start));w.appendItem(list);
    }
    font.cid.replaceKey("/W",w);
    return font;
}
#if DEBUG
// Corrupt only the actual newly introduced selected font/show AFTER metric
// authoring. The raw controls flow through conservation without re-authoring;
// final controls run after its successful save. Neither restores source data.
void TextMetricLoss(TextFont font,Tokens& parsed,bool position) {
    if(!position) {
        H w=font.cid.getKey("/W");Need(w.isArray() && w.getArrayNItems()>=2 && w.getArrayNItems()%2==0,4);
        for(int i=0;i<w.getArrayNItems();i+=2) {
            H start=w.getArrayItem(i),list=w.getArrayItem(i+1);
            Need(start.isInteger() && list.isArray() && list.getArrayNItems()>0 && list.getArrayNItems()<=4096,4);
            // Bind the fault to CID 1, independent of W chunk boundaries.
            auto first=start.getIntValue();Need(first>=0,4);
            if(first<=1 && first+list.getArrayNItems()>1) {
                int index=int(1-first);Need(list.getArrayItem(index).isNumber(),4);
                list.setArrayItem(index,H::newReal(list.getArrayItem(index).getNumericValue()+1,10));return;
            }
        }
        Need(false,4);
    }
    for(auto const& show:parsed.shows) if(show.font==font.name) {
        H payload=parsed.tokens[show.operand];Need(payload.isArray(),4);
        for(int i=0;i<payload.getArrayNItems();++i) if(payload.getArrayItem(i).isNumber()) {
            payload.setArrayItem(i,H::newReal(payload.getArrayItem(i).getNumericValue()+1,10));return;
        }
    }
    Need(false,4);
}
#endif
#include "../PresentationSupport/PresentationConservation.h"
NSData *Conserve(NSData *source,NSData *candidate,NSInteger selected,bool text,NSDictionary *authoredText,BOOL (^checkpoint)(void)
#if DEBUG
    , NSInteger rawLoss
#endif
) {
    Need(source.length<=InputLimit,2);QPDF original,generated,base;
    Read(original,source,checkpoint);Read(generated,candidate,checkpoint);Read(base,source,checkpoint);
    auto oldPages=QPDFPageDocumentHelper(original).getAllPages(),nextPages=QPDFPageDocumentHelper(generated).getAllPages(),basePages=QPDFPageDocumentHelper(base).getAllPages();
    Need(oldPages.size()==nextPages.size() && !oldPages.empty() && oldPages.size()<=1000 && selected>=0 && size_t(selected)<oldPages.size(),9);
    // Mandatory admission at the conservation boundary too. A raw producer or
    // future caller cannot bypass the independent source-side preflight.
    SelectedSourceStreams(oldPages[size_t(selected)].getObjectHandle());
#if DEBUG
    // Existing closed T033 loss modes now exercise the RAW post-PDFium bytes,
    // before conservation could hide damage. This action has no Release or wire
    // representation. It never touches source, and refuses if its target is absent.
    if(rawLoss==1 || rawLoss==2 || rawLoss==6) {
        Need((text && (rawLoss==1 || rawLoss==2)) || rawLoss==6);
        if(rawLoss==1) {
            H info=generated.getTrailer().getKey("/Info");Need(info.isDictionary() && info.hasKey("/Title"));info.removeKey("/Title");
        } else if(rawLoss==6) {
            H sourceStates=Resources(oldPages[size_t(selected)]).getKey("/ExtGState");
            // Only the explicitly armed DEBUG route recognizes this owned input
            // shape. Names select the batch, never establish provenance: below
            // we discover the source use/alias and genuine raw new-state refs.
            // Other mode-6 inputs keep the original XObject fault verbatim.
            if(!text && sourceStates.isDictionary() &&
               (sourceStates.hasKey("/SrcActive0") || sourceStates.hasKey("/SrcAlias0"))) {
                try {
                    Safe(checkpoint);
                    H oldPage=oldPages[size_t(selected)].getObjectHandle();
                    H rawPage=nextPages[size_t(selected)].getObjectHandle();
                    Tokens before=Parse(oldPage),after=Parse(rawPage);
                    H rawStates=Resources(nextPages[size_t(selected)]).getKey("/ExtGState");
                    Need(rawStates.isDictionary(),4);
                    std::string active,alias,fresh;
                    for(auto const& name:sourceStates.getKeys()) {
                        Safe(checkpoint);H state=sourceStates.getKey(name);
                        if(!state.isIndirect() || !Neutral(state) || !before.used("/ExtGState",name)) continue;
                        for(auto const& other:sourceStates.getKeys()) {
                            Safe(checkpoint);
                            if(other!=name && !before.used("/ExtGState",other) &&
                               state.isSameObjectAs(sourceStates.getKey(other))) {
                                Need(active.empty(),4);active=name;alias=other;
                            }
                        }
                    }
                    Need(!active.empty() && !alias.empty() && rawStates.hasKey(active) &&
                         Same(sourceStates.getKey(active),rawStates.getKey(active),checkpoint),4);
                    for(auto const& name:rawStates.getKeys()) {
                        Safe(checkpoint);H state=rawStates.getKey(name);
                        if(sourceStates.hasKey(name) || !state.isIndirect() || !Neutral(state) ||
                           !after.used("/ExtGState",name)) continue;
                        bool retainedAlias=false;
                        for(auto const& oldName:sourceStates.getKeys()) {
                            Safe(checkpoint);
                            if(rawStates.hasKey(oldName) && state.isSameObjectAs(rawStates.getKey(oldName))) retainedAlias=true;
                        }
                        if(!retainedAlias && Same(sourceStates.getKey(active),state,checkpoint)) {
                            Need(fresh.empty(),4);fresh=name;
                        }
                    }
                    Need(!fresh.empty(),4);
                    // FIRST prove the untouched actual SDK serialization. A
                    // failure here is setup error 4, never expected fidelity 9.
                    Need(Conserve(source,candidate,selected,text,authoredText,checkpoint,0).length>0,4);
                    // Exactly FOUR independent memory-only mutations. Every row
                    // reparses actual RAW bytes, proves a serialized normal, then
                    // changes one field/association. Re-entry depth is ONE with
                    // loss=0: no SDK/native lane/reservation or stage is entered.
                    // Row-local QPDF graphs and autoreleased bytes die each turn.
                    for(unsigned row=0;row<4;++row) {
                        @autoreleasepool {
                            Safe(checkpoint);QPDF control;Read(control,candidate,checkpoint);
                            auto pages=QPDFPageDocumentHelper(control).getAllPages();
                            H page=pages[size_t(selected)].getObjectHandle();
                            H resources=Resources(pages[size_t(selected)]).shallowCopy();
                            H states=resources.getKey("/ExtGState").shallowCopy();
                            Need(states.isDictionary() && states.hasKey(active) && states.hasKey(fresh),4);
                            if(row==3) {
                                // An inactive original alias may legitimately be
                                // absent from RAW. Restore its SOURCE name onto
                                // the SAME retained RAW ref for this paired normal,
                                // not onto the distinct generated wrapper.
                                if(states.hasKey(alias)) Need(states.getKey(alias).isSameObjectAs(states.getKey(active)),4);
                                else states.replaceKey(alias,states.getKey(active));
                            }
                            resources.replaceKey("/ExtGState",states);page.replaceKey("/Resources",resources);
                            NSData *normal=Write(control,checkpoint);
                            Need(Conserve(source,normal,selected,text,authoredText,checkpoint,0).length>0,4);
                            QPDF mutant;Read(mutant,normal,checkpoint);
                            auto mutantPages=QPDFPageDocumentHelper(mutant).getAllPages();
                            H changed=Resources(mutantPages[size_t(selected)]).getKey("/ExtGState");
                            Tokens use=Parse(mutantPages[size_t(selected)].getObjectHandle());
                            H newState=changed.getKey(fresh),originalState=changed.getKey(active);
                            Need(newState.isIndirect() && originalState.isIndirect() && Neutral(newState) &&
                                 use.used("/ExtGState",fresh) && !newState.isSameObjectAs(originalState) &&
                                 Same(sourceStates.getKey(active),newState,checkpoint) &&
                                 Same(sourceStates.getKey(active),originalState,checkpoint),4);
                            const std::string inactive="/T038RawInactiveGS";
                            if(row==0) {
                                Need(!changed.hasKey(inactive) && !sourceStates.hasKey(inactive) && !use.used("/ExtGState",inactive),4);
                                changed.replaceKey(inactive,mutant.makeIndirectObject(newState.shallowCopy()));
                            } else if(row==1) {
                                newState.replaceKey("/CA",H::newReal(0.5,1));
                            } else if(row==2) {
                                Need(before.used("/ExtGState",active),4);changed.removeKey(active);
                            } else {
                                Need(changed.hasKey(alias) && changed.getKey(alias).isSameObjectAs(originalState) &&
                                     sourceStates.getKey(alias).isSameObjectAs(sourceStates.getKey(active)),4);
                                changed.replaceKey(alias,mutant.makeIndirectObject(originalState.shallowCopy()));
                            }
                            NSData *damaged=Write(mutant,checkpoint);
                            QPDF observed;Read(observed,damaged,checkpoint);
                            auto observedPages=QPDFPageDocumentHelper(observed).getAllPages();
                            H actual=Resources(observedPages[size_t(selected)]).getKey("/ExtGState");
                            Tokens actualUse=Parse(observedPages[size_t(selected)].getObjectHandle());
                            // Confirm the intended guard's inputs survived RAW
                            // transport. These use the existing parser/Neutral/
                            // Same/Exact helpers, not a second verification oracle.
                            if(row==0) {
                                H added=actual.getKey(inactive);Need(added.isIndirect() && Neutral(added) && !actualUse.used("/ExtGState",inactive),4);
                                for(auto const& name:actual.getKeys()) if(name!=inactive)
                                    Need(!added.isSameObjectAs(actual.getKey(name)),4);
                            } else if(row==1) {
                                Need(actualUse.used("/ExtGState",fresh) && !Neutral(actual.getKey(fresh)) &&
                                     !actual.getKey(fresh).isSameObjectAs(actual.getKey(active)),4);
                            } else if(row==2) {
                                Need(!actual.hasKey(active) && before.used("/ExtGState",active) &&
                                     actualUse.used("/ExtGState",fresh) && Neutral(actual.getKey(fresh)) &&
                                     Same(sourceStates.getKey(active),actual.getKey(fresh),checkpoint),4);
                            } else {
                                Need(!actual.getKey(active).isSameObjectAs(actual.getKey(alias)) &&
                                     !actual.getKey(fresh).isSameObjectAs(actual.getKey(alias)) &&
                                     Same(sourceStates.getKey(alias),actual.getKey(alias),checkpoint),4);
                                Exact aliasProof(checkpoint);aliasProof.compare(sourceStates.getKey(active),actual.getKey(active));
                                bool splitRefused=false;
                                try {aliasProof.compare(sourceStates.getKey(alias),actual.getKey(alias));}
                                catch(Refusal const& failure) {if(failure.code!=9) throw;splitRefused=true;}
                                Need(splitRefused,4);
                            }
                            bool refused=false;
                            try {(void)Conserve(source,damaged,selected,text,authoredText,checkpoint,0);}
                            catch(Refusal const& failure) {if(failure.code!=9) throw;refused=true;}
                            Need(refused,4);
                        }
                    }
                } catch(Refusal const& failure) {
                    if(failure.code==2 || failure.code==3) throw;
                    throw Refusal{4}; // Includes normal/setup/target/unexpected-success failure.
                } catch(...) {throw Refusal{4};}
                // All-or-nothing receipt: emit nothing unless ALL four controls
                // passed and ALL four RAW mutants refused at conservation. The
                // existing terminal operation/PID observation supplies linkage.
                os_log_t log=os_log_create("com.lad75020.LDUPdf","T038RawGSQualification");
                os_log_error(log,"T038_RAW_GS_CONTROL new-inactive-neutral normal=1 refused=1 code=9 target=newStateUse");
                os_log_error(log,"T038_RAW_GS_CONTROL new-active-nonneutral normal=1 refused=1 code=9 target=newNeutralGrammar");
                os_log_error(log,"T038_RAW_GS_CONTROL active-original-omission normal=1 refused=1 code=9 target=activeCounterpart");
                os_log_error(log,"T038_RAW_GS_CONTROL original-alias-split normal=1 refused=1 code=9 target=ExactAlias");
                throw Refusal{9};
            }
            bool changed=false;
            for(size_t p=0;p<nextPages.size() && !changed;++p) if(p!=size_t(selected)) {
                H resources=Resources(nextPages[p]),x=resources.getKey("/XObject");
                if(!x.isDictionary() || x.getKeys().empty()) continue;
                // Spoof the measured FX prefix: a familiar name alone must
                // never authorize an unused/unrelated untouched-page object.
                Need(!x.hasKey("/FXX999"));
                H injected=generated.newStream("q Q\n");
                injected.getDict().replaceKey("/Length",H::newInteger(4));
                injected.getDict().replaceKey("/Type",H::newName("/XObject"));
                injected.getDict().replaceKey("/Subtype",H::newName("/Form"));
                injected.getDict().replaceKey("/BBox",H::parse("[0 0 1 1]"));
                injected.getDict().replaceKey("/Resources",H::newDictionary());
                H entries=x.shallowCopy();entries.replaceKey("/FXX999",injected);
                H isolated=resources.shallowCopy();isolated.replaceKey("/XObject",entries);
                nextPages[p].getObjectHandle().replaceKey("/Resources",isolated);changed=true;
            }
            Need(changed);
        } else {
            bool changed=false;
            for(size_t p=0;p<nextPages.size() && !changed;++p) if(p!=size_t(selected)) {
                H x=Resources(nextPages[p]).getKey("/XObject");if(!x.isDictionary()) continue;
                for(auto const& name:x.getKeys()) {
                    H image=x.getKey(name);if(!image.isStream() || !image.getDict().getKey("/Subtype").isNameAndEquals("/Image")) continue;
                    auto pixels=Stream(image,true);Need(!pixels.empty());pixels[0]=char(static_cast<unsigned char>(pixels[0])^0xff);
                    image.replaceStreamData(pixels,H::newNull(),H::newNull());changed=true;break;
                }
            }
            Need(changed);
        }
        NSData *damaged=Write(generated,checkpoint);QPDF observed;Read(observed,damaged,checkpoint);
        // Re-enter this same synchronous memory helper ONCE with fault disabled;
        // no NativeStage call, process lock, PDFium owner or library is entered.
        return Conserve(source,damaged,selected,text,authoredText,checkpoint,0);
    }
#endif
    const size_t pageIndex=size_t(selected);H oldPage=oldPages[pageIndex].getObjectHandle(),nextPage=nextPages[pageIndex].getObjectHandle(),basePage=basePages[pageIndex].getObjectHandle();
    H oldResources=Resources(oldPages[pageIndex]),nextResources=Resources(nextPages[pageIndex]),baseResources=Resources(basePages[pageIndex]);
    Tokens before=Parse(oldPage),after=Parse(nextPage);
    if(authoredText) {
        Need(text,9);
        TextFont font=AuthorTextMetrics(oldPage,nextPage,after,authoredText,checkpoint);
        (void)font;
#if DEBUG
        if(rawLoss==7 || rawLoss==8) TextMetricLoss(font,after,rawLoss==8);
#endif
    }
#if DEBUG
    else Need(rawLoss<7,4);
#endif
    std::map<std::pair<std::string,std::string>,std::string> names;
    std::map<std::pair<std::string,std::string>,std::string> retained;
    std::set<std::string> omitted;
    H resultResources=baseResources.shallowCopy();
    // Prove candidate resource payload before selecting original encoded bytes.
    // Present damaged inactive entries refuse; only genuinely absent or
    // rewritten resource bindings can be conserved. All actual new resources
    // must be referenced by actual generated Tf/Do/gs operands.
    auto oldCategories=oldResources.getKeys(),nextCategories=nextResources.getKeys();
    for(auto const& category:nextCategories) {
        if(category!="/Font" && category!="/XObject" && category!="/ExtGState") {
            Need(oldResources.hasKey(category) && Same(oldResources.getKey(category),nextResources.getKey(category),checkpoint),9);continue;
        }
        H existing=oldResources.getKey(category),actual=nextResources.getKey(category),output=baseResources.getKey(category);
        Need(actual.isDictionary() && (existing.isNull() || existing.isDictionary()) && (output.isNull() || output.isDictionary()),9);
        H entries=output.isNull()?H::newDictionary():output.shallowCopy();
        for(auto const& name:actual.getKeys()) {
            Safe(checkpoint);H value=actual.getKey(name);std::vector<std::string> matches;
            bool newNeutral=false;
            if(!text && category=="/ExtGState" && existing.isDictionary() && existing.hasKey(name))
                Need(Same(existing.getKey(name),value,checkpoint),9);
            if(!text && category=="/ExtGState" && (!existing.isDictionary() || !existing.hasKey(name))) {
                // A new name may alias a retained raw object. Otherwise it is
                // a distinct generated state, even when its payload equals one
                // or several distinct ORIGINAL neutral states. Classify before
                // payload matching; never fold that new identity into retained.
                bool retainedAlias=false;
                if(existing.isDictionary()) for(auto const& oldName:existing.getKeys())
                    if(actual.hasKey(oldName) && value.isSameObjectAs(actual.getKey(oldName))) retainedAlias=true;
                if(!retainedAlias) {
                    Need(value.isIndirect() && after.used(category,name) && Neutral(value),9);
                    if(existing.isDictionary()) for(auto const& oldName:existing.getKeys())
                        if(Same(existing.getKey(oldName),value,checkpoint)) {
                            if(actual.hasKey(oldName)) Need(Same(existing.getKey(oldName),actual.getKey(oldName),checkpoint),9);
                            else Need(!before.used(category,oldName),9);
                        }
                    // Active originals require their own unchanged raw name.
                    // Only a source-inactive omitted binding uses the existing
                    // omission rule; the base retains its exact object/aliases.
                    // Full proof below still rejects changed or split bindings.
                    newNeutral=true;
                }
            }
            if(!newNeutral && existing.isDictionary()) for(auto const& oldName:existing.getKeys()) if(Same(existing.getKey(oldName),value,checkpoint)) matches.push_back(oldName);
            std::string originalName;
            if(std::find(matches.begin(),matches.end(),name)!=matches.end()) originalName=name;
            else if(!matches.empty()) {
                originalName=matches[0];for(auto const& match:matches) Need(existing.getKey(match).isSameObjectAs(existing.getKey(originalName)),9);
            }
            if(!originalName.empty()) {
                names[{category,name}]=originalName;retained[{category,name}]=originalName;continue;
            }
            Need(after.used(category,name),9);
            if(text && category=="/ExtGState") {Need(Neutral(value),9);omitted.insert(name);continue;}
            if(category=="/ExtGState") Need(Neutral(value),9);
            else if(category=="/Font") Need(text && value.isDictionary() && value.getKey("/Subtype").isNameAndEquals("/Type0"),9);
            else Need(!text && value.isStream() && (value.getDict().getKey("/Subtype").isNameAndEquals("/Image") || value.getDict().getKey("/Subtype").isNameAndEquals("/Form")),9);
            std::string fresh=name;
            if(entries.hasKey(fresh)) {
                bool found=false;for(unsigned i=1;i<=4096;++i) {fresh="/LDUPdfSelected"+std::to_string(i);if(!entries.hasKey(fresh)){found=true;break;}}Need(found,2);
            }
            Need(value.isIndirect(),9);entries.replaceKey(fresh,base.copyForeignObject(value));names[{category,name}]=fresh;
        }
        if(!entries.getKeys().empty()) resultResources.replaceKey(category,entries);
    }
    for(auto const& category:oldCategories) {
        if(category!="/Font" && category!="/XObject" && category!="/ExtGState") Need(nextResources.hasKey(category),9);
        else {
            H old=oldResources.getKey(category);Need(old.isDictionary());
            for(auto const& name:old.getKeys()) {
                H actual=nextResources.getKey(category);
                // A changed same-name inactive payload is corruption, not an
                // unused-binding omission. It must never be overwritten away.
                if(actual.isDictionary() && actual.hasKey(name) && !after.used(category,name)) Need(Same(old.getKey(name),actual.getKey(name),checkpoint),9);
            }
        }
    }
    if(text && !omitted.empty()) {
        for(auto const& use:before.uses) if(use.category=="/ExtGState") Need(Neutral(oldResources.getKey(use.category).getKey(use.name)),9);
        for(auto const& use:after.uses) if(use.category=="/ExtGState") Need(Neutral(nextResources.getKey(use.category).getKey(use.name)),9);
    }
    // Full ORIGINAL -> raw SDK graph proof, including reachable annotations,
    // forms, Info, catalog, page tree and sharing. Selected content is adopted
    // verbatim modulo the proven names/neutral wrappers, then independently
    // checked by the existing Swift text/image observers before staging.
    Exact proof(checkpoint);proof.transport=true;
    auto resourceProof=[&](size_t p,H a,H b,unsigned depth) {
        Need(a.isDictionary() && b.isDictionary(),9);
        for(auto const& category:a.getKeys()) {
            H left=a.getKey(category),right=b.getKey(category);
            if(category!="/Font" && category!="/XObject" && category!="/ExtGState") {proof.compare(left,right,depth+1);continue;}
            Need(left.isDictionary(),9);
            if(p==pageIndex) {
                if(right.isDictionary()) for(auto const& name:right.getKeys()) {
                    auto found=retained.find({category,name});if(found!=retained.end()) proof.compare(left.getKey(found->second),right.getKey(name),depth+1);
                }
            } else {
                Need(right.isDictionary(),9);
                if(category=="/XObject") {
                    // Exact original entries/sharing remain mandatory. The
                    // measured text save adds FXX aliases through the SAME
                    // original shared Resources dictionary. Admit only an
                    // actually used selected alias of a retained raw object,
                    // never an arbitrary unused/new XObject or payload.
                    for(auto const& name:left.getKeys()) {Need(right.hasKey(name),9);proof.compare(left.getKey(name),right.getKey(name),depth+1);}
                    H selectedEntries=nextResources.getKey(category);
                    for(auto const& alias:right.getKeys()) if(!left.hasKey(alias)) {
                        Need(a.isSameObjectAs(oldResources) && alias.rfind("/FXX",0)==0 &&
                             selectedEntries.isDictionary() && selectedEntries.hasKey(alias) &&
                             selectedEntries.getKey(alias).isSameObjectAs(right.getKey(alias)) && after.used(category,alias),9);
                        bool retainedAlias=false;
                        for(auto const& originalName:left.getKeys()) if(right.getKey(originalName).isSameObjectAs(right.getKey(alias))) retainedAlias=true;
                        Need(retainedAlias,9);
                    }
                    continue;
                }
                for(auto const& name:left.getKeys()) {Need(right.hasKey(name),9);proof.compare(left.getKey(name),right.getKey(name),depth+1);}
            }
        }
        if(p!=pageIndex) for(auto const& category:b.getKeys()) {
            H left=a.getKey(category),right=b.getKey(category);
            if(category!="/Font" && category!="/ExtGState") {Need(a.hasKey(category),9);continue;}
            Need(right.isDictionary(),9);
            for(auto const& name:right.getKeys()) if(left.isNull() || !left.hasKey(name)) {
                // Exactly the diagnosed PDFium FX aliases leaked from this
                // selected page's generated resources, never an arbitrary new
                // untouched-page resource or reconstructed missing payload.
                auto prefix=category=="/Font"?"/FXF":"/FXE";H selectedEntries=nextResources.getKey(category);
                Need(name.rfind(prefix,0)==0 && selectedEntries.isDictionary() && selectedEntries.hasKey(name) &&
                     right.getKey(name).isSameObjectAs(selectedEntries.getKey(name)) && after.used(category,name),9);
            }
        }
    };
    proof.special=[&](H a,H b,unsigned depth) {
        for(size_t p=0;p<oldPages.size();++p) if(a.isSameObjectAs(oldPages[p].getObjectHandle())) {
            Need(b.isSameObjectAs(nextPages[p].getObjectHandle()),9);
            proof.dict(a,b,depth+1,p==pageIndex?std::set<std::string>{"/Resources","/Contents"}:std::set<std::string>{"/Resources"});
            resourceProof(p,Resources(oldPages[p]),Resources(nextPages[p]),depth+1);return true;
        } return false;
    };
    H sourceTrailer=original.getTrailer(),rawTrailer=generated.getTrailer();
    std::set<std::string> trailerBookkeeping{"/Size"};
    if(!Same(sourceTrailer.getKey("/ID"),rawTrailer.getKey("/ID"),checkpoint)) {
        // The captured pinned PDFium full-save produces a new 16-byte ID.
        // Admit only that measured transport change in the RAW candidate;
        // Write(base) below still preserves the ORIGINAL ID/absence exactly.
        H nextID=rawTrailer.getKey("/ID");
        Need(nextID.isArray() && nextID.getArrayNItems()==2,9);
        H first=nextID.getArrayItem(0),second=nextID.getArrayItem(1);
        Need(first.isString() && second.isString() && second.getStringValue().size()==16,9);
        if(sourceTrailer.hasKey("/ID")) {
            H oldID=sourceTrailer.getKey("/ID");
            Need(oldID.isArray() && oldID.getArrayNItems()==2 && oldID.getArrayItem(0).isString() &&
                 oldID.getArrayItem(1).isString() && first.getStringValue()==oldID.getArrayItem(0).getStringValue(),9);
        } else {
            Need(first.getStringValue().size()==16 && first.getStringValue()==second.getStringValue(),9);
        }
        trailerBookkeeping.insert("/ID");
    }
    proof.dict(sourceTrailer,rawTrailer,0,trailerBookkeeping);
    Safe(checkpoint);
    basePage.replaceKey("/Resources",resultResources);
    basePage.replaceKey("/Contents",base.newStream(after.write(names,omitted)));
    // Every unselected graph/encoded stream is still the ORIGINAL graph.
    // Write reparses and checks exact encoded bytes and reference topology.
    NSData *result=Write(base,checkpoint);
#if DEBUG
    if(rawLoss==9 || rawLoss==10) {
        try {
            QPDF final;Read(final,result,checkpoint);auto pages=QPDFPageDocumentHelper(final).getAllPages();
            H page=pages[pageIndex].getObjectHandle();Tokens actual=Parse(page);
            TextFont font=NewTextFont(oldPage,page,actual,authoredText,checkpoint);
            TextMetricLoss(font,actual,rawLoss==10);
            // This final candidate already passed conservation. Only the selected
            // generated stream operand (or W) changes; all dictionary keys survive.
            if(rawLoss==10) {
                H contents=page.getKey("/Contents");Need(contents.isStream(),4);
                std::map<std::pair<std::string,std::string>,std::string> identity;
                for(auto const& use:actual.uses) identity[{use.category,use.name}]=use.name;
                contents.replaceStreamData(actual.write(identity,{}),H::newNull(),H::newNull());
            }
            result=Write(final,checkpoint);
        } catch(Refusal const& failure) {
            // A missing/ambiguous fault target is not a green fidelity refusal.
            // Only the downstream independent verifier may report review here.
            if(failure.code==2 || failure.code==3) throw;
            throw Refusal{4};
        }
    }
#endif
    return result;
}
}
NSData *LDUPdfConserveEditing(NSData *source,NSData *generated,NSInteger selectedPage,bool text,NSDictionary *authoredText,BOOL (^checkpoint)(void),NSInteger& code
#if DEBUG
    , NSInteger qualificationRawLoss
#endif
) {
    @try {try {code=0;return Conserve(source,generated,selectedPage,text,authoredText,checkpoint
#if DEBUG
        , qualificationRawLoss
#endif
    );}catch(Refusal const& e){code=e.code;}catch(...){code=4;}}
    @catch(NSException *) {code=4;}return nil;
}
NSData *LDUPdfConservePresentation(NSData *source,NSData *generated,NSDictionary *plan,BOOL (^checkpoint)(void),NSInteger& code
#if DEBUG
    ,NSInteger rawLoss
#endif
) {
    @try {try {code=0;return ConservePresentation(source,generated,plan,checkpoint
#if DEBUG
        ,rawLoss
#endif
    );}catch(Refusal const& e){code=e.code;}catch(...){code=4;}}
    @catch(NSException *) {code=4;}return nil;
}
