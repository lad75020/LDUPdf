// Compile the production implementation, with refusal probes only in this TU.
// Signed-worker integration remains a separate qualification gate.
#if DEBUG
// Local to this TU: Swift's T035_TEST_HOST does NOT define a C++ macro.
#define LDUPDF_HEAD21_JOIN_TEST_TU 1
#endif
#import "../../LDUPdfDocumentWorker/PlatformPDFAdapter/SelectedContentAuthoring/SelectedContentAuthoring.mm"
#undef LDUPDF_HEAD21_JOIN_TEST_TU

#if DEBUG
namespace {
struct Head21JoinCall {
    LDUPdfHead21JoinQualificationMode mode;
    bool constructed=false,soleDifference=false,proofRefused=false;
    unsigned firstGate=0;NSInteger refusalCode=0;
    const char *phase="none";
    NSData *before=nil,*after=nil;
    explicit Head21JoinCall(LDUPdfHead21JoinQualificationMode mode):mode(mode) {}
};
// Pointer only; its call-owned pointee is restored on every C++/ObjC exit.
thread_local Head21JoinCall *head21JoinCall=nullptr;
struct Head21JoinScope {
    explicit Head21JoinScope(Head21JoinCall& call) {Need(!head21JoinCall,9);head21JoinCall=&call;}
    ~Head21JoinScope() {head21JoinCall=nullptr;}
    Head21JoinScope(Head21JoinScope const&)=delete;
    Head21JoinScope& operator=(Head21JoinScope const&)=delete;
};
std::string Head21JoinEncoded(bool fault) {
    // Both are valid 119-byte zlib streams. The mutant is generated, not padded
    // by hand: compressobj(4, DEFLATED, 15, 1, Z_FILTERED), initial
    // flush(Z_SYNC_FLUSH), compress(exact join0 program), flush(Z_FINISH).
    // Independent Python zlib proof: exact 170 decoded bytes, EOF, no tail.
    NSString *text=fault?
        @"eF4AAAD//22MIRICMRDA/L0iH7iy293rFl2H61TwAAbDcMwUw/cxJxC4iCSTzkQQVAtb4X3nyovMB+WC8ODUhtIGiiCMxjxQWS2zWua2Ly64sKMuVOHJoP81UdMktRSqpPAc9bdS8yRbxBKWTP0cx6l/AcQmItE=":
        @"eAFljLEOgzAQQ3e+wj/QcM6FXDpn64Yy8AFVFwSV6NLf7xU6VEJ3tjw8e8OIDeJHZgwZrwcmPBHxBnFzzehrI2rz/OVa9cIRiYvGXfe1SwL/FXQvggVtnz6ToDJIydmxYCla+W9RU5DBrDMNynS139L4AcSwItI=";
    // Check each inert constant against its authoritative digest before use.
    NSData *data=[[NSData alloc] initWithBase64EncodedString:text options:0];
    Need(data.length==119,9);
    std::string bytes(static_cast<char const *>(data.bytes),data.length);
    ReviewDigest(bytes,fault?"8aa1fcea1421680b53c16652270a5301e1d6c11a99ddd1dc8a95232087afc70b":
        "d180ccecd96a6fba0ccea5766fab7abb1676eae86030a6020a7f1af619f59582");
    return bytes;
}
H Head21JoinAP(H annotation) {
    Need(annotation.isDictionary() && annotation.getKey("/Subtype").isNameAndEquals("/Line") &&
        annotation.getKey("/NM").isString() && annotation.getKey("/NM").getUTF8Value()=="070CF6D9-A2C1-428C-AAC8-3EAA41BBBA1C",9);
    H ap=annotation.getKey("/AP"),normal=ap.getKey("/N");
    Need(ap.isDictionary() && ap.getKeys()==std::set<std::string>{"/N"} && normal.isIndirect() && normal.isStream(),9);
    return normal;
}
H Head21JoinAP(QPDF& pdf) {
    auto pages=QPDFPageDocumentHelper(pdf).getAllPages();Need(pages.size()==2,9);
    H annots=pages[1].getObjectHandle().getKey("/Annots");Need(annots.isArray() && annots.getArrayNItems()==6,9);
    return Head21JoinAP(annots.getArrayItem(5));
}
void Head21JoinProgram(H normal,bool fault) {
    Need(Stream(normal)==Head21JoinEncoded(fault),9);
    ReviewDigest(Stream(normal,true),fault?"16c445e4db175f07533b2a8c232d9d16c92969e5b2effc51a23d3551e0b41c32":
        "bc2ec4159d99c4db9ea202ca9bd1402b9e12cf7304d770a21e99ecdb66b4d31a");
}
// Construction witness only, never used instead of either production Exact.
// The one stream exception still compares its COMPLETE dictionary/resources,
// including Length/Filter, and Exact retains its bijective alias maps.
void Head21JoinSoleDifference(H expected,H changed,H oldAP,H newAP,bool trailer,BOOL (^checkpoint)(void)) {
    Head21JoinProgram(oldAP,false);Head21JoinProgram(newAP,true);
    auto oldProgram=Stream(oldAP,true),newProgram=Stream(newAP,true);
    auto at=oldProgram.find("1 j");Need(at!=std::string::npos && oldProgram.find("1 j",at+3)==std::string::npos,9);
    oldProgram[at]='0';Need(oldProgram==newProgram,9);
    Exact witness(checkpoint);unsigned hits=0;
    witness.special=[&](H a,H b,unsigned depth) {
        if(!a.isSameObjectAs(oldAP))return false;
        Need(b.isSameObjectAs(newAP) && ++hits==1,9);
        witness.dict(a.getDict(),b.getDict(),depth+1,{});return true;
    };
    if(trailer)witness.dict(expected,changed,0,{"/Size"});else witness.compare(expected,changed);
    Need(hits==1,9);
}
void Head21JoinRecordRefusal(unsigned line,NSInteger code) {
    auto *call=head21JoinCall;
    if(call && call->constructed && call->soleDifference && std::strcmp(call->phase,"none") && !call->firstGate) {
        call->firstGate=line;call->refusalCode=code;call->proofRefused=true;
    }
}
void Head21JoinBeforeCopyProof(H selected,H imported,BOOL (^checkpoint)(void)) {
    auto *call=head21JoinCall;if(!call || call->mode!=LDUPdfHead21JoinQualificationModeSelectedCopy)return;
    Need(!call->constructed,9);
    Exact positive(checkpoint);positive.compare(selected,imported);
    H oldAP=Head21JoinAP(selected),newAP=Head21JoinAP(imported);
    Head21JoinProgram(oldAP,false);Head21JoinProgram(newAP,false);
    newAP.replaceStreamData(Head21JoinEncoded(true),newAP.getDict().getKey("/Filter"),newAP.getDict().getKey("/DecodeParms"));
    Head21JoinSoleDifference(selected,imported,oldAP,newAP,false,checkpoint);
    call->constructed=true;call->soleDifference=true;call->phase="Exact selected-copy";
}
void Head21JoinAfterCopyProof() {
    if(head21JoinCall)head21JoinCall->phase="none";
}
void Head21JoinSerializedFault(std::string& bytes) {
    auto *call=head21JoinCall;if(!call || call->mode!=LDUPdfHead21JoinQualificationModeSerializedWrite)return;
    Need(!call->constructed,9);
    auto original=Head21JoinEncoded(false),fault=Head21JoinEncoded(true);
    auto at=bytes.find(original);Need(at!=std::string::npos && bytes.find(original,at+original.size())==std::string::npos,9);
    const auto before=bytes;bytes.replace(at,original.size(),fault);
    Need(bytes.size()==before.size() && bytes.substr(0,at)==before.substr(0,at) &&
        bytes.substr(at+fault.size())==before.substr(at+original.size()),9);
    call->before=[NSData dataWithBytes:before.data() length:before.size()];
    call->after=[NSData dataWithBytes:bytes.data() length:bytes.size()];call->constructed=true;
}
void Head21JoinBeforeWriteProof(QPDF& expected,QPDF& checked,BOOL (^checkpoint)(void)) {
    auto *call=head21JoinCall;if(!call || call->mode!=LDUPdfHead21JoinQualificationModeSerializedWrite)return;
    Need(call->constructed && call->before && call->after,9);
    // checked is the ACTUAL result just reparsed by production Write, not a
    // mutated checked graph. Prove unrelated graph/Info/ID/streams/aliases exact.
    Head21JoinSoleDifference(expected.getTrailer(),checked.getTrailer(),Head21JoinAP(expected),Head21JoinAP(checked),true,checkpoint);
    call->soleDifference=true;call->phase="Write final-reparse Exact";
}
void Head21JoinAfterWriteProof() {
    if(head21JoinCall)head21JoinCall->phase="none";
}
}

