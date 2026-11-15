// Private implementation included ONLY inside EditingConservation.mm's memory
// helper namespace. Reuses its bounded Read/Exact/Tokens/Write algorithms; no
// compilation-unit membership, SDK owner, file access or general writer API.
struct PresentationDelta {
    size_t page;
    NSDictionary *row;
    bool boxes, remove, inactiveXObjects=false;
    Tokens actual;
    H resources;
    std::map<std::pair<std::string,std::string>,std::string> names, retained;
    std::set<std::string> omitted;
};
int PresentationInteger(id n,int low,int high) {
    Need([n isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)n)!=CFBooleanGetTypeID());
    double value=[n doubleValue];Need(std::isfinite(value) && value==std::floor(value) && value>=low && value<=high);
    return int(value);
}
// Extend resource discovery only for this closed presentation entry. Text/image
// conservation continues to use its existing parser and admission unchanged.
Tokens PresentationParse(H page,H resources,std::map<std::string,size_t>& tags,BOOL (^checkpoint)(void)) {
    Tokens parsed=Parse(page);std::vector<size_t> operands;bool marked=false;
    for(size_t i=0;i<parsed.tokens.size();++i) {
        if(i%64==0) Safe(checkpoint);
        H token=parsed.tokens[i];
        if(!token.isOperator()) {operands.push_back(i);continue;}
        const auto op=token.getOperatorValue();
        if(op=="BDC") {
            Need(!marked && operands.size()==2 && parsed.tokens[operands[0]].isNameAndEquals("/LDUPdfPresentation"),9);
            H parameters=parsed.tokens[operands[1]];
            if(parameters.isName()) {
                auto name=parameters.getName();H properties=resources.getKey("/Properties");
                Need(properties.isDictionary() && properties.hasKey(name),9);parameters=properties.getKey(name);
                parsed.uses.push_back({operands[1],i,"/Properties",name});
            }
            Need(parameters.isDictionary() && parameters.getKeys()==std::set<std::string>{"/Tag"},9);
            H tag=parameters.getKey("/Tag");Need(tag.isString(),9);auto value=tag.getStringValue();
            Need(value.rfind("org.ldupdf.presentation/v1/",0)==0 && value.size()<=128,9);
            ++tags[value];marked=true;
        } else if(op=="EMC") {Need(marked && operands.empty(),9);marked=false;}
        else Need(op!="BMC" && op!="DP" && op!="MP",9);
        operands.clear();
    }
    Need(!marked && operands.empty(),9);return parsed;
}
bool PresentationCategory(std::string const& key) {
    return key=="/Font" || key=="/ExtGState" || key=="/Properties";
}
// Only the existing selected-page scanner's closed operator profile can prove
// that this owning resource context executes no XObject. Do/unknown operators
// fail this proof; no claim is made about uses from other pages or roots.
bool PresentationXObjectsInactive(Tokens const& parsed,BOOL (^checkpoint)(void)) {
    const std::set<std::string> operators{"q","Q","cm","rg","g","gs","re","m","l","h","f","f*","F",
        "BT","ET","Tf","Tm","Td","Tj","TJ","BDC","EMC","Tc","Tw","Tz","Ts","Tr","TL","G","RG","w","J","j","M"};
    for(size_t i=0;i<parsed.tokens.size();++i) {
        if(i%64==0) Safe(checkpoint);
        H token=parsed.tokens[i];
        if(token.isOperator() && !operators.count(token.getOperatorValue())) return false;
    }
    return true;
}
void PresentationNewResource(H value,std::string const& category,NSDictionary *row) {
    Need(![row[@"action"] isEqual:@"remove"] && ![row[@"action"] isEqual:@"boxes"] && value.isDictionary(),9);
    auto keys=value.getKeys();
    if(category=="/Font") {
        Need(![row[@"kind"] isEqual:@"background"] && keys.size()>=3,9);
        for(auto const& key:keys) Need(key=="/Type" || key=="/Subtype" || key=="/BaseFont" || key=="/Encoding",9);
        Need(value.getKey("/Type").isNameAndEquals("/Font") && value.getKey("/Subtype").isNameAndEquals("/Type1") &&
             value.getKey("/BaseFont").isNameAndEquals("/Helvetica"),9);
        if(value.hasKey("/Encoding")) Need(value.getKey("/Encoding").isNameAndEquals("/WinAnsiEncoding"),9);
    } else if(category=="/ExtGState") {
        if(Neutral(value)) return;
        for(auto const& key:keys) Need(key=="/Type" || key=="/BM" || key=="/ca" || key=="/CA",9);
        if(value.hasKey("/Type")) Need(value.getKey("/Type").isNameAndEquals("/ExtGState"),9);
        if(value.hasKey("/BM")) Need(value.getKey("/BM").isNameAndEquals("/Normal"),9);
        double intended;
#if DEBUG
        if([row[@"action"] isEqual:@"qualificationFillAlpha"]) intended=PresentationInteger(row[@"alpha"],1,255)/255.;
        else
#endif
        {NSArray *rgba=row[@"rgba"];Need([rgba isKindOfClass:NSArray.class] && rgba.count==4,9);intended=PresentationInteger(rgba[3],1,255)/255.;}
        for(auto const& key:{"/CA","/ca"}) if(value.hasKey(key)) {
            auto n=value.getKey(key);Need(n.isNumber(),9);double alpha=n.getNumericValue();
            Need(std::isfinite(alpha) && alpha>0 && alpha<=1 &&
                 ((std::string(key)=="/CA" && alpha==1) || std::abs(alpha-intended)<=0.0000005),9);
        }
    } else {
        Need(category=="/Properties" && keys==std::set<std::string>{"/Tag"} && value.getKey("/Tag").isString(),9);
        NSString *tag=row[@"tag"];Need([tag isKindOfClass:NSString.class] && value.getKey("/Tag").getStringValue()==tag.UTF8String,9);
    }
}
void PresentationRawTrailer(Exact& proof,H source,H raw,BOOL (^checkpoint)(void)) {
    std::set<std::string> bookkeeping{"/Size"};
    if(!Same(source.getKey("/ID"),raw.getKey("/ID"),checkpoint)) {
        // Same narrow, source-bound RAW PDFium admission as T033/T034. This
        // never applies to the FINAL output, whose ID/absence must be original.
        H id=raw.getKey("/ID");Need(id.isArray() && id.getArrayNItems()==2,9);
        H first=id.getArrayItem(0),second=id.getArrayItem(1);
        Need(first.isString() && second.isString() && second.getStringValue().size()==16,9);
        if(source.hasKey("/ID")) {
            H old=source.getKey("/ID");Need(old.isArray() && old.getArrayNItems()==2 && old.getArrayItem(0).isString() &&
                old.getArrayItem(1).isString() && first.getStringValue()==old.getArrayItem(0).getStringValue(),9);
        } else Need(first.getStringValue().size()==16 && first.getStringValue()==second.getStringValue(),9);
        bookkeeping.insert("/ID");
    }
    proof.dict(source,raw,0,bookkeeping);
}
NSData *ConservePresentation(NSData *source,NSData *candidate,NSDictionary *plan,BOOL (^checkpoint)(void)
#if DEBUG
    ,NSInteger rawLoss
#endif
) {
    Need(source.length<=InputLimit,2);Safe(checkpoint);QPDF original,generated,base;
    Read(original,source,checkpoint);Read(generated,candidate,checkpoint);Read(base,source,checkpoint);
    auto oldPages=QPDFPageDocumentHelper(original).getAllPages(),nextPages=QPDFPageDocumentHelper(generated).getAllPages(),basePages=QPDFPageDocumentHelper(base).getAllPages();
    Need(!oldPages.empty() && oldPages.size()<=1000 && oldPages.size()==nextPages.size(),9);
    NSArray *rows=plan[@"rows"];Need(plan.count==1 && [rows isKindOfClass:NSArray.class] && rows.count>0 && rows.count<=64,2);
    std::map<size_t,PresentationDelta> deltas;
    for(NSDictionary *row:rows) {
        Safe(checkpoint);Need([row isKindOfClass:NSDictionary.class]);
        size_t p=PresentationInteger(row[@"page"],0,int(oldPages.size()-1));Need(!deltas.count(p),10);
        NSString *action=row[@"action"];bool supported=[@[@"add",@"edit",@"remove",@"boxes"] containsObject:action];
#if DEBUG
        supported=supported || [action isEqual:@"qualificationFillAlpha"];
#endif
        Need(supported);
        PresentationDelta delta;delta.page=p;delta.row=row;delta.boxes=[action isEqual:@"boxes"];delta.remove=[action isEqual:@"remove"];
        deltas.emplace(p,std::move(delta));
    }
#if DEBUG
    if(rawLoss) {
        // Existing mode 4 only. Reserved names select this owned qualification
        // profile, never establish provenance. A malformed marked profile fails
        // setup (4); unmarked legacy image inputs take the unchanged path below.
        bool unusedFormProfile=false;
        if(rawLoss==4) for(size_t p=0;p<oldPages.size();++p) {
            Safe(checkpoint);H objects=Resources(oldPages[p]).getKey("/XObject");
            if(objects.isDictionary()) for(auto const& name:objects.getKeys()) {
                Safe(checkpoint);
                if(name=="/T038PresRawA" || name=="/T038PresRawAliasA" ||
                   name=="/T038PresRawB" || name=="/T038PresRawAliasB") unusedFormProfile=true;
            }
        }
        if(unusedFormProfile) {
            try {
                Safe(checkpoint);
                Need(oldPages.size()==3 && deltas.size()==2 && deltas.count(0) && deltas.count(2) && rows.count==2,4);
                Need(PresentationInteger(rows[0][@"page"],0,2)==2 && PresentationInteger(rows[1][@"page"],0,2)==0,4);
                for(auto const& entry:deltas) {
                    NSDictionary *row=entry.second.row;
                    Need([row[@"action"] isEqual:@"add"] && [row[@"kind"] isEqual:@"background"] && row[@"expectedTag"]==NSNull.null,4);
                }
                const std::set<std::string> ownedNames{"/T038PresRawA","/T038PresRawAliasA","/T038PresRawB","/T038PresRawAliasB"};
                H sourceObjects=Resources(oldPages[1]).getKey("/XObject");
                Need(sourceObjects.isDictionary() && sourceObjects.getKeys()==ownedNames,4);
                // Discover ACTUAL source equivalence classes by identity. Two
                // equal values are insufficient: precisely two physical source
                // objects, each with two source names, must be shared by all pages.
                std::vector<std::vector<std::string>> classes;
                for(auto const& name:sourceObjects.getKeys()) {
                    Safe(checkpoint);H object=sourceObjects.getKey(name);
                    Need(object.isIndirect() && object.isStream(),4);H dict=object.getDict();
                    Need(dict.getKey("/Type").isNameAndEquals("/XObject") && dict.getKey("/Subtype").isNameAndEquals("/Form") &&
                         dict.getKey("/Filter").isNameAndEquals("/FlateDecode") && dict.getKey("/T038Private").isString() &&
                         dict.getKey("/T038Private").getStringValue()=="encoded-unused" && !Stream(object).empty(),4);
                    bool found=false;
                    for(auto& group:classes) {Safe(checkpoint);if(object.isSameObjectAs(sourceObjects.getKey(group[0]))) {group.push_back(name);found=true;break;}}
                    if(!found) classes.push_back({name});
                }
                Need(classes.size()==2 && classes[0].size()==2 && classes[1].size()==2,4);
                const std::string a=classes[0][0],aa=classes[0][1],b=classes[1][0],bb=classes[1][1];
                Need(!sourceObjects.getKey(a).isSameObjectAs(sourceObjects.getKey(b)) &&
                     Same(sourceObjects.getKey(a),sourceObjects.getKey(b),checkpoint),4);
                // Strictly retained UNSELECTED raw root is the only source of
                // test-normal bindings. No foreign import or source-payload copy.
                H rawRoot=Resources(nextPages[1]).getKey("/XObject");
                Need(rawRoot.isDictionary() && rawRoot.getKeys()==ownedNames,4);
                Exact retained(checkpoint);retained.transport=true;
                retained.compare(sourceObjects,rawRoot);
                Need(!rawRoot.getKey(a).isSameObjectAs(rawRoot.getKey(b)),4);
                for(size_t p=0;p<3;++p) {
                    Safe(checkpoint);H oldResources=Resources(oldPages[p]),rawResources=Resources(nextPages[p]);
                    Need(oldResources.getKeys()==std::set<std::string>({"/Font","/XObject"}),4);
                    H oldObjects=oldResources.getKey("/XObject"),rawObjects=rawResources.getKey("/XObject");
                    Need(oldObjects.isDictionary() && oldObjects.getKeys()==ownedNames,4);
                    for(auto const& name:ownedNames) {
                        Safe(checkpoint);Need(oldObjects.getKey(name).isSameObjectAs(sourceObjects.getKey(name)),4);
                        if(rawObjects.isDictionary() && rawObjects.hasKey(name))
                            Need(rawObjects.getKey(name).isSameObjectAs(rawRoot.getKey(name)),4);
                    }
                    Need(rawObjects.isNull() || rawObjects.isDictionary(),4);
                    if(rawObjects.isDictionary()) for(auto const& name:rawObjects.getKeys()) {Safe(checkpoint);Need(ownedNames.count(name),4);}
                    Need(oldResources.getKey("/Font").isDictionary(),4);
                    for(H resources:{oldResources,rawResources}) {
                        Safe(checkpoint);H fonts=resources.getKey("/Font");Need(fonts.isNull() || fonts.isDictionary(),4);
                        if(fonts.isNull()) continue;
                        for(auto const& name:fonts.getKeys()) {Safe(checkpoint);H font=fonts.getKey(name);
                            Need(font.isDictionary() && font.getKey("/Subtype").isNameAndEquals("/Type1"),4);}
                    }
                    if(deltas.count(p)) {
                        std::map<std::string,size_t> oldTags,rawTags;
                        auto oldUse=PresentationParse(oldPages[p].getObjectHandle(),oldResources,oldTags,checkpoint);
                        auto rawUse=PresentationParse(nextPages[p].getObjectHandle(),rawResources,rawTags,checkpoint);
                        Need(oldTags.empty() && PresentationXObjectsInactive(oldUse,checkpoint) && PresentationXObjectsInactive(rawUse,checkpoint),4);
                    }
                }
                // First, untouched actual SDK RAW must pass the WHOLE existing
                // conservation. Its immutable bytes are shared by all seven rows.
                // Then 7 serialized normals + 1 positive / 6 mutants = 15 calls,
                // synchronous memory only, maximum conservation re-entry depth 1.
                Need(ConservePresentation(source,candidate,plan,checkpoint,0).length>0,4);
                for(unsigned row=0;row<7;++row) {
                    @autoreleasepool {
                        Safe(checkpoint);QPDF normalPDF;Read(normalPDF,candidate,checkpoint);
                        auto pages=QPDFPageDocumentHelper(normalPDF).getAllPages();
                        H root=Resources(pages[1]).getKey("/XObject");Need(root.isDictionary(),4);
                        // Establish a paired normal containing every SAME-NAMED
                        // original binding on selected page 3. Restore only from
                        // the actual independently retained unselected RAW root.
                        H page=pages[2].getObjectHandle(),res=Resources(pages[2]).shallowCopy();
                        H objects=H::newDictionary();
                        for(auto const& name:ownedNames) {Safe(checkpoint);Need(root.hasKey(name),4);objects.replaceKey(name,root.getKey(name));}
                        res.replaceKey("/XObject",objects);page.replaceKey("/Resources",res);
                        NSData *normal=Write(normalPDF,checkpoint);
                        Need(ConservePresentation(source,normal,plan,checkpoint,0).length>0,4);
                        QPDF mutant;Read(mutant,normal,checkpoint);
                        auto mp=QPDFPageDocumentHelper(mutant).getAllPages();
                        H target=Resources(mp[2]).getKey("/XObject"),unselected=Resources(mp[1]).getKey("/XObject");
                        Need(target.getKeys()==ownedNames && unselected.getKeys()==ownedNames,4);
                        H first=target.getKey(a),second=target.getKey(b);
                        Need(first.isSameObjectAs(target.getKey(aa)) && second.isSameObjectAs(target.getKey(bb)) &&
                             first.isSameObjectAs(unselected.getKey(a)) && second.isSameObjectAs(unselected.getKey(b)) &&
                             !first.isSameObjectAs(second) && Same(first,second,checkpoint),4);
                        const auto encoded=Stream(first);const auto dictionary=first.getDict().unparseResolved();
                        const std::string fresh="/FXUnusedT038Spoof";
                        if(row==0) {
                            target.removeKey(aa); // POSITIVE: one alias retained.
                        } else if(row==1) {
                            auto changed=encoded;Need(!changed.empty(),4);changed.back()=char(static_cast<unsigned char>(changed.back())^1);
                            // Preserve Filter/DecodeParms and every other key.
                            // Encoded bytes are observed without invoking decoder.
                            first.replaceStreamData(changed,first.getDict().getKey("/Filter"),first.getDict().getKey("/DecodeParms"));
                        } else if(row==2) {
                            first.getDict().replaceKey("/T038Private",H::newString("encoded-mutated"));
                        } else if(row==3) {
                            Need(!sourceObjects.hasKey(fresh) && !target.hasKey(fresh),4);target.replaceKey(fresh,first);
                        } else if(row==4) {
                            H clone=mutant.newStream(encoded);H dict=first.getDict();
                            for(auto const& key:dict.getKeys()) {Safe(checkpoint);clone.getDict().replaceKey(key,dict.getKey(key));}
                            target.replaceKey(aa,clone); // equal stream, NEW raw ref
                        } else if(row==5) {
                            target.replaceKey(b,first);target.replaceKey(bb,first); // merge both B names
                        } else {
                            target.removeKey(aa); // selected omission stays valid
                            H own=Resources(mp[1]).shallowCopy(),category=unselected.shallowCopy();
                            category.removeKey(aa);own.replaceKey("/XObject",category);
                            mp[1].getObjectHandle().replaceKey("/Resources",own);
                        }
                        NSData *damaged=Write(mutant,checkpoint);
                        QPDF observed;Read(observed,damaged,checkpoint);
                        auto op=QPDFPageDocumentHelper(observed).getAllPages();
                        H actual=Resources(op[2]).getKey("/XObject"),other=Resources(op[1]).getKey("/XObject");
                        // Target predicates AFTER serialization; no synthetic
                        // source mismatch, direct code-9 throw, or parser failure
                        // is counted as a conservation refusal.
                        Need(actual.isDictionary() && other.isDictionary(),4);
                        H observedA=actual.getKey(a);Need(observedA.isIndirect() && observedA.isStream(),4);
                        Need(observedA.isSameObjectAs(other.getKey(a)),4); // independent root still reachable
                        if(row==0 || row==6) {
                            auto subset=ownedNames;subset.erase(aa);Need(actual.getKeys()==subset,4);
                            Need(!actual.hasKey(aa) && other.hasKey(a) && Stream(observedA)==encoded,4);
                            if(row==0) Need(other.getKeys()==ownedNames && other.getKey(aa).isSameObjectAs(observedA),4);
                            else {
                                Need(!other.hasKey(aa) && other.getKeys()==subset,4);
                                H beforeOtherSelected=Resources(mp[0]).getKey("/XObject"),afterOtherSelected=Resources(op[0]).getKey("/XObject");
                                Need(Same(beforeOtherSelected,afterOtherSelected,checkpoint),4);
                            }
                        } else if(row==1) {
                            Need(actual.getKeys()==ownedNames && Stream(observedA)!=encoded &&
                                 observedA.getDict().unparseResolved()==dictionary,4);
                        } else if(row==2) {
                            Need(actual.getKeys()==ownedNames && Stream(observedA)==encoded &&
                                 observedA.getDict().getKey("/T038Private").isString() &&
                                 observedA.getDict().getKey("/T038Private").getStringValue()=="encoded-mutated",4);
                            Exact fields(checkpoint);fields.dict(first.getDict(),observedA.getDict(),0,{"/T038Private"});
                        } else if(row==3) {
                            auto names=ownedNames;names.insert(fresh);Need(actual.getKeys()==names && actual.getKey(fresh).isSameObjectAs(observedA),4);
                        } else if(row==4) {
                            Need(actual.getKeys()==ownedNames && !actual.getKey(aa).isSameObjectAs(observedA) &&
                                 Same(actual.getKey(aa),observedA,checkpoint) && other.getKey(aa).isSameObjectAs(observedA),4);
                        } else {
                            Need(actual.getKeys()==ownedNames && actual.getKey(b).isSameObjectAs(observedA) && actual.getKey(bb).isSameObjectAs(observedA) &&
                                 !other.getKey(b).isSameObjectAs(observedA) && other.getKey(b).isSameObjectAs(other.getKey(bb)) &&
                                 Same(other.getKey(b),observedA,checkpoint),4);
                        }
                        if(row==0) Need(ConservePresentation(source,damaged,plan,checkpoint,0).length>0,4);
                        else {
                            bool refused=false;
                            try {(void)ConservePresentation(source,damaged,plan,checkpoint,0);}
                            catch(Refusal const& failure) {if(failure.code!=9) throw;refused=true;}
                            Need(refused,4);
                        }
                    }
                }
            } catch(Refusal const& failure) {
                if(failure.code==2 || failure.code==3) throw;
                throw Refusal{4}; // setup, normal, target, accepted mutant, non-9
            } catch(...) {throw Refusal{4};}
            // All-or-nothing fixed sanitized facts. The existing terminal PID /
            // operation observation links these to the one armed connection.
            os_log_t log=os_log_create("com.lad75020.LDUPdf","T038PresentationRawQualification");
            os_log_error(log,"T038_PRES_RAW_CONTROL partial-omission normal=1 accepted=1 code=0 target=selectedSubset");
            os_log_error(log,"T038_PRES_RAW_CONTROL encoded-payload normal=1 refused=1 code=9 target=retainedEncodedGraph");
            os_log_error(log,"T038_PRES_RAW_CONTROL private-dictionary normal=1 refused=1 code=9 target=retainedDictionaryGraph");
            os_log_error(log,"T038_PRES_RAW_CONTROL spoofed-name normal=1 refused=1 code=9 target=sourceNameSubset");
            os_log_error(log,"T038_PRES_RAW_CONTROL alias-split normal=1 refused=1 code=9 target=globalForwardExact");
            os_log_error(log,"T038_PRES_RAW_CONTROL alias-merge normal=1 refused=1 code=9 target=globalReverseExact");
            os_log_error(log,"T038_PRES_RAW_CONTROL unselected-alias-loss normal=1 refused=1 code=9 target=unselectedCategoryGraph");
            throw Refusal{9};
        }
        Need(rawLoss>=1 && rawLoss<=4);bool changed=false;
        if(rawLoss==1) {
            H info=generated.getTrailer().getKey("/Info");Need(info.isDictionary() && info.hasKey("/Title"),4);info.removeKey("/Title");changed=true;
        } else for(size_t p=0;p<nextPages.size() && !changed;++p) if(!deltas.count(p)) {
            H page=nextPages[p].getObjectHandle(),resources=Resources(nextPages[p]);
            if(rawLoss==2) {Need(!page.getKey("/Contents").isNull(),4);page.replaceKey("/Contents",generated.newStream(""));changed=true;}
            if(rawLoss==3) {
                H fonts=resources.getKey("/Font");if(!fonts.isDictionary()) continue;
                for(auto const& name:fonts.getKeys()) {
                    H font=fonts.getKey(name);if(!font.isDictionary() || !font.getKey("/BaseFont").isNameAndEquals("/Courier")) continue;
                    font.replaceKey("/BaseFont",H::newName("/CourieX"));changed=true;break;
                }
            }
            if(rawLoss==4) {
                H objects=resources.getKey("/XObject");if(!objects.isDictionary()) continue;
                for(auto const& name:objects.getKeys()) {
                    H image=objects.getKey(name);if(!image.isStream() || !image.getDict().getKey("/Subtype").isNameAndEquals("/Image")) continue;
                    auto pixels=Stream(image,true);Need(!pixels.empty(),4);pixels[0]=char(static_cast<unsigned char>(pixels[0])^0xff);
                    image.replaceStreamData(pixels,H::newNull(),H::newNull());changed=true;break;
                }
            }
        }
        Need(changed,4);NSData *damaged=Write(generated,checkpoint);
        // One memory-only re-entry, no NativeStage/mutex/Library/PDFium call.
        return ConservePresentation(source,damaged,plan,checkpoint,0);
    }
#endif
    size_t tokenBudget=200000;
    for(auto& entry:deltas) {
        auto& delta=entry.second;size_t p=delta.page;
        H old=Resources(oldPages[p]),actual=Resources(nextPages[p]),output=Resources(basePages[p]);
        delta.resources=output.shallowCopy();
        if(delta.boxes) continue; // existing actual SDK geometry delta below
        std::map<std::string,size_t> beforeTags,afterTags;
        {auto before=PresentationParse(oldPages[p].getObjectHandle(),old,beforeTags,checkpoint);Need(before.tokens.size()<=tokenBudget,2);tokenBudget-=before.tokens.size();
         delta.inactiveXObjects=PresentationXObjectsInactive(before,checkpoint);}
        delta.actual=PresentationParse(nextPages[p].getObjectHandle(),actual,afterTags,checkpoint);
        Need(delta.actual.tokens.size()<=tokenBudget,2);tokenBudget-=delta.actual.tokens.size();
        delta.inactiveXObjects=delta.inactiveXObjects && PresentationXObjectsInactive(delta.actual,checkpoint);
        NSDictionary *row=delta.row;id previous=row[@"expectedTag"];NSString *tag=row[@"tag"];
#if DEBUG
        if([row[@"action"] isEqual:@"qualificationFillAlpha"]) tag=previous;
#endif
        if(previous!=NSNull.null) {Need([previous isKindOfClass:NSString.class] && beforeTags[[(NSString *)previous UTF8String]]==1,10);}
        if(delta.remove) {
            if(previous!=NSNull.null) Need(afterTags[[(NSString *)previous UTF8String]]==0,9);
        } else {
            Need([tag isKindOfClass:NSString.class] && afterTags[tag.UTF8String]==1,9);
        }
        for(auto const& category:actual.getKeys()) {
            if(!PresentationCategory(category)) {
                Need(old.hasKey(category),9);
                // XObject subset/retained-payload proof below runs in the ONE
                // global Exact map before base page replacement. Never import it.
                if(category!="/XObject") Need(Same(old.getKey(category),actual.getKey(category),checkpoint),9);
                continue;
            }
            H existing=old.getKey(category),values=actual.getKey(category),saved=output.getKey(category);
            Need(values.isDictionary() && (existing.isNull() || existing.isDictionary()) && (saved.isNull() || saved.isDictionary()),9);
            H entries=saved.isNull()?H::newDictionary():saved.shallowCopy();
            for(auto const& name:values.getKeys()) {
                Safe(checkpoint);H value=values.getKey(name);std::vector<std::string> matches;
                if(existing.isDictionary()) for(auto const& oldName:existing.getKeys()) if(Same(existing.getKey(oldName),value,checkpoint)) matches.push_back(oldName);
                std::string retainedName;
                if(std::find(matches.begin(),matches.end(),name)!=matches.end()) retainedName=name;
                else if(!matches.empty()) {retainedName=matches[0];for(auto const& other:matches) Need(existing.getKey(other).isSameObjectAs(existing.getKey(retainedName)),9);}
                if(!retainedName.empty()) {
                    delta.names[{category,name}]=retainedName;
                    if(name==retainedName) delta.retained[{category,name}]=retainedName;
                    else {
                        // The measured generator keeps an inactive original gs
                        // AND emits an equal, distinct active FX clone. Same()
                        // above proves that clone's complete value/sharing.
                        // Do not bind one original indirect reference to BOTH
                        // raw objects in the retained-graph bijection below.
                        const std::string prefix=category=="/Font"?"/FXF":category=="/ExtGState"?"/FXE":"/FXP";
                        Need(name.rfind(prefix,0)==0 && delta.actual.used(category,name),9);
                    }
                    continue;
                }
                // Removing the final explicit imported object yields no
                // Contents, but the measured SDK leaves one unused opaque
                // default FX state. It has no paint semantics and is not
                // adopted. All nonempty or non-neutral additions still prove
                // actual use and their closed authored shape below.
                if(delta.remove && delta.actual.tokens.empty() && category=="/ExtGState" &&
                   name.rfind("/FXE",0)==0 && Neutral(value)) continue;
                Need(delta.actual.used(category,name),9);
                if(delta.remove && category=="/ExtGState" && Neutral(value)) {delta.omitted.insert(name);continue;}
                PresentationNewResource(value,category,row);
                std::string fresh=name;
                if(entries.hasKey(fresh)) {
                    bool found=false;for(unsigned i=1;i<=4096;++i) {fresh="/LDUPdfPresentation"+std::to_string(i);if(!entries.hasKey(fresh)) {found=true;break;}}Need(found,2);
                }
                H copied=value.isIndirect()?base.copyForeignObject(value):H::parse(value.unparseResolved());
                entries.replaceKey(fresh,copied);delta.names[{category,name}]=fresh;
            }
            if(!entries.getKeys().empty()) delta.resources.replaceKey(category,entries);
        }
        for(auto const& category:old.getKeys()) {
            if(!PresentationCategory(category)) {if(category!="/XObject") Need(actual.hasKey(category),9);continue;}
            H existing=old.getKey(category),values=actual.getKey(category);Need(existing.isDictionary(),9);
            for(auto const& name:existing.getKeys()) if(values.isDictionary() && values.hasKey(name) && !delta.actual.used(category,name))
                Need(Same(existing.getKey(name),values.getKey(name),checkpoint),9);
        }
    }
    // Prove ALL retained raw SDK payloads before selecting the original graph.
    // Missing/damaged untouched paint/fonts/images/Info cannot be healed here.
    Exact proof(checkpoint);proof.transport=true;
    auto resourceProof=[&](size_t p,H a,H b,unsigned depth) {
        Need(a.isDictionary() && b.isDictionary(),9);auto found=deltas.find(p);
        bool content=found!=deltas.end() && !found->second.boxes;
        for(auto const& category:a.getKeys()) {
            H left=a.getKey(category),right=b.getKey(category);
            if(content && category=="/XObject") {
                Need(left.isDictionary() && (!b.hasKey(category) || right.isDictionary()),9);
                auto names=left.getKeys();std::set<std::string> retained;
                if(right.isDictionary()) retained=right.getKeys();
                for(auto const& name:retained) Need(names.count(name),9); // no new/spoof aliases
                if(names==retained) proof.compare(left,right,depth+1);
                else {
                    Need(found->second.inactiveXObjects,9);
                    // Omitted bindings stay in the original base. Every RAW
                    // retained binding still proves its FULL encoded graph and
                    // aliases against all independently retained other roots.
                    for(auto const& name:retained) proof.compare(left.getKey(name),right.getKey(name),depth+1);
                }
                continue;
            }
            if(!PresentationCategory(category)) {proof.compare(left,right,depth+1);continue;}
            Need(left.isDictionary(),9);
            if(content) {
                if(right.isDictionary()) for(auto const& name:right.getKeys()) {
                    auto retained=found->second.retained.find({category,name});
                    if(retained!=found->second.retained.end()) proof.compare(left.getKey(retained->second),right.getKey(name),depth+1);
                }
            } else {
                Need(right.isDictionary(),9);
                for(auto const& name:left.getKeys()) {Need(right.hasKey(name),9);proof.compare(left.getKey(name),right.getKey(name),depth+1);}
            }
        }
        if(!content) for(auto const& category:b.getKeys()) {
            H left=a.getKey(category),right=b.getKey(category);
            if(!PresentationCategory(category)) {Need(a.hasKey(category),9);continue;}
            Need(right.isDictionary(),9);
            for(auto const& name:right.getKeys()) if(left.isNull() || !left.hasKey(name)) {
                // Only actual selected-page FX resource aliases leaked by the
                // pinned native full save. Never arbitrary untouched additions.
                bool alias=false;
                for(auto const& selected:deltas) if(!selected.second.boxes) {
                    H entries=Resources(nextPages[selected.first]).getKey(category);
                    std::string prefix=category=="/Font"?"/FXF":category=="/ExtGState"?"/FXE":"/FXP";
                    if(name.rfind(prefix,0)==0 && entries.isDictionary() && entries.hasKey(name) &&
                       right.getKey(name).isSameObjectAs(entries.getKey(name)) && selected.second.actual.used(category,name)) alias=true;
                }
                Need(alias,9);
            }
        }
    };
    proof.special=[&](H a,H b,unsigned depth) {
        for(size_t p=0;p<oldPages.size();++p) if(a.isSameObjectAs(oldPages[p].getObjectHandle())) {
            Need(b.isSameObjectAs(nextPages[p].getObjectHandle()),9);
            auto found=deltas.find(p);std::set<std::string> skip{"/Resources"};
            if(found!=deltas.end()) {
                if(found->second.boxes) {skip.insert("/MediaBox");skip.insert("/CropBox");}
                else skip.insert("/Contents");
            }
            proof.dict(a,b,depth+1,skip);resourceProof(p,Resources(oldPages[p]),Resources(nextPages[p]),depth+1);return true;
        } return false;
    };
    PresentationRawTrailer(proof,original.getTrailer(),generated.getTrailer(),checkpoint);
    for(auto& entry:deltas) {
        Safe(checkpoint);auto& delta=entry.second;H page=basePages[delta.page].getObjectHandle();
        if(delta.boxes) {
            H actual=nextPages[delta.page].getObjectHandle();
            for(auto key:{"/MediaBox","/CropBox"}) {
                H value=actual.getKey(key);if(value.isNull()) {page.removeKey(key);continue;}
                Need(value.isArray() && value.getArrayNItems()==4,9);
                for(auto n:value.getArrayAsVector()) Need(n.isNumber() && std::isfinite(n.getNumericValue()) && std::abs(n.getNumericValue())<=1000000,9);
                page.replaceKey(key,H::parse(value.unparseResolved()));
            }
        } else {
            page.replaceKey("/Resources",delta.resources);
            const auto content=delta.actual.write(delta.names,delta.omitted);
            H stream=base.newStream(content);
            // qpdf's empty newStream dictionary has no Length until writing.
            // Declare the exact authored byte count (including zero) before
            // the unchanged pre/post-write dictionary equality proof.
            stream.getDict().replaceKey("/Length",H::newInteger(content.size()));
            page.replaceKey("/Contents",stream);
        }
    }
    return Write(base,checkpoint); // exact original trailer/IDs + encoded proof
}
