#import "ContentResourceConservation.h"
#if DEBUG
#include <PDFium/fpdf_edit.h>
#include <PDFium/fpdf_text.h>
#include <qpdf/QPDF.hh>
#include <qpdf/QPDFWriter.hh>
#include <qpdf/QPDFObjectHandle.hh>
#include <qpdf/Pipeline.hh>
#include <qpdf/QPDFLogger.hh>
#include <qpdf/QPDFTokenizer.hh>
#include <qpdf/BufferInputSource.hh>
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <functional>
#include <map>
#include <new>
#include <set>
#include <string>
#include <utility>
#include <vector>

namespace {
using H = QPDFObjectHandle;
constexpr size_t MiB = 1024u * 1024u;
constexpr size_t InputLimit = 16 * MiB, OutputLimit = 32 * MiB;
struct Refusal { NSInteger code; const char *gate; };
void Need(bool ok, const char *gate, NSInteger code = 5) { if (!ok) throw Refusal{code, gate}; }
// Cap BEFORE allocating/appending, including while decoding a hostile stream.
// Internal qpdf parser allocations/time are still subject to the worker watchdog.
class QPDF_DLL_CLASS BoundedBytes final : public Pipeline {
  public:
    std::string bytes;
    explicit BoundedBytes(size_t cap, const char *gate = "memory-limit")
        : Pipeline("private-memory", nullptr), cap(cap), gate(gate) {}
    void write(unsigned char const *p, size_t n) override {
        Need(n <= cap - bytes.size(), gate, 2);
        bytes.append(reinterpret_cast<char const *>(p), n);
    }
    void finish() override {}
  private:
    size_t cap;
    const char *gate;
};
std::string StreamBytes(H stream, bool decoded = false, size_t cap = MiB,
                        const char *gate = "memory-limit") {
    BoundedBytes sink(decoded ? cap : InputLimit, gate);
    bool attempted = false;
    Need(stream.pipeStreamData(&sink, &attempted, 0,
        decoded ? qpdf_dl_generalized : qpdf_dl_none, false, false), "stream-data");
    if (decoded) Need(stream.getDict().getKey("/Filter").isNull() || attempted, "unsupported-appearance-filter");
    return std::move(sink.bytes);
}
std::vector<H> Array(H a, size_t cap = 1000) {
    Need(a.isArray(), "array-type");
    Need(a.getArrayNItems() >= 0 && static_cast<size_t>(a.getArrayNItems()) <= cap, "array-limit", 2);
    return a.getArrayAsVector();
}
std::string Name(H d, char const *k) {
    H h = d.getKey(k); return h.isName() ? h.getName() : "";
}
void Absent(H d, std::initializer_list<char const *> keys, const char *gate, NSInteger code = 5) {
    for (auto k : keys) Need(!d.hasKey(k), gate, code);
}

// Read every xref entry without getAllObjects(), whose documented implicit
// fixDanglingReferences() could silently replace an invalid reference with null.
// Resolving all objects and checking warnings precedes creating ANY output.
void ValidateSource(QPDF& pdf) {
    Need(!pdf.isEncrypted(), "protected-source", 8);
    auto xref = pdf.getXRefTable(); Need(xref.size() <= 4096, "object-limit", 2);
    size_t budget = 16 * MiB, nodes = 0;
    std::set<QPDFObjGen> seen;
    std::function<void(H, unsigned)> visit = [&](H h, unsigned depth) {
        Need(!pdf.anyWarnings(), "source-warning");
        Need(++nodes <= 32768 && depth <= 64, "graph-limit", 2);
        if (h.isIndirect()) {
            auto entry = xref.find(h.getObjGen());
            Need(entry != xref.end() && entry->second.getType() != 0, "dangling-reference");
            if (!seen.insert(h.getObjGen()).second) return;
        }
        if (h.isStream()) {
            H d = h.getDict(), length = d.getKey("/Length");
            // Never guess the extent using Length1, SFNT tables or whitespace.
            Need(length.isInteger() && length.getIntValue() >= 0 &&
                 length.getIntValue() <= static_cast<long long>(InputLimit), "undeclared-stream-length");
            auto filter = d.getKey("/Filter");
            Need(filter.isNull() || filter.isNameAndEquals("/FlateDecode"), "unsupported-filter");
            Need(d.getKey("/DecodeParms").isNull(), "unsupported-filter-parameters");
            Need(static_cast<size_t>(length.getIntValue()) <= budget, "stream-budget", 2);
            auto raw = StreamBytes(h);
            Need(raw.size() == static_cast<size_t>(length.getIntValue()), "stream-length-mismatch");
            Need(raw.size() <= budget, "stream-budget", 2); budget -= raw.size();
            auto decoded = StreamBytes(h, true, std::min(MiB, budget));
            Need(decoded.size() <= budget, "decode-budget", 2); budget -= decoded.size();
            visit(d, depth + 1);
        } else if (h.isDictionary()) {
            // URI links on surviving annotations remain inert and are preserved.
            // Refuse executable/dynamic content and every signature/certification.
            Absent(h, {"/AA", "/OpenAction", "/JS", "/XFA"}, "active-content");
            Absent(h, {"/Perms", "/ByteRange"}, "signature-policy", 8);
            Need(Name(h, "/FT") != "/Sig" && Name(h, "/Type") != "/Sig", "signature-policy", 8);
            auto action = Name(h, "/S");
            Need(action != "/JavaScript" && action != "/Launch" && action != "/SubmitForm" &&
                 action != "/ImportData" && action != "/GoToR", "active-content");
            Need(h.getKeys().size() <= 128, "dictionary-limit", 2);
            for (auto const& k : h.getKeys()) {
                H value = h.getKey(k);
                visit(value, depth + 1);
            }
        } else if (h.isArray()) {
            for (auto c : Array(h, 4096)) visit(c, depth + 1);
        } else {
            Need(!h.isReserved() && !h.isOperator() && !h.isInlineImage(), "invalid-object");
        }
    };
    visit(pdf.getTrailer(), 0);
    for (auto const& entry : xref) {
        // Free entries have no object; do not resolve them as live null objects.
        Need(entry.second.getType() == 0 || entry.second.getType() == 1, "compressed-objects-unsupported");
        if (entry.second.getType() != 0) visit(pdf.getObject(entry.first), 0);
    }
    Need(!pdf.anyWarnings(), "source-warning");
}
// Check declared extents in the ORIGINAL bytes before resolving stream objects.
// The tokenizer skips strings/comments, so a literal "stream" is never treated
// as syntax. Do not search for a later endstream or recover/trim a payload.
// Charge bytes read by the tokenizer, including skipped whitespace/comments,
// across ALL seeks/objects. Its small internal read-ahead is charged as well.
class QPDF_DLL_CLASS SourceScanInput final : public BufferInputSource {
    size_t remaining = MiB;
  public:
    explicit SourceScanInput(std::string const& bytes) : BufferInputSource("selected-memory", bytes) {}
    size_t read(char *buffer, size_t length) override {
        Need(length <= remaining, "source-scan-limit", 2);
        size_t n = BufferInputSource::read(buffer, length); remaining -= n; return n;
    }
};
void ValidateDeclaredStreamEnds(QPDF& pdf, NSData *data) {
    std::string bytes(static_cast<char const *>(data.bytes), data.length);
    SourceScanInput input(bytes);
    auto xref = pdf.getXRefTable();
    Need(xref.size() <= 4096, "object-limit", 2);
    std::set<qpdf_offset_t> offsets;
    for (auto const& entry : xref) if (entry.second.getType() == 1) {
        auto offset = entry.second.getOffset();
        Need(offset >= 0 && static_cast<size_t>(offset) < bytes.size() &&
             offsets.insert(offset).second, "strict-parser-refusal");
    }
    size_t tokens = 0;
    for (auto const& entry : xref) {
        if (entry.second.getType() != 1) continue;
        QPDFTokenizer lexer;
        auto next = [&]() {
            Need(++tokens <= 32768, "content-token-limit", 2);
            auto token = lexer.readToken(input, "selected-memory", false, InputLimit);
            Need(token.getType() != QPDFTokenizer::tt_bad, "source-token"); return token;
        };
        input.seek(entry.second.getOffset(), SEEK_SET);
        auto object = next();
        Need(object.isInteger() && object.getValue() == std::to_string(entry.first.getObj()), "strict-parser-refusal");
        auto generation = next();
        Need(generation.isInteger() && generation.getValue() == std::to_string(entry.first.getGen()), "strict-parser-refusal");
        Need(next().isWord("obj"), "strict-parser-refusal");
        auto first = next();
        if (first.getType() != QPDFTokenizer::tt_dict_open) continue;
        auto start = input.getLastOffset(); unsigned depth = 1;
        while (depth) {
            auto token = next();
            if (token.getType() == QPDFTokenizer::tt_dict_open) Need(++depth <= 64, "graph-limit", 2);
            if (token.getType() == QPDFTokenizer::tt_dict_close) --depth;
        }
        auto end = input.tell();
        if (!next().isWord("stream")) continue;
        H dictionary = H::parse(&pdf, bytes.substr(static_cast<size_t>(start), static_cast<size_t>(end - start)));
        H length = dictionary.getKey("/Length");
        Need(length.isInteger() && length.getIntValue() >= 0 &&
             length.getIntValue() <= static_cast<long long>(InputLimit), "undeclared-stream-length");
        size_t at = static_cast<size_t>(input.tell());
        auto eol = [&]() {
            if (at < bytes.size() && bytes[at] == '\r') { ++at; if (at < bytes.size() && bytes[at] == '\n') ++at; return true; }
            if (at < bytes.size() && bytes[at] == '\n') { ++at; return true; }
            return false;
        };
        Need(eol() && static_cast<size_t>(length.getIntValue()) <= bytes.size() - at, "inconsistent-stream-length");
        at += static_cast<size_t>(length.getIntValue());
        if (bytes.compare(at, 9, "endstream") != 0) eol(); // one syntax EOL, never payload trimming
        Need(bytes.compare(at, 9, "endstream") == 0, "inconsistent-stream-length");
        input.seek(static_cast<qpdf_offset_t>(at), SEEK_SET);
        Need(next().isWord("endstream") && next().isWord("endobj"), "inconsistent-stream-length");
    }
}
void Read(QPDF& pdf, NSData *data) {
    Need(data.length > 0 && data.length <= InputLimit, "input-limit", 2);
    auto logger = QPDFLogger::create();
    logger->setInfo(logger->discard()); logger->setWarn(logger->discard()); logger->setError(logger->discard());
    pdf.setLogger(logger);
    pdf.setSuppressWarnings(true); pdf.setAttemptRecovery(false); pdf.setMaxWarnings(1);
    pdf.processMemoryFile("selected-memory", static_cast<char const *>(data.bytes), data.length);
    ValidateDeclaredStreamEnds(pdf, data);
    ValidateSource(pdf);
}

// The admitted resource graph is deliberately small: complete simple Type1
// dictionaries and RGB8 images, including every unused entry and alias. Any
// nested font, Form, mask, pattern, color space or inherited scope refuses.
void Keys(H d, std::set<std::string> const& allowed) {
    Need(d.isDictionary() && d.getKeys().size() <= allowed.size(), "resource-dictionary");
    for (auto const& k : d.getKeys()) Need(allowed.count(k), "nested-or-unknown-resource");
}
std::string FontSignature(H font) {
    Keys(font, {"/Type", "/Subtype", "/BaseFont", "/Encoding"});
    Need(Name(font, "/Type") == "/Font" && Name(font, "/Subtype") == "/Type1", "simple-font-only");
    auto base = Name(font, "/BaseFont");
    Need(base == "/Helvetica" || base == "/Courier" || base == "/Times-Roman", "standard-font-only");
    Need(!font.hasKey("/Encoding") || Name(font, "/Encoding") == "/WinAnsiEncoding", "simple-encoding-only");
    std::string result;
    for (auto const& key : font.getKeys()) {
        auto value = font.getKey(key); Need(value.isName(), "simple-font-value");
        result += key + "=" + value.getName() + ";";
    }
    return result;
}
std::string ImageSignature(H image, bool includeBytes) {
    Need(image.isStream(), "image-stream"); H d = image.getDict();
    Keys(d, {"/Type", "/Subtype", "/Width", "/Height", "/ColorSpace", "/BitsPerComponent", "/Length", "/Filter"});
    Need(Name(d, "/Type") == "/XObject" && Name(d, "/Subtype") == "/Image" &&
         Name(d, "/ColorSpace") == "/DeviceRGB", "simple-rgb-image-only");
    auto w = d.getKey("/Width"), h = d.getKey("/Height"), b = d.getKey("/BitsPerComponent");
    Need(w.isInteger() && h.isInteger() && b.isInteger() && b.getIntValue() == 8 &&
         w.getIntValue() > 0 && w.getIntValue() <= 512 && h.getIntValue() > 0 && h.getIntValue() <= 512,
         "image-dimensions");
    auto bytes = StreamBytes(image, true);
    Need(bytes.size() == static_cast<size_t>(w.getIntValue() * h.getIntValue() * 3), "image-extent");
    std::string result = std::to_string(w.getIntValue()) + ":" + std::to_string(h.getIntValue());
    if (includeBytes) result += ":" + bytes;
    return result;
}
void Resource(H h, bool text) { if (text) (void)FontSignature(h); else (void)ImageSignature(h, false); }
std::vector<H> Pages(QPDF& pdf) {
    H root = pdf.getRoot(), tree = root.getKey("/Pages");
    Need(tree.isDictionary() && Name(tree, "/Type") == "/Pages", "page-tree");
    // No inherited resources or geometry. No recursive page-tree expansion.
    Absent(tree, {"/Resources", "/MediaBox", "/CropBox", "/Rotate", "/Parent"}, "inherited-page-scope");
    auto count = tree.getKey("/Count"); Need(count.isInteger() && count.getIntValue() == 2, "two-pages-only");
    auto pages = Array(tree.getKey("/Kids"), 2); Need(pages.size() == 2, "two-pages-only");
    for (H page : pages) {
        Keys(page, {"/Type", "/Parent", "/MediaBox", "/CropBox", "/Rotate", "/Resources", "/Contents"});
        Need(Name(page, "/Type") == "/Page" && page.getKey("/Parent").isSameObjectAs(tree) &&
             page.getKey("/MediaBox").isArray() && page.getKey("/Resources").isDictionary(), "explicit-page-scope");
    }
    return pages;
}
H Resources(H page, bool generated) {
    H resources = page.getKey("/Resources");
    Keys(resources, generated ? std::set<std::string>{"/Font", "/XObject", "/ExtGState"} :
         std::set<std::string>{"/Font", "/XObject"});
    for (auto const& category : {"/Font", "/XObject"}) {
        H entries = resources.getKey(category); Need(entries.isDictionary() && entries.getKeys().size() <= 32, "resource-count");
        std::vector<H> earlier;
        for (auto const& name : entries.getKeys()) {
            Need(name.size() <= 128, "resource-name-limit", 2);
            H entry = entries.getKey(name); Need(entry.isIndirect(), "indirect-resource-identity");
            bool font = std::string(category) == "/Font";
            Resource(entry, font);
            // Equal payloads with distinct identities are deliberately outside
            // this feasibility domain. Aliases to ONE object remain supported.
            if (!generated) for (H other : earlier) {
                if (entry.isSameObjectAs(other)) continue;
                Need(font ? FontSignature(entry) != FontSignature(other) :
                     ImageSignature(entry, true) != ImageSignature(other, true), "ambiguous-resource-identity");
            }
            earlier.push_back(entry);
        }
    }
    if (resources.hasKey("/ExtGState")) {
        H states = resources.getKey("/ExtGState"); Need(generated && states.isDictionary() && states.getKeys().size() <= 16, "graphics-state");
        for (auto const& name : states.getKeys()) {
            H d = states.getKey(name); Keys(d, {"/BM", "/CA", "/ca"});
            Need(d.getKeys().size() == 3 && Name(d, "/BM") == "/Normal" &&
                 d.getKey("/CA").isNumber() && d.getKey("/CA").getNumericValue() == 1 &&
                 d.getKey("/ca").isNumber() && d.getKey("/ca").getNumericValue() == 1, "nonneutral-graphics-state");
        }
    }
    return resources;
}
std::string Contents(H page) {
    H h = page.getKey("/Contents"); auto streams = h.isArray() ? Array(h, 16) : std::vector<H>{h};
    std::string bytes;
    for (H stream : streams) {
        Need(stream.isStream(), "content-stream"); auto part = StreamBytes(stream, true);
        Need(part.size() < MiB - bytes.size(), "content-array-limit", 2);
        bytes += part; bytes += '\n';
    }
    return bytes;
}
// Source-only, deliberately conservative boundary proof. A physical EOL must
// already terminate every part, outside strings/comments, and each TJ array
// must close within that part. The added newline is then only whitespace; it
// cannot manufacture a delimiter, finish a comment or split/complete a token.
// This does NOT relax or rewrite the generated-content parser below.
std::string SourceContents(H page) {
    H h = page.getKey("/Contents");
    if (!h.isArray()) return Contents(page);
    BoundedBytes joined(MiB, "content-array-limit");
    size_t tokens = 0;
    for (H stream : Array(h, 16)) {
        Need(stream.isStream(), "content-stream");
        Need(joined.bytes.size() < MiB, "content-array-limit", 2);
        auto part = StreamBytes(stream, true, MiB - joined.bytes.size() - 1, "content-array-limit");
        Need(!part.empty() && (part.back() == '\n' || part.back() == '\r'), "content-array-boundary");
        BufferInputSource input("content-boundary", part);
        QPDFTokenizer lexer; lexer.allowEOF(); lexer.includeIgnorable();
        unsigned arrays = 0;
        while (true) {
            Need(++tokens <= 8192, "boundary-token-limit", 2);
            auto token = lexer.readToken(input, "content-boundary", true, MiB);
            Need(token.getType() != QPDFTokenizer::tt_bad && token.getErrorMessage().empty(), "content-array-boundary");
            if (token.getType() == QPDFTokenizer::tt_eof) break;
            if (token.getType() == QPDFTokenizer::tt_array_open) Need(++arrays <= 1, "content-array-boundary");
            if (token.getType() == QPDFTokenizer::tt_array_close) {
                Need(arrays == 1, "content-array-boundary"); --arrays;
            }
        }
        Need(arrays == 0, "content-array-boundary");
        joined.write(reinterpret_cast<unsigned char const *>(part.data()), part.size());
        joined.write(reinterpret_cast<unsigned char const *>("\n"), 1);
    }
    return std::move(joined.bytes);
}
using Matrix = std::array<double, 6>;
const Matrix Identity{1, 0, 0, 1, 0, 0};
struct Draw {
    bool text; Matrix matrix; double size = 0;
    std::string bytes, name;
    H resource;
    size_t operand;
};
// A whole-page closed grammar proves alpha/blend defaults: the initial state is
// Normal/1/1, q/Q save and restore it, gs can only assign those same values, and
// there are no Forms or other state-changing operators. Unknowns refuse. State
// and q/Q span ALL content streams; no stream-local default assumption is used.
class QPDF_DLL_CLASS Content final : public H::ParserCallbacks {
    H resources;
    std::vector<size_t> args;
    std::vector<Matrix> stack;
    Matrix ctm = Identity, tm = Identity;
    bool inText = false, shown = false, hasFont = false, hasMatrix = false;
    size_t fontOperand = 0;
    double fontSize = 0;
    std::string fontName;
    double Number(size_t i) {
        Need(i < args.size() && tokens[args[i]].isNumber(), "numeric-operand");
        auto n = tokens[args[i]].getNumericValue(); Need(std::isfinite(n) && std::abs(n) <= 100000, "numeric-range"); return n;
    }
    void Count(size_t n) { Need(args.size() == n, "operand-count"); }
    void Emit(Draw draw) {
        Need(draws.size() < 64, "draw-count", 2);
        for (auto const& old : draws) Need(!(old.text == draw.text && old.matrix == draw.matrix &&
            (!draw.text || (old.size == draw.size && old.bytes == draw.bytes))), "ambiguous-occurrence");
        draws.push_back(std::move(draw));
    }
  public:
    std::vector<H> tokens;
    std::vector<Draw> draws;
    std::set<size_t> omitted;
    using H::ParserCallbacks::handleObject;
    explicit Content(H r) : resources(r) {}
    void contentSize(size_t n) override { Need(n <= MiB, "content-limit", 2); }
    void handleObject(H h) override {
        Need(tokens.size() < 8192, "token-count", 2);
        if (!h.isOperator()) {
            Need(args.size() < 6, "operand-count");
            if (h.isString()) Need(h.getStringValue().size() <= 4096, "text-limit", 2);
            else if (h.isName()) Need(h.getName().size() <= 128, "name-limit", 2);
            else if (h.isArray()) {
                auto a = Array(h, 1); Need(a.size() == 1 && a[0].isString() && a[0].getStringValue().size() <= 4096, "simple-tj-only");
            } else Need(h.isNumber(), "unsupported-operand");
            args.push_back(tokens.size()); tokens.push_back(h); return;
        }
        tokens.push_back(h); const auto op = h.getOperatorValue();
        if (op == "q") { Count(0); Need(!inText && stack.size() < 32, "q-scope"); stack.push_back(ctm); }
        else if (op == "Q") { Count(0); Need(!inText && !stack.empty(), "Q-scope"); ctm = stack.back(); stack.pop_back(); }
        else if (op == "cm") {
            Count(6); Need(!inText && ctm == Identity, "simple-transform-only");
            for (size_t i = 0; i < 6; ++i) ctm[i] = Number(i);
            Need(ctm[0] > 0 && ctm[1] == 0 && ctm[2] == 0 && ctm[3] > 0, "axis-aligned-transform-only");
        } else if (op == "gs") {
            Count(1); Need(!inText && tokens[args[0]].isName(), "gs-scope");
            H states = resources.getKey("/ExtGState"); Need(states.isDictionary() && states.hasKey(tokens[args[0]].getName()), "gs-binding");
            // Resources() validated the ENTIRE exact neutral dictionary.
            omitted.insert(args[0]); omitted.insert(tokens.size() - 1);
        } else if (op == "BT") {
            Count(0); Need(!inText && ctm == Identity, "text-scope");
            inText = true; shown = hasFont = hasMatrix = false;
        } else if (op == "ET") { Count(0); Need(inText && shown, "text-object"); inText = false; }
        else if (op == "Tf") {
            Count(2); Need(inText && !shown && !hasFont && tokens[args[0]].isName(), "font-scope");
            fontOperand = args[0]; fontName = tokens[args[0]].getName(); fontSize = Number(1);
            Need(fontSize > 0 && fontSize <= 256, "font-size"); hasFont = true;
        } else if (op == "Tm") {
            Count(6); Need(inText && !shown && !hasMatrix, "text-matrix-scope");
            for (size_t i = 0; i < 6; ++i) tm[i] = Number(i);
            Need(tm[0] == 1 && tm[1] == 0 && tm[2] == 0 && tm[3] == 1, "horizontal-text-only"); hasMatrix = true;
        } else if (op == "Tj" || op == "TJ") {
            Count(1); Need(inText && hasFont && hasMatrix && !shown, "single-text-show-only");
            H value = tokens[args[0]];
            if (op == "TJ") { auto a = Array(value, 1); Need(a.size() == 1, "simple-tj-only"); value = a[0]; }
            Need(value.isString(), "text-string"); auto bytes = value.getStringValue();
            Need(!bytes.empty() && bytes.size() <= 4096 && std::all_of(bytes.begin(), bytes.end(), [](unsigned char c) {
                return c >= 32 && c <= 126;
            }), "ascii-text-only");
            H font = resources.getKey("/Font").getKey(fontName); Resource(font, true);
            Emit({true, tm, fontSize, bytes, fontName, font, fontOperand}); shown = true;
        } else if (op == "Do") {
            Count(1); Need(!inText && tokens[args[0]].isName(), "image-scope");
            auto name = tokens[args[0]].getName(); H image = resources.getKey("/XObject").getKey(name); Resource(image, false);
            Emit({false, ctm, 0, "", name, image, args[0]});
        } else if (op == "rg" || op == "RG") { Count(3); for (size_t i = 0; i < 3; ++i) Need(Number(i) == 0, "black-only"); }
        else if (op == "w") { Count(1); Need(Number(0) == 1, "default-line-width-only"); }
        else if (op == "J" || op == "j" || op == "Tr") {
            Count(1); Need(Number(0) == 0 && (op != "Tr" || (inText && !shown)), "default-state-only");
        } else Need(false, "unsupported-content-operator");
        args.clear();
    }
    void handleEOF() override { Need(args.empty() && !inText && stack.empty() && ctm == Identity, "unbalanced-content"); }
    std::string Write() {
        BoundedBytes out(MiB);
        for (size_t i = 0; i < tokens.size(); ++i) if (!omitted.count(i)) {
            auto token = tokens[i].unparse(); out.write(reinterpret_cast<unsigned char const *>(token.data()), token.size());
            out.write(reinterpret_cast<unsigned char const *>("\n"), 1);
        }
        return std::move(out.bytes);
    }
};
void Parse(Content& parser, std::string const& bytes) {
    QPDF scratch; scratch.setSuppressWarnings(true); scratch.setAttemptRecovery(false);
    H contents = scratch.newStream(bytes); contents.parseAsContents(&parser);
    Need(!scratch.anyWarnings(), "content-warning");
}
// Verify the token manifest against the LIVE, pre-edit PDFium document. No raw
// pointers survive this function. Draw ordinal is used only after one-to-one
// type/matrix/text/font/pixel checks; separately saved object numbers never are.
void VerifyNative(FPDF_DOCUMENT document, std::vector<Content> const& pages) {
    Need(document && FPDF_GetPageCount(document) == 2, "native-page-count");
    for (int p = 0; p < 2; ++p) {
        struct PageOwner { FPDF_PAGE p; ~PageOwner() { if (p) FPDF_ClosePage(p); } } page{FPDF_LoadPage(document, p)};
        Need(page.p != nullptr, "native-page");
        struct TextOwner { FPDF_TEXTPAGE p; ~TextOwner() { if (p) FPDFText_ClosePage(p); } } text{FPDFText_LoadPage(page.p)};
        Need(text.p != nullptr && FPDFPage_CountObjects(page.p) == static_cast<int>(pages[p].draws.size()), "native-object-count");
        for (size_t i = 0; i < pages[p].draws.size(); ++i) {
            auto const& draw = pages[p].draws[i]; auto object = FPDFPage_GetObject(page.p, static_cast<int>(i));
            Need(object && FPDFPageObj_GetType(object) == (draw.text ? FPDF_PAGEOBJ_TEXT : FPDF_PAGEOBJ_IMAGE), "native-object-kind");
            FS_MATRIX m{}; Need(FPDFPageObj_GetMatrix(object, &m), "native-object-matrix");
            Need(Matrix{m.a, m.b, m.c, m.d, m.e, m.f} == draw.matrix, "native-object-matrix");
            if (draw.text) {
                float size = 0; Need(FPDFTextObj_GetFontSize(object, &size) && size == draw.size, "native-text-size");
                auto n = FPDFTextObj_GetText(object, text.p, nullptr, 0);
                Need(n == 2 * (draw.bytes.size() + 1) && n <= 8194, "native-text-extent");
                std::vector<unsigned short> units(n / 2);
                Need(FPDFTextObj_GetText(object, text.p, units.data(), n) == n && units.back() == 0, "native-text-read");
                for (size_t j = 0; j < draw.bytes.size(); ++j) Need(units[j] == static_cast<unsigned char>(draw.bytes[j]), "native-text-binding");
                auto font = FPDFTextObj_GetFont(object); Need(font != nullptr, "native-font");
                auto length = FPDFFont_GetBaseFontName(font, nullptr, 0); Need(length > 1 && length <= 128, "native-font-name");
                std::vector<char> name(length);
                Need(FPDFFont_GetBaseFontName(font, name.data(), length) == length && name.back() == 0 &&
                     "/" + std::string(name.data()) == Name(draw.resource, "/BaseFont"), "native-font-binding");
            } else {
                auto bytes = StreamBytes(draw.resource, true);
                auto n = FPDFImageObj_GetImageDataDecoded(object, nullptr, 0);
                Need(n == bytes.size() && n <= MiB, "native-image-extent");
                std::vector<unsigned char> pixels(n);
                Need(FPDFImageObj_GetImageDataDecoded(object, pixels.data(), n) == n &&
                     std::equal(pixels.begin(), pixels.end(), reinterpret_cast<unsigned char const *>(bytes.data())), "native-image-binding");
            }
        }
    }
}
bool SameOccurrence(Draw const& a, Draw const& b) {
    return a.text == b.text && a.matrix == b.matrix && (!a.text || (a.size == b.size && a.bytes == b.bytes));
}
std::string FreshName(H entries, bool text) {
    auto prefix = text ? "/T016Font" : "/T016Image";
    for (unsigned i = 1; i <= 64; ++i) {
        auto name = prefix + std::to_string(i); if (!entries.hasKey(name)) return name;
    }
    throw Refusal{2, "fresh-name-limit"};
}
} // namespace