@implementation LDUPdfHead21JoinQualification
+ (NSDictionary<NSString *,id> *)runSource:(NSData *)source candidate:(NSData *)candidate mode:(LDUPdfHead21JoinQualificationMode)mode {
    Head21JoinCall call(mode);NSMutableDictionary *receipt=[NSMutableDictionary dictionary];
    @try {try {
        Need(!head21JoinCall && mode>=LDUPdfHead21JoinQualificationModePositive && mode<=LDUPdfHead21JoinQualificationModeSerializedWrite,9);
        Need(source.length==3116 && candidate.length==9376,9);
        ReviewDigest(std::string(static_cast<char const *>(source.bytes),source.length),"405a3adab428e5e5810a7ec105cb7a47148ce35b830d9103a85e0bbc098a92e7");
        ReviewDigest(std::string(static_cast<char const *>(candidate.bytes),candidate.length),"6103311bdd885ee696e1057e0049c1258bad6524850df31e3f845c9e9bd71ad9");
        NSError *error=nil;NSDictionary *facts=[LDUPdfNativeStage inspectPDF:source password:nil error:&error];
        if(facts) {
            NSString *identity=@"070CF6D9-A2C1-428C-AAC8-3EAA41BBBA1C";NSArray *bounds=@[@32,@32,@148,@88];
            auto observation=[LDUPdfNativeStage observeSDKReviewPDF:source candidate:candidate page:1 annotationID:identity subtype:@"Line" bounds:bounds metadata:nil safePoint:^BOOL{return YES;} error:&error];
            if(observation) {
                Head21JoinScope scope(call);
                // Normal bridge still owns RunStage, permission/facts checks,
                // observation binding and the sole native Process/Document.
                NSData *output=[LDUPdfNativeStage applySDKReviewPDF:source expectedFacts:facts candidate:candidate observation:observation page:1 annotationID:identity subtype:@"Line" bounds:bounds metadata:nil safePoint:^BOOL{return YES;} error:&error];
                if(output)receipt[@"output"]=output;
            }
        }
        if(error){receipt[@"errorCode"]=@(error.code);receipt[@"errorDomain"]=error.domain;}
    }catch(Refusal const& e){receipt[@"constructionError"]=@(e.code);}catch(...){receipt[@"constructionError"]=@4;}}
    @catch(NSException *){receipt[@"constructionError"]=@4;}
    receipt[@"constructed"]=@(call.constructed);receipt[@"soleDifference"]=@(call.soleDifference);
    receipt[@"proofRefused"]=@(call.proofRefused);receipt[@"firstGate"]=@(call.firstGate);receipt[@"refusalCode"]=@(call.refusalCode);
    receipt[@"boundary"]=[NSString stringWithUTF8String:call.phase];receipt[@"cleaned"]=@(!head21JoinCall);
    if(call.before)receipt[@"serializedBefore"]=call.before;if(call.after)receipt[@"serializedFault"]=call.after;
    return [receipt copy];
}
@end
#endif
