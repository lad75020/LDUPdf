// T048 ONLY; included by PageTransformNative.mm (and its existing test shim).
// No native library owner, files, arbitrary writer program or SDK-output repair.
// Source admission/final verification stay with the unchanged Swift verifier.
#include <qpdf/QPDF.hh>
#include <qpdf/QPDFWriter.hh>
#include <qpdf/QPDFObjectHandle.hh>
#include <qpdf/QPDFLogger.hh>
#include <qpdf/QPDFTokenizer.hh>
#include <qpdf/BufferInputSource.hh>
#include <qpdf/Pipeline.hh>
#include <functional>
#include <map>
#include <new>
#include <cstdio>
#include <string>

namespace PageConservation {
using H = QPDFObjectHandle;
constexpr size_t InputLimit = 16u * 1024u * 1024u;
constexpr size_t ReplyLimit = 1u << 20;
struct Refusal { NSInteger code; };
void Need(bool ok, NSInteger code = 9) { if (!ok) throw Refusal{code}; }
void Safe(BOOL (^point)(void)) { Need(point && point(), 3); }

class QPDF_DLL_CLASS Bytes final : public Pipeline {
    size_t cap;
    BOOL (^point)(void);
public:
    std::string bytes;
    Bytes(size_t cap, BOOL (^point)(void)) : Pipeline("T048-memory", nullptr), cap(cap), point(point) {}
    void write(unsigned char const *p, size_t n) override {
        Safe(point); Need(n <= cap - bytes.size(), 2);
        if (n) bytes.append(reinterpret_cast<char const *>(p), n);
    }
    void finish() override { Safe(point); }
};
std::string Stream(H h, bool decoded, BOOL (^point)(void)) {
    Bytes sink(InputLimit, point); bool attempted = false;
    Need(h.pipeStreamData(&sink, &attempted, 0,
        decoded ? qpdf_dl_generalized : qpdf_dl_none, false, false));
    if (auto *owner = h.getOwningQPDF()) Need(!owner->anyWarnings());
    return std::move(sink.bytes);
}

// Same declared-extent/tokenizer pattern as EditingConservation. Sparse xrefs
// are observed read-only here; no missing slots/objects/lengths are synthesized.
class QPDF_DLL_CLASS SourceScan final : public BufferInputSource {
    size_t remaining = 64u * 1024u * 1024u;
public:
    explicit SourceScan(std::string const& bytes) : BufferInputSource("T048-memory", bytes) {}
    size_t read(char *buffer, size_t length) override {
        Need(length <= remaining, 2);
        size_t n = BufferInputSource::read(buffer, length); remaining -= n; return n;
    }
};
void Read(QPDF& pdf, NSData *data, BOOL (^point)(void)) {
    Safe(point); Need(data.length && data.length <= InputLimit, 2);
    auto logger = QPDFLogger::create();
    logger->setInfo(logger->discard()); logger->setWarn(logger->discard()); logger->setError(logger->discard());
    pdf.setLogger(logger); pdf.setSuppressWarnings(true); pdf.setAttemptRecovery(false); pdf.setMaxWarnings(1);
    pdf.processMemoryFile("T048-memory", static_cast<char const *>(data.bytes), data.length);
    Need(!pdf.isEncrypted(), 8);
    Need(!pdf.getTrailer().hasKey("/Prev") && !pdf.getTrailer().hasKey("/XRefStm"));
    std::string bytes(static_cast<char const *>(data.bytes), data.length);
    SourceScan scan(bytes); size_t tokens = 0;
    auto xref = pdf.getXRefTable(); Need(xref.size() <= 20000, 2);
    for (auto const& entry : xref) {
        Safe(point); Need(entry.second.getType() == 0 || entry.second.getType() == 1);
        if (entry.second.getType() != 1) continue;
        Need(entry.second.getOffset() > 0 && size_t(entry.second.getOffset()) < bytes.size());
        scan.seek(entry.second.getOffset(), SEEK_SET); QPDFTokenizer lexer;
        auto next = [&]() {
            Need(++tokens <= 200000, 2); if (tokens % 64 == 0) Safe(point);
            auto t = lexer.readToken(scan, "T048-memory", false, InputLimit);
            Need(t.getType() != QPDFTokenizer::tt_bad); return t;
        };
        auto obj = next(), gen = next();
        Need(obj.isInteger() && obj.getValue() == std::to_string(entry.first.getObj()) &&
            gen.isInteger() && gen.getValue() == std::to_string(entry.first.getGen()) && next().isWord("obj"));
        if (next().getType() != QPDFTokenizer::tt_dict_open) continue;
        auto start = scan.getLastOffset(); unsigned depth = 1;
        while (depth) {
            auto t = next();
            if (t.getType() == QPDFTokenizer::tt_dict_open) Need(++depth <= 64, 2);
            if (t.getType() == QPDFTokenizer::tt_dict_close) --depth;
        }
        auto end = scan.tell(); if (!next().isWord("stream")) continue;
        H d = H::parse(&pdf, bytes.substr(size_t(start), size_t(end - start))), n = d.getKey("/Length");
        Need(n.isInteger() && n.getIntValue() >= 0 && n.getIntValue() <= InputLimit);
        size_t at = size_t(scan.tell());
        auto eol = [&]() {
            if (at < bytes.size() && bytes[at] == '\r') { ++at; if (at < bytes.size() && bytes[at] == '\n') ++at; return true; }
            if (at < bytes.size() && bytes[at] == '\n') { ++at; return true; } return false;
        };
        Need(eol() && size_t(n.getIntValue()) <= bytes.size() - at); at += size_t(n.getIntValue());
        if (bytes.compare(at, 9, "endstream") != 0) eol();
        Need(bytes.compare(at, 9, "endstream") == 0); scan.seek(at, SEEK_SET);
        Need(next().isWord("endstream") && next().isWord("endobj"));
    }
    std::set<QPDFObjGen> visited; size_t nodes = 0, budget = 64u * 1024u * 1024u;
    std::function<void(H, unsigned)> visit = [&](H h, unsigned depth) {
        Safe(point); Need(++nodes <= 200000 && depth <= 96, 2);
        if (h.isIndirect()) {
            auto e = xref.find(h.getObjGen()); Need(e != xref.end() && e->second.getType() == 1);
            if (!visited.insert(h.getObjGen()).second) return;
        }
        if (h.isStream()) {
            auto raw = Stream(h, false, point); Need(raw.size() <= budget, 2); budget -= raw.size();
            H length = h.getDict().getKey("/Length");
            Need(length.isInteger() && length.getIntValue() >= 0 && size_t(length.getIntValue()) == raw.size());
            visit(h.getDict(), depth + 1);
        } else if (h.isDictionary()) {
            Need(h.getKeys().size() <= 4096, 2);
            for (auto const& key : h.getKeys()) visit(h.getKey(key), depth + 1);
        } else if (h.isArray()) {
            Need(h.getArrayNItems() <= 20000, 2);
            for (H item : h.getArrayAsVector()) visit(item, depth + 1);
        } else Need(!h.isReserved() && !h.isOperator() && !h.isInlineImage());
        Need(!pdf.anyWarnings());
    };
    visit(pdf.getTrailer(), 0);
    for (auto const& e : xref) if (e.second.getType() != 0) visit(pdf.getObject(e.first), 0);
    Need(!pdf.anyWarnings()); Safe(point);
}

struct Graph {
    // Explicitly retain the immutable backing bytes until QPDF and every
    // borrowed object handle are destroyed, even if its reader borrows memory.
    NSData *__strong retainedBytes;
    QPDF pdf;
    std::vector<H> pages;
    std::set<QPDFObjGen> tree;
    Graph(NSData *bytes, BOOL (^point)(void)) : retainedBytes([bytes copy]) {
        Read(pdf, retainedBytes, point);
        H root = pdf.getRoot(); Need(root.isDictionary() && root.getKey("/Type").isNameAndEquals("/Catalog"));
        const std::set<std::string> allowed = {"/Type", "/Pages", "/Metadata", "/Lang", "/Version",
            "/ViewerPreferences", "/PageLayout", "/PageMode"};
        for (auto const& key : root.getKeys()) Need(allowed.count(key));
        std::function<size_t(H, H, unsigned)> walk = [&](H h, H parent, unsigned depth) -> size_t {
            Safe(point); Need(depth <= 32 && tree.size() < 20000, 2);
            Need(h.isIndirect() && h.isDictionary() && tree.insert(h.getObjGen()).second);
            if (parent.isNull()) Need(!h.hasKey("/Parent"));
            else Need(h.getKey("/Parent").isIndirect() && h.getKey("/Parent").getObjGen() == parent.getObjGen());
            bool leaf = h.getKey("/Type").isNameAndEquals("/Page");
            const std::set<std::string> keys = leaf
                ? std::set<std::string>{"/Type", "/Parent", "/MediaBox", "/CropBox", "/Rotate", "/Resources", "/Contents"}
                : std::set<std::string>{"/Type", "/Parent", "/Kids", "/Count", "/MediaBox", "/CropBox", "/Rotate", "/Resources"};
            for (auto const& key : h.getKeys()) Need(keys.count(key));
            if (leaf) { Need(pages.size() < 1000, 2); pages.push_back(h); return 1; }
            Need(h.getKey("/Type").isNameAndEquals("/Pages"));
            H kids = h.getKey("/Kids"), count = h.getKey("/Count");
            Need(kids.isArray() && kids.getArrayNItems() > 0 && kids.getArrayNItems() <= 1000 && count.isInteger());
            size_t actual = 0;
            for (H kid : kids.getArrayAsVector()) actual += walk(kid, h, depth + 1);
            Need(count.getIntValue() == actual); return actual;
        };
        walk(root.getKey("/Pages"), H::newNull(), 0);
    }
};
H Effective(H page, std::string const& name) {
    std::set<QPDFObjGen> visited;
    while (!page.isNull()) {
        Need(page.isDictionary()); if (page.hasKey(name)) return page.getKey(name);
        page = page.getKey("/Parent");
        if (!page.isNull()) Need(page.isIndirect() && visited.size() < 32 && visited.insert(page.getObjGen()).second);
    }
    return H::newNull();
}
void Box(H value, CGRect expected) {
    Need(value.isArray() && value.getArrayNItems() == 4);
    const double endpoints[] = {CGRectGetMinX(expected), CGRectGetMinY(expected), CGRectGetMaxX(expected), CGRectGetMaxY(expected)};
    for (int i = 0; i < 4; ++i) {
        H n = value.getArrayItem(i); Need(n.isNumber() && std::isfinite(n.getNumericValue()) && n.getNumericValue() == endpoints[i]);
    }
}
void Geometry(H page, LDUPdfPageOccurrence *intent) {
    H media = Effective(page, "/MediaBox"), crop = Effective(page, "/CropBox"), rotate = Effective(page, "/Rotate");
    Box(media, intent.mediaBox); Box(crop.isNull() ? media : crop, intent.cropBox);
    Need(rotate.isNull() || (rotate.isInteger() && rotate.getIntValue() % 90 == 0));
    long long degrees = rotate.isNull() ? 0 : rotate.getIntValue();
    Need((degrees % 360 + 360) % 360 == intent.rotation);
}

using Origin = std::pair<size_t, QPDFObjGen>;
void ProveIntermediateInfo(Graph& source, Graph& output, BOOL (^point)(void), size_t& nodes, size_t& streamBudget);
// ONE bijection across primary trailer/catalog and all page occurrences, with
// the source index in its key. Equal-but-distinct objects may never merge, and
// a shared source object may never split across copied/noncontiguous runs.
struct Comparison {
    std::vector<std::unique_ptr<Graph>>& sources;
    Graph& output;
    BOOL (^point)(void);
    bool nativeTransport;
    std::map<Origin, QPDFObjGen> forward;
    std::map<QPDFObjGen, Origin> reverse;
    size_t nodes = 0, streamBudget = 64u * 1024u * 1024u;
    Comparison(std::vector<std::unique_ptr<Graph>>& sources, Graph& output, BOOL (^point)(void), bool transport)
        : sources(sources), output(output), point(point), nativeTransport(transport) {}
    void dict(H a, H b, size_t source, unsigned depth, std::set<std::string> skip = {}) {
        Need(a.isDictionary() && b.isDictionary()); auto keys = a.getKeys(), other = b.getKeys();
        for (auto const& k : skip) { keys.erase(k); other.erase(k); }
        Need(keys == other); for (auto const& k : keys) value(a.getKey(k), b.getKey(k), source, depth + 1);
    }
    void value(H a, H b, size_t source, unsigned depth = 0) {
        Safe(point); Need(++nodes <= 200000 && depth <= 96, 2);
        Need(a.isIndirect() == b.isIndirect());
        if (a.isIndirect()) {
            Need(!sources[source]->tree.count(a.getObjGen()) && !output.tree.count(b.getObjGen()));
            Origin origin{source, a.getObjGen()}; auto known = forward.find(origin);
            if (known != forward.end()) { Need(known->second == b.getObjGen()); return; }
            Need(!reverse.count(b.getObjGen())); forward.emplace(origin, b.getObjGen()); reverse.emplace(b.getObjGen(), origin);
        }
        if (a.isNumber() && b.isNumber()) { Need(a.unparseResolved() == b.unparseResolved()); return; }
        Need(a.getTypeCode() == b.getTypeCode());
        if (a.isStream()) {
            auto rawA = Stream(a, false, point), rawB = Stream(b, false, point);
            auto decodedA = Stream(a, true, point), decodedB = Stream(b, true, point);
            size_t used = rawA.size() + rawB.size() + decodedA.size() + decodedB.size();
            Need(used <= streamBudget, 2); streamBudget -= used; Need(decodedA == decodedB);
            if (rawA == rawB) dict(a.getDict(), b.getDict(), source, depth + 1);
            else {
                // ONLY the observed PDFium unfiltered -> Flate transport. This
                // never applies to final output or an already filtered source.
                H ad = a.getDict(), bd = b.getDict();
                Need(nativeTransport && !ad.hasKey("/Filter") && !ad.hasKey("/DecodeParms") &&
                    bd.getKey("/Filter").isNameAndEquals("/FlateDecode") && !bd.hasKey("/DecodeParms"));
                dict(ad, bd, source, depth + 1, {"/Length", "/Filter"});
            }
        } else if (a.isDictionary()) dict(a, b, source, depth + 1);
        else if (a.isArray()) {
            Need(a.getArrayNItems() == b.getArrayNItems());
            for (int i = 0; i < a.getArrayNItems(); ++i) value(a.getArrayItem(i), b.getArrayItem(i), source, depth + 1);
        } else Need(a.unparseResolved() == b.unparseResolved());
    }
    void prove(LDUPdfPagePlan *plan) {
        Need(output.pages.size() == plan.pages.count);
        dict(sources[0]->pdf.getRoot(), output.pdf.getRoot(), 0, 0, {"/Pages"});
        std::set<std::string> trailerSkip = {"/Size", "/Root"};
        if (nativeTransport) {
            // Measured native writer serialization only. IDs never enter the
            // destination graph; the strict final proof compares both strings.
            H id = output.pdf.getTrailer().getKey("/ID");
            Need(id.isArray() && id.getArrayNItems() == 2);
            for (H s : id.getArrayAsVector()) Need(s.isString() && s.getStringValue().size() > 0 && s.getStringValue().size() <= 64);
            trailerSkip.insert("/ID");
            ProveIntermediateInfo(*sources[0], output, point, nodes, streamBudget);
            trailerSkip.insert("/Info");
        }
        dict(sources[0]->pdf.getTrailer(), output.pdf.getTrailer(), 0, 0, trailerSkip);
        for (size_t i = 0; i < output.pages.size(); ++i) {
            Safe(point); LDUPdfPageOccurrence *intent = plan.pages[i];
            Need(intent.sourceIndex >= 0 && size_t(intent.sourceIndex) < sources.size());
            auto& source = *sources[size_t(intent.sourceIndex)];
            Need(intent.pageIndex >= 0 && size_t(intent.pageIndex) < source.pages.size());
            H old = source.pages[size_t(intent.pageIndex)], next = output.pages[i];
            Geometry(next, intent);
            dict(old, next, size_t(intent.sourceIndex), 0, {"/Parent", "/MediaBox", "/CropBox", "/Rotate", "/Resources"});
            value(Effective(old, "/Resources"), Effective(next, "/Resources"), size_t(intent.sourceIndex));
            for (auto name : {"/MediaBox", "/CropBox", "/Rotate"}) {
                bool selected = (intent.geometryChange == LDUPdfPageGeometryChangeMedia && std::string(name) == "/MediaBox") ||
                    (intent.geometryChange == LDUPdfPageGeometryChangeCrop && std::string(name) == "/CropBox") ||
                    (intent.geometryChange == LDUPdfPageGeometryChangeRotation && std::string(name) == "/Rotate");
                if (!selected) value(Effective(old, name), Effective(next, name), size_t(intent.sourceIndex));
            }
        }
    }
};

// Only the intermediate /Info proof uses this bounded ASCII decimal tuple.
// No binary floating point, exponent, tolerance, object mutation or final-token
// normalization. Coefficient and scale are exact even beyond Double precision.
struct InfoDecimal {
    bool negative;
    std::string coefficient;
    size_t scale;
};
InfoDecimal Decimal(std::string const& token) {
    Need(!token.empty()); Need(token.size() <= 128, 2);
    size_t at = 0; bool negative = false, dot = false; size_t scale = 0;
    if (token[at] == '+' || token[at] == '-') { negative = token[at] == '-'; ++at; }
    std::string digits;
    for (; at < token.size(); ++at) {
        char c = token[at];
        if (c == '.') { Need(!dot); dot = true; continue; }
        Need(c >= '0' && c <= '9'); digits.push_back(c); if (dot) ++scale;
    }
    Need(!digits.empty());
    auto first = digits.find_first_not_of('0');
    if (first == std::string::npos) return {false, "0", 0};
    digits.erase(0, first);
    while (scale && digits.back() == '0') { digits.pop_back(); --scale; }
    return {negative, std::move(digits), scale};
}

// A separate Info bijection is sound ONLY after both graphs prove that no
// indirect object reachable from /Info is also reachable outside /Info. Refuse
// ambiguous shared roles, including references reached through page parents,
// Resources, Catalog metadata or another trailer key. Never let a prior Info
// visit suppress the existing strict page/resource comparison's work.
void InfoRoleExclusive(Graph& graph, BOOL (^point)(void)) {
    std::set<QPDFObjGen> info, other; size_t nodes = 0;
    std::function<void(H, std::set<QPDFObjGen>&, unsigned)> visit = [&](H h, std::set<QPDFObjGen>& seen, unsigned depth) {
        Safe(point); Need(++nodes <= 200000 && depth <= 96, 2);
        if (h.isIndirect() && !seen.insert(h.getObjGen()).second) return;
        if (h.isStream()) visit(h.getDict(), seen, depth + 1);
        else if (h.isDictionary()) for (auto const& key : h.getKeys()) visit(h.getKey(key), seen, depth + 1);
        else if (h.isArray()) for (H item : h.getArrayAsVector()) visit(item, seen, depth + 1);
    };
    H trailer = graph.pdf.getTrailer(); visit(trailer.getKey("/Info"), info, 0);
    for (auto const& key : trailer.getKeys()) if (key != "/Info") visit(trailer.getKey(key), other, 0);
    for (auto const& id : info) Need(!other.count(id));
    Need(!graph.pdf.anyWarnings());
}

void ProveIntermediateInfo(Graph& source, Graph& output, BOOL (^point)(void), size_t& nodes, size_t& streamBudget) {
    H a = source.pdf.getTrailer(), b = output.pdf.getTrailer();
    Need(a.hasKey("/Info") == b.hasKey("/Info"));
    if (!a.hasKey("/Info")) return;
    a = a.getKey("/Info"); b = b.getKey("/Info");
    Need(a.isDictionary() && b.isDictionary());
    InfoRoleExclusive(source, point); InfoRoleExclusive(output, point);
    std::map<QPDFObjGen, QPDFObjGen> forward, reverse;
    // Separate visits for numeric Info and strict stream-dictionary contexts.
    std::set<QPDFObjGen> numericVisits, strictVisits;
    std::function<void(H, H, unsigned, bool)> value;
    auto dict = [&](H x, H y, unsigned depth, bool numbers, std::set<std::string> skip = {}) {
        Need(x.isDictionary() && y.isDictionary()); auto keys = x.getKeys(), other = y.getKeys();
        for (auto const& k : skip) { keys.erase(k); other.erase(k); }
        Need(keys == other);
        for (auto const& k : keys) value(x.getKey(k), y.getKey(k), depth + 1, numbers);
    };
    value = [&](H x, H y, unsigned depth, bool numbers) {
        Safe(point); Need(++nodes <= 200000 && depth <= 96, 2);
        Need(x.isIndirect() == y.isIndirect());
        if (x.isIndirect()) {
            auto known = forward.find(x.getObjGen());
            if (known == forward.end()) {
                Need(!reverse.count(y.getObjGen()));
                forward.emplace(x.getObjGen(), y.getObjGen()); reverse.emplace(y.getObjGen(), x.getObjGen());
            } else Need(known->second == y.getObjGen());
            auto& visited = numbers ? numericVisits : strictVisits;
            if (!visited.insert(x.getObjGen()).second) return;
        }
        Need(x.getTypeCode() == y.getTypeCode());
        if (numbers && x.isNumber()) {
            auto old = Decimal(x.unparseResolved()), next = Decimal(y.unparseResolved());
            Need(old.negative == next.negative && old.coefficient == next.coefficient && old.scale == next.scale);
        } else if (x.isStream()) {
            auto rawA = Stream(x, false, point), rawB = Stream(y, false, point);
            auto decodedA = Stream(x, true, point), decodedB = Stream(y, true, point);
            size_t used = rawA.size() + rawB.size() + decodedA.size() + decodedB.size();
            Need(used <= streamBudget, 2); streamBudget -= used; Need(decodedA == decodedB);
            if (rawA == rawB) dict(x.getDict(), y.getDict(), depth + 1, false);
            else {
                H xd = x.getDict(), yd = y.getDict();
                Need(!xd.hasKey("/Filter") && !xd.hasKey("/DecodeParms") &&
                    yd.getKey("/Filter").isNameAndEquals("/FlateDecode") && !yd.hasKey("/DecodeParms"));
                dict(xd, yd, depth + 1, false, {"/Length", "/Filter"});
            }
        } else if (x.isDictionary()) dict(x, y, depth + 1, numbers);
        else if (x.isArray()) {
            Need(x.getArrayNItems() == y.getArrayNItems());
            for (int i = 0; i < x.getArrayNItems(); ++i) value(x.getArrayItem(i), y.getArrayItem(i), depth + 1, numbers);
        } else Need(x.unparseResolved() == y.unparseResolved());
    };
    value(a, b, 0, true);
}

struct Proof {
    std::vector<std::unique_ptr<Graph>> sources;
    std::vector<std::unique_ptr<Graph>> raw;
    Proof(NSArray<LDUPdfPageInput *> *inputs, NSArray<LDUPdfPagePlan *> *plans, NSArray<NSData *> *candidates,
          BOOL (^point)(void)) {
        Need(inputs.count && inputs.count <= 8 && plans.count && plans.count <= 1000 && candidates.count == plans.count);
        size_t inputBytes = 0, sourcePages = 0, outputBytes = 0, outputPages = 0;
        for (LDUPdfPageInput *input in inputs) {
            Safe(point); Need(input.bytes.length <= InputLimit - inputBytes, 2); inputBytes += input.bytes.length;
            auto graph = std::make_unique<Graph>(input.bytes, point);
            Need(input.pageCount > 0 && graph->pages.size() == size_t(input.pageCount));
            Need(graph->pages.size() <= 1000 - sourcePages, 2); sourcePages += graph->pages.size();
            sources.push_back(std::move(graph));
        }
        // Prove ALL native outputs before mutating ANY destination graph.
        for (NSUInteger i = 0; i < plans.count; ++i) {
            Safe(point); Need(candidates[i].length <= ReplyLimit - outputBytes, 2); outputBytes += candidates[i].length;
            Need(plans[i].pages.count && plans[i].pages.count <= 1000 - outputPages, 2); outputPages += plans[i].pages.count;
            auto graph = std::make_unique<Graph>(candidates[i], point);
            Comparison comparison(sources, *graph, point, true); comparison.prove(plans[i]);
            raw.push_back(std::move(graph));
        }
    }
};

// This is the existing pinned writer configuration/OWN-trailer restoration
// pattern, bounded to T048. qpdf's defaults do NOT preserve original IDs.
NSData *Write(QPDF& pdf, BOOL (^point)(void)) {
    H originalID = pdf.getTrailer().getKey("/ID"); bool hasID = pdf.getTrailer().hasKey("/ID");
    if (hasID) { Need(originalID.isArray() && originalID.getArrayNItems() == 2); for (H s : originalID.getArrayAsVector()) Need(s.isString()); }
    Bytes output(ReplyLimit, point); Safe(point);
    {
        QPDFWriter writer(pdf); writer.setOutputPipeline(&output); writer.setObjectStreamMode(qpdf_o_disable);
        writer.setStreamDataMode(qpdf_s_preserve); writer.setDecodeLevel(qpdf_dl_none); writer.setCompressStreams(false);
        writer.setContentNormalization(false); writer.setPreserveUnreferencedObjects(false); writer.write();
    }
    Safe(point); Need(!pdf.anyWarnings()); auto& s = output.bytes; const std::string marker = "\nstartxref\n";
    auto pos = s.rfind(marker); Need(pos != std::string::npos && s.size() - pos < 128, 4);
    auto number = pos + marker.size(), end = s.find('\n', number); Need(end != std::string::npos && end > number, 4);
    size_t xref = 0;
    for (size_t i = number; i < end; ++i) { Need(s[i] >= '0' && s[i] <= '9' && xref <= ReplyLimit / 10, 4); xref = xref * 10 + size_t(s[i] - '0'); }
    Need(xref < pos && s.compare(xref, 5, "xref\n") == 0 && s.substr(end) == "\n%%EOF\n", 4);
    BufferInputSource table("T048-own-xref", s.substr(xref)); QPDFTokenizer lexer; size_t tokens = 0;
    auto next = [&]() { Safe(point); Need(++tokens <= 100000, 2); return lexer.readToken(table, "T048-own-xref", false, 128); };
    Need(next().isWord("xref"), 4); size_t trailer = 0;
    while (true) {
        auto first = next(); if (first.isWord("trailer")) { trailer = xref + size_t(table.getLastOffset()); break; }
        Need(first.isInteger(), 4); auto countToken = next(); Need(countToken.isInteger(), 4);
        auto value = countToken.getValue(); Need(!value.empty() && value.size() <= 5, 4); size_t count = 0;
        for (char c : value) { Need(c >= '0' && c <= '9', 4); count = count * 10 + size_t(c - '0'); }
        Need(count > 0 && count <= 20000, 2);
        for (size_t i = 0; i < count; ++i) { Need(next().isInteger() && next().isInteger(), 4); auto flag = next(); Need(flag.isWord("n") || flag.isWord("f"), 4); }
    }
    Need(trailer > 0 && trailer < pos, 4);
    __attribute__((objc_precise_lifetime)) NSData *raw = [NSData dataWithBytes:s.data() length:s.size()];
    QPDF written; Read(written, raw, point);
    H t = written.getTrailer();
    if (hasID) t.replaceKey("/ID", H::parse(originalID.unparseResolved())); else t.removeKey("/ID");
    auto suffix = "trailer\n" + t.unparseResolved() + s.substr(pos);
    Need(trailer + suffix.size() <= ReplyLimit, 2); s.replace(trailer, s.size() - trailer, suffix);
    return [NSData dataWithBytes:s.data() length:s.size()];
}

H Rectangle(CGRect r) {
    H result = H::newArray();
    for (double n : {CGRectGetMinX(r), CGRectGetMinY(r), CGRectGetMaxX(r), CGRectGetMaxY(r)}) {
        Need(std::isfinite(n)); result.appendItem(H::newReal(n, 10));
    }
    return result;
}
NSData *Apply(Proof& proof, LDUPdfPageInput *primary, LDUPdfPagePlan *plan, BOOL (^point)(void)) {
    // Read ORIGINAL destination again; raw SDK graph is never a writer input.
    Graph destination(primary.bytes, point); QPDF& base = destination.pdf;
    std::vector<H> pages;
    H tree = base.makeIndirectObject(H::newDictionary()), kids = H::newArray();
    // Import caches live for this entire output, including noncontiguous runs.
    // Source zero maps to existing ORIGINAL object IDs, so a copied source-zero
    // page and a retained one keep the same resource/content aliases.
    std::map<Origin, H> imported; size_t nodes = 0;
    std::function<H(H, size_t, unsigned)> copy = [&](H h, size_t source, unsigned depth) -> H {
        Safe(point); Need(++nodes <= 200000 && depth <= 96, 2);
        if (h.isIndirect()) {
            Need(!proof.sources[source]->tree.count(h.getObjGen()));
            Origin origin{source, h.getObjGen()}; auto known = imported.find(origin);
            if (known != imported.end()) return known->second;
            H result = source == 0 ? base.getObject(h.getObjGen()) : base.copyForeignObject(h);
            imported.emplace(origin, result); return result;
        }
        if (h.isDictionary()) {
            H result = H::newDictionary(); for (auto const& key : h.getKeys()) result.replaceKey(key, copy(h.getKey(key), source, depth + 1)); return result;
        }
        if (h.isArray()) {
            H result = H::newArray(); for (H item : h.getArrayAsVector()) result.appendItem(copy(item, source, depth + 1)); return result;
        }
        Need(!h.isStream() && !h.isReserved() && !h.isOperator() && !h.isInlineImage());
        return H::parse(h.unparseResolved());
    };
    std::set<NSInteger> retained;
    for (LDUPdfPageOccurrence *intent in plan.pages) {
        Safe(point); size_t source = size_t(intent.sourceIndex), ordinal = size_t(intent.pageIndex);
        H original = proof.sources[source]->pages[ordinal]; H page;
        if (intent.retained) {
            Need(source == 0 && retained.insert(intent.pageIndex).second);
            page = destination.pages[ordinal];
        } else page = base.makeIndirectObject(H::newDictionary());
        // Materialize only original effective attributes, never SDK-generated
        // defaults. Do this before detaching the old parent tree.
        for (auto const& key : original.getKeys()) if (key != "/Parent") page.replaceKey(key, copy(original.getKey(key), source, 0));
        for (auto name : {"/MediaBox", "/CropBox", "/Rotate", "/Resources"}) {
            H effective = Effective(original, name); if (!effective.isNull()) page.replaceKey(name, copy(effective, source, 0));
        }
        switch (intent.geometryChange) {
            case LDUPdfPageGeometryChangeUnchanged: break;
            case LDUPdfPageGeometryChangeMedia: page.replaceKey("/MediaBox", Rectangle(intent.mediaBox)); break;
            case LDUPdfPageGeometryChangeCrop: page.replaceKey("/CropBox", Rectangle(intent.cropBox)); break;
            case LDUPdfPageGeometryChangeRotation: page.replaceKey("/Rotate", H::newInteger(intent.rotation)); break;
            default: Need(false);
        }
        page.replaceKey("/Parent", tree); kids.appendItem(page); pages.push_back(page);
    }
    tree.replaceKey("/Type", H::newName("/Pages")); tree.replaceKey("/Kids", kids); tree.replaceKey("/Count", H::newInteger(pages.size()));
    base.getRoot().replaceKey("/Pages", tree);
    NSData *bytes = Write(base, point);
    Graph finalGraph(bytes, point); Comparison exact(proof.sources, finalGraph, point, false); exact.prove(plan);
    // The independent Swift verifier still runs over these actual final bytes.
    Safe(point); return bytes;
}
NSArray<NSData *> *Conserve(NSArray<LDUPdfPageInput *> *inputs, NSArray<LDUPdfPagePlan *> *plans,
                           NSArray<NSData *> *raw, BOOL (^point)(void)) {
    Proof proof(inputs, plans, raw, point); NSMutableArray<NSData *> *outputs = [NSMutableArray array]; size_t total = 0;
    for (LDUPdfPagePlan *plan in plans) {
        NSData *bytes = Apply(proof, inputs[0], plan, point);
        Need(bytes.length <= ReplyLimit - total, 2); total += bytes.length; [outputs addObject:bytes];
    }
    Safe(point); return [outputs copy];
}
} // namespace PageConservation