struct LDUPdfContentResourceConservation::Impl {
    NSData *__strong original;
    NSData *__strong working = nil;
    QPDF source;
    std::vector<H> sourcePages, sourceResources;
    std::vector<Content> sourceContents;
    std::string selectedContents;
    size_t selected = 0;
    bool imageEdit = false, consumed = false, nativeVerified = false;
    Impl(NSData *data, NSString *mode) : original([data copy]) {
        Need(data.length > 0 && data.length <= InputLimit, "input-limit", 2);
        Need([mode isEqualToString:@"editText"] || [mode isEqualToString:@"editImage"] ||
             [mode isEqualToString:@"editLoseUntouchedImage"] || [mode isEqualToString:@"editStaleHandle"], "edit-mode");
        imageEdit = [mode isEqualToString:@"editImage"];
        Read(source, original); sourcePages = Pages(source);
        sourceContents.reserve(2); sourceResources.reserve(2);
        for (H page : sourcePages) {
            H resources = Resources(page, false); sourceResources.push_back(resources);
            auto bytes = SourceContents(page);
            sourceContents.emplace_back(resources); Parse(sourceContents.back(), bytes);
            if (sourceContents.size() == 1 && page.getKey("/Contents").isArray()) selectedContents = std::move(bytes);
        }
        auto const& draws = sourceContents[0].draws;
        auto it = std::find_if(draws.begin(), draws.end(), [&](Draw const& d) { return d.text != imageEdit; });
        Need(it != draws.end(), "selected-occurrence"); selected = static_cast<size_t>(it - draws.begin());
        if (!imageEdit) Need(it->size == 18 && Name(it->resource, "/BaseFont") == "/Helvetica", "selected-text-domain");
        Need(!source.anyWarnings(), "source-warning");
    }
    NSData *WorkingInput() {
        Need(!consumed && !nativeVerified, "working-input-order", 4);
        if (working) return working;
        if (!sourcePages[0].getKey("/Contents").isArray()) { working = original; return working; }
        // Reparse ORIGINAL bytes into a separate graph. Only selected page 0's
        // Contents key changes; resources, aliases, Info, page 1 and every other
        // key/object remain in that graph. Never mutate source or use Write().
        QPDF work; Read(work, original); auto pages = Pages(work);
        Need(!pages[0].isSameObjectAs(pages[1]), "ambiguous-page-identity");
        pages[0].replaceKey("/Contents", work.newStream(selectedContents));
        Need(!source.anyWarnings() && !work.anyWarnings(), "working-warning");
        BoundedBytes out(InputLimit, "working-input-limit");
        QPDFWriter writer(work); writer.setOutputPipeline(&out);
        writer.setObjectStreamMode(qpdf_o_disable); writer.setStreamDataMode(qpdf_s_preserve);
        writer.setContentNormalization(false); writer.setPreserveUnreferencedObjects(true);
        writer.write();
        Need(!out.bytes.empty() && !work.anyWarnings() && !source.anyWarnings(), "working-warning");
        working = [NSData dataWithBytes:out.bytes.data() length:out.bytes.size()];
        Need(working != nil, "working-allocation", 2);
        return working;
    }
    void VerifyWorkingNative(FPDF_DOCUMENT document) {
        Need(working != nil && !consumed && !nativeVerified, "native-binding-order", 4);
        // The manifest and resource handles are still the ORIGINAL graph, never
        // a re-inventoried working graph. This proves what the sole live load
        // actually interpreted before permitting either real edit/generation.
        VerifyNative(document, sourceContents);
        Need(!source.anyWarnings(), "source-warning");
        nativeVerified = true;
    }
    NSData *Finish(NSData *data) {
        Need(!consumed, "manifest-reuse", 4); consumed = true;
        Need(data.length > 0 && data.length <= OutputLimit && data.length <= InputLimit, "candidate-limit", 2);
        QPDF generated; Read(generated, data); auto pages = Pages(generated);
        std::vector<H> resources; std::vector<Content> contents;
        resources.reserve(2); contents.reserve(2);
        for (H page : pages) {
            H r = Resources(page, true); resources.push_back(r);
            contents.emplace_back(r); Parse(contents.back(), Contents(page));
        }
        // Source object IDs are operation-local identity keys WITHIN source.
        // Generated handles are WITHIN generated. No cross-document ID equality.
        std::map<QPDFObjGen, H> mapped;
        std::map<QPDFObjGen, QPDFObjGen> reverse;
        auto bind = [&](H old, H actual) {
            Need(old.isIndirect() && actual.isIndirect(), "resource-identity");
            auto found = mapped.find(old.getObjGen());
            Need(found == mapped.end() || found->second.isSameObjectAs(actual), "split-source-resource");
            auto other = reverse.find(actual.getObjGen());
            Need(other == reverse.end() || other->second == old.getObjGen(), "merged-source-resource");
            mapped[old.getObjGen()] = actual; reverse[actual.getObjGen()] = old.getObjGen();
        };
        std::array<std::vector<size_t>, 2> correspondence;
        size_t edited = 0;
        for (size_t p = 0; p < 2; ++p) {
            auto const& old = sourceContents[p].draws; auto const& actual = contents[p].draws;
            Need(actual.size() == old.size(), "generated-draw-count");
            std::set<size_t> used;
            correspondence[p].resize(old.size(), actual.size());
            for (size_t i = 0; i < old.size(); ++i) {
                if (p == 0 && i == selected) continue;
                std::vector<size_t> matches;
                for (size_t j = 0; j < actual.size(); ++j) if (SameOccurrence(old[i], actual[j])) matches.push_back(j);
                Need(matches.size() == 1 && used.insert(matches[0]).second, "generated-occurrence-provenance");
                size_t j = matches[0]; correspondence[p][i] = j;
                // Carry the actual generated resource, including corrupted bytes.
                // NEVER choose a pristine resource by hash/pixels/BaseFont.
                bind(old[i].resource, actual[j].resource);
            }
            if (p == 0) {
                Need(used.size() + 1 == actual.size(), "selected-generated-occurrence");
                for (size_t j = 0; j < actual.size(); ++j) if (!used.count(j)) edited = j;
                auto const& replacement = actual[edited]; auto const& removed = old[selected];
                Need(replacement.text == removed.text && replacement.matrix == removed.matrix, "selected-generated-geometry");
                if (imageEdit) {
                    Need(replacement.resource.getDict().getKey("/Width").getIntValue() == 2 &&
                         replacement.resource.getDict().getKey("/Height").getIntValue() == 2 &&
                         !reverse.count(replacement.resource.getObjGen()), "selected-image-isolation");
                } else Need(replacement.size == 18 && replacement.bytes == "NEW_T016" &&
                            Name(replacement.resource, "/BaseFont") == "/Helvetica", "selected-generated-text");
                correspondence[p][selected] = edited;
            } else Need(used.size() == actual.size(), "untouched-occurrences");
            // Named, inactive resources on an unregenerated stream retain their
            // actual candidate graph too. A regenerated stream has no reliable
            // name continuity: unexplained inactive generated entries refuse.
            bool sameContent = Contents(sourcePages[p]) == Contents(pages[p]);
            for (auto const& category : {"/Font", "/XObject"}) {
                H before = sourceResources[p].getKey(category), after = resources[p].getKey(category);
                std::set<std::string> activeNames;
                for (auto const& draw : actual) if (draw.text == (std::string(category) == "/Font")) activeNames.insert(draw.name);
                for (auto const& name : after.getKeys()) if (!activeNames.count(name)) {
                    Need(sameContent && before.hasKey(name), "unproven-inactive-resource");
                    bind(before.getKey(name), after.getKey(name));
                }
                if (sameContent) for (auto const& name : before.getKeys()) {
                    // Absence is a conservation case; a present changed payload
                    // must remain visible under the original name.
                    if (after.hasKey(name)) bind(before.getKey(name), after.getKey(name));
                }
            }
        }
        // Copy on write for EACH page dictionary. Whole admitted graphs are
        // imported by public copyForeignObject, whose cache preserves aliases.
        for (size_t p = 0; p < 2; ++p) {
            H conserved = H::newDictionary();
            for (auto const& category : {"/Font", "/XObject"}) {
                H entries = H::newDictionary(), before = sourceResources[p].getKey(category);
                for (auto const& name : before.getKeys()) {
                    H old = before.getKey(name); auto found = mapped.find(old.getObjGen());
                    H value = found == mapped.end() ? generated.copyForeignObject(old) : found->second;
                    entries.replaceKey(name, value);
                }
                conserved.replaceKey(category, entries);
            }
            for (size_t i = 0; i < sourceContents[p].draws.size(); ++i) {
                auto const& old = sourceContents[p].draws[i]; auto const& actual = contents[p].draws[correspondence[p][i]];
                std::string name = old.name;
                if (p == 0 && i == selected) {
                    H entries = conserved.getKey(actual.text ? "/Font" : "/XObject");
                    name = FreshName(entries, actual.text); entries.replaceKey(name, actual.resource);
                }
                contents[p].tokens[actual.operand] = H::newName(name);
            }
            pages[p].replaceKey("/Resources", conserved);
            pages[p].replaceKey("/Contents", generated.newStream(contents[p].Write()));
        }
        Need(!source.anyWarnings() && !generated.anyWarnings(), "candidate-warning");
        BoundedBytes out(OutputLimit);
        QPDFWriter writer(generated); writer.setOutputPipeline(&out);
        writer.setObjectStreamMode(qpdf_o_disable); writer.setStreamDataMode(qpdf_s_preserve);
        writer.write(); Need(!out.bytes.empty() && !generated.anyWarnings(), "output-warning");
        return [NSData dataWithBytes:out.bytes.data() length:out.bytes.size()];
    }
};

LDUPdfContentResourceConservation::LDUPdfContentResourceConservation(std::unique_ptr<Impl> p) : impl(std::move(p)) {}
LDUPdfContentResourceConservation::~LDUPdfContentResourceConservation() = default;
std::unique_ptr<LDUPdfContentResourceConservation> LDUPdfContentResourceConservation::prepareSource(
    NSData *source, NSString *mode, NSInteger& code) {
    code = 0;
    @try { try {
        // Check BEFORE the retained copy or parser allocation.
        Need(source.length > 0 && source.length <= InputLimit, "input-limit", 2);
        auto state = std::make_unique<Impl>(source, mode);
        return std::unique_ptr<LDUPdfContentResourceConservation>(new LDUPdfContentResourceConservation(std::move(state)));
    } catch (Refusal const& e) {
        // Only source-defined gate labels; never log PDF values or exceptions.
        NSLog(@"t016-conservation-prepare/%s", e.gate);
        code = e.code;
    }
      catch (std::bad_alloc const&) { code = 2; }
      catch (...) { code = 5; }
    } @catch (NSException *exception) { code = 5; }
    return nullptr;
}
NSData *LDUPdfContentResourceConservation::workingInput(NSInteger& code) {
    code = 0;
    @try { try { Need(impl != nullptr, "manifest-missing", 4); return impl->WorkingInput(); }
      catch (Refusal const& e) { NSLog(@"t016-conservation-working/%s", e.gate); code = e.code; }
      catch (std::bad_alloc const&) { code = 2; }
      catch (...) { code = 5; }
    } @catch (NSException *exception) { code = 5; }
    return nil;
}
bool LDUPdfContentResourceConservation::verifyNative(FPDF_DOCUMENT document, NSInteger& code) {
    code = 0;
    @try { try { Need(impl != nullptr, "manifest-missing", 4); impl->VerifyWorkingNative(document); return true; }
      catch (Refusal const& e) { NSLog(@"t016-conservation-native/%s", e.gate); code = e.code; }
      catch (std::bad_alloc const&) { code = 2; }
      catch (...) { code = 5; }
    } @catch (NSException *exception) { code = 5; }
    return false;
}
NSData *LDUPdfContentResourceConservation::finish(NSData *generated, NSInteger& code) {
    code = 0;
    @try { try {
        Need(impl != nullptr && impl->nativeVerified, "native-binding-required", 4);
        return impl->Finish(generated);
    }
      catch (Refusal const& e) {
          NSLog(@"t016-conservation-finish/%s", e.gate);
          code = e.code;
      }
      catch (std::bad_alloc const&) { code = 2; }
      catch (...) { code = 5; }
    } @catch (NSException *exception) { code = 5; }
    return nil;
}
#endif