NSArray<NSData *> *LDUPdfTransformPagesConserving(FPDF_DOCUMENT primary, NSArray<LDUPdfPageInput *> *inputs,
    NSArray<LDUPdfPagePlan *> *plans, BOOL (NS_NOESCAPE ^safePoint)(void), NSInteger& code) {
    // Keep cancellation sticky even if a library catches a pipeline exception.
    // No further client checkpoint runs after the first refusal.
    __block BOOL stopped = NO;
    BOOL (^point)(void) = ^BOOL {
        if (stopped) return NO;
        if (!safePoint || !safePoint()) { stopped = YES; return NO; }
        return YES;
    };
    // Diagnostics still use the genuine public operation's raw serialization.
    NSArray<NSData *> *raw = LDUPdfTransformPages(primary, inputs, plans, point, code);
    if (!raw || code) return nil;
    @try { try { return PageConservation::Conserve(inputs, plans, raw, point); }
        catch (PageConservation::Refusal const& refusal) { code = refusal.code; }
        catch (std::bad_alloc const&) { code = 2; }
        catch (...) { code = 9; }
    } @catch (__unused NSException *exception) { code = 9; }
    if (stopped) code = 3;
    return nil;
}

#if DEBUG
@implementation LDUPdfPageConservationQualification
+ (BOOL)verifyInputs:(NSArray<LDUPdfPageInput *> *)inputs plans:(NSArray<LDUPdfPagePlan *> *)plans
    candidates:(NSArray<NSData *> *)candidates safePoint:(BOOL (NS_NOESCAPE ^)(void))safePoint error:(NSError **)error {
    NSInteger code = 0;
    __block BOOL stopped = NO;
    BOOL (^point)(void) = ^BOOL {
        if (stopped) return NO;
        if (!safePoint || !safePoint()) { stopped = YES; return NO; }
        return YES;
    };
    @try { try {
        PageConservation::Need(NSClassFromString(@"XCTestCase") != Nil, 5);
        PageConservation::Proof proof(inputs, plans, candidates, point); return YES;
    } catch (PageConservation::Refusal const& refusal) { code = refusal.code; }
      catch (std::bad_alloc const&) { code = 2; } catch (...) { code = 9; }
    } @catch (__unused NSException *exception) { code = 9; }
    if (stopped) code = 3;
    if (error) *error = [NSError errorWithDomain:@"LDUPdfPageConservationProof" code:code userInfo:nil];
    return NO;
}
@end
#endif
