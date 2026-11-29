#import "SelectedAppearanceStructural.h"
#import <CommonCrypto/CommonDigest.h>
#include <CoreGraphics/CoreGraphics.h>
// Public headers ONLY. Parent must qualify/link the candidate SDK before use.
#include <qpdf/QPDF.hh>
#include <qpdf/QPDFWriter.hh>
#include <qpdf/QPDFObjectHandle.hh>
#include <qpdf/QPDFAnnotationObjectHelper.hh>
#include <qpdf/QPDFPageObjectHelper.hh>
#include <qpdf/QPDFPageDocumentHelper.hh>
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
#include <vector>

namespace {
using H = QPDFObjectHandle;
constexpr size_t MiB = 1024u * 1024u;
constexpr size_t InputLimit = 16 * MiB, OutputLimit = 32 * MiB;
struct Refusal { NSInteger code; const char *gate; };
void Need(bool ok, const char *gate, NSInteger code = 5) {
    if (!ok) throw Refusal{code, gate};
}

// Observe encryption BEFORE entering qpdf's crypto provider. Some protected
// inputs can fail in that provider with a non-QPDFExc exception; that exception
// alone proves neither encryption nor permission denial. This public read-only
// probe requires a real parsed document and a positive IsEncrypted result.
// Nil/unrecognized documents continue to the unchanged strict parser below.
// No unlock, password, decryption/export, rendering or filesystem operation.
void RefuseKnownEncryptedSource(NSData *data) {
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
    Need(provider != nullptr, "encryption-observation-limit", 2);
    CGPDFDocumentRef document = CGPDFDocumentCreateWithProvider(provider);
    CGDataProviderRelease(provider);
    if (!document) return;
    const bool encrypted = CGPDFDocumentIsEncrypted(document);
    CGPDFDocumentRelease(document);
    Need(!encrypted, "protected-source", 8);
}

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
std::string StreamBytes(H stream, bool decoded = false, size_t cap = 8 * MiB,
                        const char *gate = "memory-limit") {
    BoundedBytes sink(decoded ? cap : InputLimit, gate);
    bool attempted = false;
    Need(stream.pipeStreamData(&sink, &attempted, 0,
        decoded ? qpdf_dl_generalized : qpdf_dl_none, false, false), "stream-data");
    if (decoded) Need(stream.getDict().getKey("/Filter").isNull() || attempted, "unsupported-appearance-filter");
    return std::move(sink.bytes);
}
// Only a fully bounded, unfiltered buffer reaches qpdf's concatenating parser
// and token filter. The scratch document never changes the source object graph.
void ParseBoundedContents(std::string const& bytes, H::ParserCallbacks *parser,
                          H::TokenFilter *filter = nullptr) {
    Need(bytes.size() <= 8 * MiB, "content-limit", 2);
    QPDF scratch; scratch.setSuppressWarnings(true); scratch.setAttemptRecovery(false);
    H contents = scratch.newStream(bytes);
    if (filter) contents.filterAsContents(filter);
    contents.parseAsContents(parser);
    Need(!scratch.anyWarnings(), "source-warning");
}
std::vector<H> Array(H a, size_t cap = 1000) {
    Need(a.isArray(), "array-type");
    Need(a.getArrayNItems() >= 0 && static_cast<size_t>(a.getArrayNItems()) <= cap, "array-limit", 2);
    return a.getArrayAsVector();
}
std::string Name(H d, char const *k) {
    H h = d.getKey(k); return h.isName() ? h.getName() : "";
}
std::string Text(H d, char const *k) {
    H h = d.getKey(k); return h.isString() ? h.getUTF8Value() : "";
}
void Absent(H d, std::initializer_list<char const *> keys, const char *gate, NSInteger code = 5) {
    for (auto k : keys) Need(!d.hasKey(k), gate, code);
}
std::vector<double> Numbers(H a, size_t n) {
    auto values = Array(a, n); Need(values.size() == n, "geometry-count");
    std::vector<double> result;
    for (auto h : values) {
        Need(h.isNumber(), "geometry-number"); double v = h.getNumericValue();
        Need(std::isfinite(v) && std::abs(v) <= 100000, "geometry-range"); result.push_back(v);
    }
    return result;
}
std::vector<double> Rect(H h) {
    auto r = Numbers(h, 4); Need(r[2] > r[0] && r[3] > r[1], "geometry-empty"); return r;
}
bool Intersects(std::vector<double> const& a, std::vector<double> const& b) {
    return a[0] < b[2] && b[0] < a[2] && a[1] < b[3] && b[1] < a[3];
}

// Read every xref entry without getAllObjects(), whose documented implicit
// fixDanglingReferences() could silently replace an invalid reference with null.
// Resolving all objects and checking warnings precedes creating ANY output.
void ValidateSource(QPDF& pdf, bool typed) {
    Need(!pdf.isEncrypted(), "protected-source", 8);
    auto xref = pdf.getXRefTable(); Need(xref.size() <= 16384, "object-limit", 2);
    size_t budget = 64 * MiB, nodes = 0;
    std::set<QPDFObjGen> seen;
    std::function<void(H, unsigned)> visit = [&](H h, unsigned depth) {
        Need(!pdf.anyWarnings(), "source-warning");
        Need(++nodes <= 200000 && depth <= 64, "graph-limit", 2);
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
            auto raw = StreamBytes(h);
            Need(raw.size() == static_cast<size_t>(length.getIntValue()), "stream-length-mismatch");
            Need(raw.size() <= budget, "stream-budget", 2); budget -= raw.size();
            visit(d, depth + 1);
        } else if (h.isDictionary()) {
            // URI links on surviving annotations remain inert and are preserved.
            Absent(h, {"/AA", "/OpenAction", "/JS", "/XFA"}, "active-content");
            Absent(h, {"/Perms"}, "signature-policy", 8);
            if (typed) {
                Need((!h.hasKey("/ByteRange") || Name(h, "/Type") == "/Sig") &&
                     Name(h, "/TransformMethod") != "/DocMDP", "signature-policy", 8);
            } else {
                Absent(h, {"/ByteRange"}, "signature-policy", 8);
                Need(Name(h, "/FT") != "/Sig" && Name(h, "/Type") != "/Sig", "signature-policy", 8);
            }
            auto action = Name(h, "/S");
            Need(action != "/JavaScript" && action != "/Launch" && action != "/SubmitForm" &&
                 action != "/ImportData" && action != "/GoToR", "active-content");
            for (auto const& k : h.getKeys()) {
                H value = h.getKey(k);
                if (k == "/FontFile2")
                    Need(value.isStream() && StreamBytes(value, true).size() <= 4 * MiB, "font-program-limit", 2);
                visit(value, depth + 1);
            }
        } else if (h.isArray()) {
            for (auto c : Array(h, 16384)) visit(c, depth + 1);
        } else {
            Need(!h.isReserved() && !h.isOperator() && !h.isInlineImage(), "invalid-object");
        }
    };
    visit(pdf.getTrailer(), 0);
    for (auto const& entry : xref) {
        // Free entries have no object; do not resolve them as live null objects.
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
    size_t remaining = 8 * MiB;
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
    Need(xref.size() <= 16384, "object-limit", 2);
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
            Need(++tokens <= 200000, "content-token-limit", 2);
            return lexer.readToken(input, "selected-memory", false, InputLimit);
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
void Read(QPDF& pdf, NSData *data, bool typed = false) {
    auto logger = QPDFLogger::create();
    logger->setInfo(logger->discard()); logger->setWarn(logger->discard()); logger->setError(logger->discard());
    pdf.setLogger(logger);
    pdf.setSuppressWarnings(true); pdf.setAttemptRecovery(false); pdf.setMaxWarnings(1);
    pdf.processMemoryFile("selected-memory", static_cast<char const *>(data.bytes), data.length);
    ValidateDeclaredStreamEnds(pdf, data);
    ValidateSource(pdf, typed);
}

class QPDF_DLL_CLASS BalancedContent final : public H::ParserCallbacks {
    int saves = 0;
    bool text = false;
    size_t tokens = 0;
  public:
    using H::ParserCallbacks::handleObject;
    void contentSize(size_t n) override { Need(n <= 8 * MiB, "content-limit", 2); }
    void handleObject(H h) override {
        Need(++tokens <= 200000, "content-token-limit", 2);
        if (!h.isOperator()) return;
        auto op = h.getOperatorValue();
        if (op == "q") { Need(!text && ++saves <= 64, "content-save"); }
        else if (op == "Q") { Need(!text && saves > 0, "content-restore"); --saves; }
        else if (op == "BT") { Need(!text, "content-text"); text = true; }
        else if (op == "ET") { Need(text, "content-text"); text = false; }
    }
    void handleEOF() override { Need(saves == 0 && !text, "unbalanced-content"); }
};

void ValidateAppearanceGraph(H root) {
    std::set<QPDFObjGen> active, done;
    size_t nodes = 0, budget = 32 * MiB;
    std::function<void(H,unsigned)> visit = [&](H h, unsigned depth) {
        Need(++nodes <= 16384 && depth <= 32, "appearance-graph-limit", 2);
        bool indirect = h.isIndirect(); auto id = h.getObjGen();
        if (indirect) {
            Need(!active.count(id), "appearance-cycle"); if (done.count(id)) return;
            active.insert(id);
        }
        if (h.isStream()) {
            auto decoded = StreamBytes(h, true);
            Need(decoded.size() <= budget, "appearance-decode-limit", 2); budget -= decoded.size();
            visit(h.getDict(), depth + 1);
        } else if (h.isDictionary()) {
            Need(Name(h, "/Type") != "/Page" && Name(h, "/Type") != "/Pages" &&
                 Name(h, "/Type") != "/Annot" && !h.hasKey("/FT"), "appearance-foreign-graph");
            for (auto const& k : h.getKeys()) visit(h.getKey(k), depth + 1);
        } else if (h.isArray()) for (auto item : Array(h, 16384)) visit(item, depth + 1);
        if (indirect) { active.erase(id); done.insert(id); }
    };
    visit(root, 0);
}

// Exact structural serialization check local to this new adapter. This does not
// change/replace the generic inventory/comparator or prove independent fidelity.
// All dictionary keys, string bytes, raw streams and graph sharing must survive;
// no Length1/tail/font/resource normalization is performed here.
struct ExactGraph {
    std::map<QPDFObjGen, QPDFObjGen> forward, reverse;
    size_t nodes = 0;
    void equal(H a, H b, unsigned depth = 0) {
        Need(++nodes <= 200000 && depth <= 64, "readback-limit", 2);
        if (a.isIndirect() && b.isIndirect()) {
            auto ai = a.getObjGen(), bi = b.getObjGen();
            auto found = forward.find(ai);
            if (found != forward.end()) { Need(found->second == bi, "readback-alias", 4); return; }
            Need(reverse.count(bi) == 0, "readback-alias", 4);
            forward[ai] = bi; reverse[bi] = ai;
        }
        if (a.getTypeCode() != b.getTypeCode())
            NSLog(@"T017_STRUCTURAL_TYPES before=%d after=%d depth=%u", (int)a.getTypeCode(), (int)b.getTypeCode(), depth);
        Need(a.getTypeCode() == b.getTypeCode(), "readback-type", 4);
        if (a.isStream()) {
            Need(StreamBytes(a) == StreamBytes(b), "readback-stream", 4);
            equal(a.getDict(), b.getDict(), depth + 1);
        } else if (a.isDictionary()) {
            Need(a.getKeys() == b.getKeys(), "readback-properties", 4);
            for (auto const& k : a.getKeys()) equal(a.getKey(k), b.getKey(k), depth + 1);
        } else if (a.isArray()) {
            auto av = Array(a, 16384), bv = Array(b, 16384);
            Need(av.size() == bv.size(), "readback-array", 4);
            for (size_t i = 0; i < av.size(); ++i) equal(av[i], bv[i], depth + 1);
        } else Need(a.unparseBinary() == b.unparseBinary(), "readback-value", 4);
    }
};
NSData *Write(QPDF& pdf, bool typed = false) {
    Need(!pdf.anyWarnings(), "prewrite-warning");
    BoundedBytes sink(OutputLimit);
    {
        QPDFWriter writer(pdf);
        writer.setOutputPipeline(&sink);
        writer.setStreamDataMode(qpdf_s_preserve);
        writer.setContentNormalization(false);
        writer.setPreserveUnreferencedObjects(true);
        writer.write();
    }
    Need(!sink.bytes.empty() && !pdf.anyWarnings(), "write-warning", 4);
    NSData *data = [NSData dataWithBytes:sink.bytes.data() length:sink.bytes.size()];
    QPDF checked; Read(checked, data, typed);
    ExactGraph check; check.equal(pdf.getRoot(), checked.getRoot());
    check.equal(pdf.getTrailer().getKey("/Info"), checked.getTrailer().getKey("/Info"));
    Need(!pdf.anyWarnings() && !checked.anyWarnings(), "readback-warning", 4);
    return data;
}

// Freshness uses a deliberately small language and a measured CoreGraphics
// rule, NOT a promise about continuous ink or every PDF viewer. The actual AP
// is never regenerated. See HANDOFF-MEASURED-VISIBILITY.md for calibration.
H Inherited(H field, char const *key) {
    for (unsigned depth = 0; depth <= 32; ++depth) {
        if (field.hasKey(key)) return field.getKey(key);
        field = field.getKey("/Parent");
        if (field.isNull()) return H::newNull();
        Need(field.isDictionary(), "stale-appearance");
    }
    throw Refusal{5, "stale-appearance"};
}
bool PlainASCII(std::string const& text) {
    return text.size() <= 65536 && std::all_of(text.begin(), text.end(), [](unsigned char c) {
        // StandardEncoding's quote glyphs do not mean ASCII apostrophe/grave.
        return c >= 32 && c <= 126 && c != '\'' && c != '`';
    });
}
class QPDF_DLL_CLASS LiteralAppearanceStrings final : public H::TokenFilter {
    size_t tokens = 0;
  public:
    void handleToken(QPDFTokenizer::Token const& token) override {
        Need(++tokens <= 200000, "content-token-limit", 2);
        if (token.getType() != QPDFTokenizer::tt_string) return;
        auto const& raw = token.getRawValue();
        auto const& value = token.getValue();
        Need(PlainASCII(value) && raw == "(" + value + ")" &&
             value.find_first_of("\\()") == std::string::npos, "stale-appearance");
    }
};
class QPDF_DLL_CLASS StoredAppearanceText final : public H::ParserCallbacks {
    H resources;
    std::vector<H> args;
    size_t tokens = 0;
    struct State {
        std::vector<double> clip;
        std::array<double, 3> colour = {0, 0, 0};
        bool hasClip = false;
    } state;
    std::vector<State> stack;
    std::vector<double> bbox, rectangle;
    std::string rectangleSyntax, clipOperator;
    struct Clip { size_t beforeCommand; std::string syntax; };
    std::vector<Clip> clips;
    bool lastWasColour = false, rectangleFollowsColour = false;
    int path = 0; // 0: none; 1: exactly one re; 2: W/W* awaiting n
    bool inText = false, font = false, shown = false;
    double x = 0, y = 0, sx = 1, sy = 1, fontSize = 0;
    CGFontRef metricFont = nullptr;
    struct Command { std::string syntax, value; bool text; };
    std::vector<Command> commands;
    struct Background {
        std::array<double, 3> colour;
        std::string colourSyntax, rectangleSyntax;
        size_t commandIndex;
    } background{};
    unsigned textObjects = 0;
    void count(size_t n) { Need(args.size() == n, "stale-appearance"); }
    std::string syntaxFor(std::string const& op) {
        std::string syntax;
        for (auto a : args) syntax += a.unparseBinary() + " ";
        return syntax + op + "\n";
    }
    void numbers(size_t n) {
        count(n);
        for (auto h : args) Need(h.isNumber() && std::isfinite(h.getNumericValue()) &&
                                std::abs(h.getNumericValue()) <= 100000, "stale-appearance");
    }
    void selectFont() {
        count(2);
        Need(args[0].isName() && args[1].isNumber() &&
             std::isfinite(args[1].getNumericValue()) && args[1].getNumericValue() > 0 &&
             args[1].getNumericValue() <= 1000, "stale-appearance");
        H fonts = resources.getKey("/Font"); Need(fonts.isDictionary(), "stale-appearance");
        H f = fonts.getKey(args[0].getName()); Need(f.isDictionary(), "stale-appearance");
        // Exact declared renderer-specific subset of Standard-14: Helvetica,
        // absent Encoding (StandardEncoding) or WinAnsi, shared ASCII only.
        // No aliases, fallback font names, embedded/custom metrics or CoreText.
        Need(Name(f, "/Type") == "/Font" && Name(f, "/Subtype") == "/Type1" &&
             Name(f, "/BaseFont") == "/Helvetica", "stale-appearance");
        Absent(f, {"/ToUnicode", "/FontDescriptor", "/Widths", "/FirstChar", "/LastChar",
                   "/FontMatrix", "/CharProcs", "/DescendantFonts"}, "stale-appearance");
        H encoding = f.getKey("/Encoding");
        Need(encoding.isNull() || (encoding.isName() && encoding.getName() == "/WinAnsiEncoding"), "stale-appearance");
        if (!metricFont) {
            metricFont = CGFontCreateWithFontName(CFSTR("Helvetica"));
            Need(metricFont != nullptr, "stale-appearance");
            CFStringRef name = CGFontCopyPostScriptName(metricFont);
            bool exact = name && CFEqual(name, CFSTR("Helvetica"));
            if (name) CFRelease(name);
            Need(exact && CGFontGetUnitsPerEm(metricFont) > 0, "stale-appearance");
        }
        fontSize = args[1].getNumericValue(); font = true;
    }
    static std::string glyphName(unsigned char c) {
        if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z')) return std::string(1, c);
        static const char *digits[] = {"zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"};
        if (c >= '0' && c <= '9') return digits[c - '0'];
        static const std::map<unsigned char, const char *> names = {
            {' ', "space"}, {'!', "exclam"}, {'\"', "quotedbl"}, {'#', "numbersign"}, {'$', "dollar"},
            {'%', "percent"}, {'&', "ampersand"}, {'*', "asterisk"}, {'+', "plus"}, {',', "comma"},
            {'-', "hyphen"}, {'.', "period"}, {'/', "slash"}, {':', "colon"}, {';', "semicolon"},
            {'<', "less"}, {'=', "equal"}, {'>', "greater"}, {'?', "question"}, {'@', "at"},
            {'[', "bracketleft"}, {']', "bracketright"}, {'^', "asciicircum"}, {'_', "underscore"},
            {'{', "braceleft"}, {'|', "bar"}, {'}', "braceright"}, {'~', "asciitilde"}};
        auto found = names.find(c); Need(found != names.end(), "stale-appearance"); return found->second;
    }
    void enclose(CGRect r) {
        Need(!CGRectIsNull(r) && !CGRectIsInfinite(r) && std::isfinite(r.origin.x) &&
             std::isfinite(r.origin.y) && std::isfinite(r.size.width) && std::isfinite(r.size.height), "stale-appearance");
        domain[0] = std::min(domain[0], static_cast<double>(CGRectGetMinX(r)));
        domain[1] = std::min(domain[1], static_cast<double>(CGRectGetMinY(r)));
        domain[2] = std::max(domain[2], static_cast<double>(CGRectGetMaxX(r)));
        domain[3] = std::max(domain[3], static_cast<double>(CGRectGetMaxY(r)));
    }
    void measure(std::string const& value) {
        const double unit = fontSize / CGFontGetUnitsPerEm(metricFont);
        CGRect face = CGFontGetFontBBox(metricFont);
        Need(face.size.width > 0 && face.size.height > 0, "stale-appearance");
        for (unsigned char c : value) {
            auto name = glyphName(c);
            CGGlyph glyph = CGFontGetGlyphWithGlyphName(metricFont,
                (__bridge CFStringRef)[NSString stringWithUTF8String:name.c_str()]);
            CFStringRef resolved = glyph ? CGFontCopyGlyphNameForGlyph(metricFont, glyph) : nullptr;
            bool exact = resolved && CFEqual(resolved,
                (__bridge CFStringRef)[NSString stringWithUTF8String:name.c_str()]);
            if (resolved) CFRelease(resolved);
            int advance = 0; CGRect ink;
            Need(exact && CGFontGetGlyphAdvances(metricFont, &glyph, 1, &advance) && advance > 0 &&
                 CGFontGetGlyphBBoxes(metricFont, &glyph, 1, &ink), "stale-appearance");
            auto transform = CGAffineTransformMake(unit * sx, 0, 0, unit * sy, x, y);
            // Include the entire font enclosure at EVERY origin, not only ink
            // seen at a canvas edge. Spaces and the final advance count too.
            enclose(CGRectApplyAffineTransform(face, transform));
            if (c != ' ') {
                CGRect placed = CGRectApplyAffineTransform(ink, transform);
                enclose(placed); glyphInk.push_back(placed);
                glyphClips.push_back(CGRectMake(state.clip[0], state.clip[1],
                    state.clip[2]-state.clip[0], state.clip[3]-state.clip[1]));
                glyphsFit &= placed.size.width > 0 && placed.size.height > 0 &&
                    CGRectGetMinX(placed) >= state.clip[0] && CGRectGetMinY(placed) >= state.clip[1] &&
                    CGRectGetMaxX(placed) <= state.clip[2] && CGRectGetMaxY(placed) <= state.clip[3];
            }
            x += advance * unit * sx;
            enclose(CGRectMake(x, y, 0, 0));
        }
    }
  public:
    std::string painted;
    std::vector<double> domain;
    std::vector<CGRect> glyphInk;
    std::vector<CGRect> glyphClips;
    bool glyphsFit = true;
    explicit StoredAppearanceText(H resources, std::vector<double> bounds)
        : resources(resources), state{bounds}, bbox(bounds), domain(bounds) {
        // Device defaults may otherwise be rebound to an arbitrary colour space.
        Need(!resources.hasKey("/ColorSpace"), "stale-appearance");
    }
    ~StoredAppearanceText() override { if (metricFont) CGFontRelease(metricFont); }
    bool hasBackground() const { return !background.colourSyntax.empty(); }
    std::string backgroundOnlySyntax() const { return background.colourSyntax + background.rectangleSyntax + "f\n"; }
    enum class Replay { unclipped, clipped, glyphOnly };
    // Full unclipped value, or ONE isolated glyph with all other advances
    // preserved by invisible control-only Tj. Real input never admits Tr != 0.
    std::string control(int selectedGlyph = -1, Replay replay = Replay::unclipped) const {
        std::string result; int offset = 0; size_t nextClip = 0;
        for (size_t index = 0; index < commands.size(); ++index) {
            if (replay == Replay::glyphOnly && hasBackground() && index == background.commandIndex) continue;
            while (replay == Replay::clipped && nextClip < clips.size() && clips[nextClip].beforeCommand == index)
                result += clips[nextClip++].syntax;
            auto const& command = commands[index];
            if (!command.text) { result += command.syntax; continue; }
            if (selectedGlyph < 0) result += "(" + command.value + ") Tj\n";
            else for (unsigned char c : command.value) {
                result += (offset == selectedGlyph ? "0 Tr\n(" : "3 Tr\n(");
                result += c; result += ") Tj\n"; ++offset;
            }
            if (selectedGlyph >= 0) result += "0 Tr\n";
        }
        Need(result.size() <= 65536, "stale-appearance"); return result;
    }
    bool nonemptyShown = false;
    using H::ParserCallbacks::handleObject;
    void contentSize(size_t n) override { Need(n <= 8 * MiB, "content-limit", 2); }
    void handleObject(H h) override {
        Need(++tokens <= 200000, "content-token-limit", 2);
        if (!h.isOperator()) { Need(args.size() < 16, "stale-appearance"); args.push_back(h); return; }
        auto op = h.getOperatorValue();
        Need(path == 0 || (path == 1 && (op == "W" || op == "W*" || op == "f")) ||
             (path == 2 && op == "n"), "stale-appearance");
        if (op == "BT") {
            count(0); Need(!inText && ++textObjects == 1, "stale-appearance"); inText = true; font = false;
            x = y = 0; sx = sy = 1;
        } else if (op == "ET") { count(0); Need(inText, "stale-appearance"); inText = false; }
        else if (op == "Tf") { Need(inText, "stale-appearance"); selectFont(); }
        else if (op == "Tj") {
            count(1); Need(inText && font && args[0].isString(), "stale-appearance");
            auto value = args[0].getStringValue();
            Need(PlainASCII(value) && value.size() <= 256 - painted.size(), "stale-appearance");
            auto backdrop = hasBackground() ? background.colour : std::array<double, 3>{1, 1, 1};
            Need(state.colour != backdrop && x > bbox[0] && x < bbox[2] && y > bbox[1] && y < bbox[3] &&
                 x > state.clip[0] && x < state.clip[2] && y > state.clip[1] && y < state.clip[3], "stale-appearance");
            measure(value);
            painted += value; shown = true; nonemptyShown |= !value.empty();
        } else if (op == "Tr") { numbers(1); Need(inText && args[0].getNumericValue() == 0, "stale-appearance"); }
        else if (op == "Td" || op == "TD" || op == "Tm") {
            Need(inText && !shown, "stale-appearance"); numbers(op == "Tm" ? 6 : 2);
            if (op == "Tm") {
                Need(args[0].getNumericValue() > 0 && args[3].getNumericValue() > 0 &&
                     args[1].getNumericValue() == 0 && args[2].getNumericValue() == 0, "stale-appearance");
                sx = args[0].getNumericValue(); sy = args[3].getNumericValue();
                x = args[4].getNumericValue(); y = args[5].getNumericValue();
            } else { x += sx * args[0].getNumericValue(); y += sy * args[1].getNumericValue(); }
        } else if (op == "q") {
            count(0); Need(!inText && stack.size() < 64, "stale-appearance"); stack.push_back(state);
        } else if (op == "Q") {
            count(0); Need(!inText && !stack.empty(), "stale-appearance"); state = stack.back(); stack.pop_back();
        } else if (op == "g" || op == "rg") {
            numbers(op == "g" ? 1 : 3);
            for (size_t index = 0; index < state.colour.size(); ++index) {
                double component = args[op == "g" ? 0 : index].getNumericValue();
                Need(component >= 0 && component <= 1, "stale-appearance"); state.colour[index] = component;
            }
        } else if (op == "re") {
            Need(!inText && path == 0, "stale-appearance"); numbers(4);
            double left = args[0].getNumericValue(), bottom = args[1].getNumericValue();
            double width = args[2].getNumericValue(), height = args[3].getNumericValue();
            Need(width > 0 && height > 0, "stale-appearance");
            rectangle = {left, bottom, left + width, bottom + height}; path = 1;
            rectangleFollowsColour = lastWasColour;
            if (hasBackground() || rectangleFollowsColour) rectangleSyntax = syntaxFor(op);
        } else if (op == "f") {
            count(0);
            Need(path == 1 && !inText && textObjects == 0 && !hasBackground() && !state.hasClip &&
                 stack.size() <= 1 && rectangleFollowsColour &&
                 rectangle[0] >= bbox[0] && rectangle[1] >= bbox[1] &&
                 rectangle[2] <= bbox[2] && rectangle[3] <= bbox[3] &&
                 rectangle[2] > rectangle[0] && rectangle[3] > rectangle[1], "stale-appearance");
            background = {state.colour, commands.back().syntax, rectangleSyntax, commands.size()};
            commands.push_back({background.rectangleSyntax + "f\n", "", false}); path = 0;
        } else if (op == "W" || op == "W*") {
            count(0); Need(!inText && path == 1, "stale-appearance"); path = 2;
            if (hasBackground()) clipOperator = op;
        } else if (op == "n") {
            count(0); Need(!inText && path == 2, "stale-appearance");
            state.clip = {std::max(state.clip[0], rectangle[0]), std::max(state.clip[1], rectangle[1]),
                          std::min(state.clip[2], rectangle[2]), std::min(state.clip[3], rectangle[3])};
            Need(state.clip[0] < state.clip[2] && state.clip[1] < state.clip[3], "stale-appearance"); path = 0;
            state.hasClip = true;
            if (hasBackground() && textObjects == 0)
                clips.push_back({commands.size(), rectangleSyntax + clipOperator + "\nn\n"});
        } else {
            // No other path painting, cm, other colour operators/spaces, external
            // state, Do/images, text clipping, TJ/quotes or unknown operators.
            throw Refusal{5, "stale-appearance"};
        }
        if (op == "Tj") commands.push_back({"", args[0].getStringValue(), true});
        else if (op != "re" && op != "f" && op != "W" && op != "W*" && op != "n")
            commands.push_back({syntaxFor(op), "", false});
        Need(commands.size() <= 4096 && glyphInk.size() <= 64, "stale-appearance");
        lastWasColour = op == "g" || op == "rg";
        args.clear();
    }
    void handleEOF() override {
        Need(args.empty() && !inText && stack.empty() && path == 0 &&
             (!hasBackground() || textObjects == 1), "stale-appearance");
    }
};

// Fixed measured meaning: 288 PPI = four samples/point = 1/4 pt per pixel.
// Transparent RGBA8, AA on, font smoothing off. Exact entire-buffer equality;
// each nonspace glyph also needs one fully opaque, contrasting isolated sample.
// This is deliberately renderer-specific; native calibration is mandatory.
H MeasuredNumber(double value) {
    Need(std::isfinite(value) && std::abs(value) <= 1e9, "stale-appearance");
    H number = H::newReal(value, 17);
    Need(number.getNumericValue() == value, "stale-appearance"); return number;
}
H MeasuredBox(std::vector<double> const& bounds) {
    std::vector<H> values; for (double n : bounds) values.push_back(MeasuredNumber(n));
    return H::newArray(values);
}
struct MeasuredDocument {
    CGPDFDocumentRef value = nullptr;
    ~MeasuredDocument() { if (value) CGPDFDocumentRelease(value); }
};
// Read the producer's public helper invocation rather than approximating or
// reserializing placement. Refuse an unexpected helper language (including any
// clip that could hide the supposedly unclipped control).
class QPDF_DLL_CLASS MeasuredPlacement final : public H::ParserCallbacks {
    std::vector<H> args;
    size_t step = 0;
  public:
    std::vector<double> matrix;
    using H::ParserCallbacks::handleObject;
    void handleObject(H h) override {
        if (!h.isOperator()) { Need(args.size() < 6, "stale-appearance"); args.push_back(h); return; }
        static const char *ops[] = {"q", "cm", "Do", "Q"};
        Need(step < 4 && h.getOperatorValue() == ops[step], "stale-appearance");
        if (step == 1) {
            Need(args.size() == 6, "stale-appearance");
            for (auto a : args) {
                Need(a.isNumber() && std::isfinite(a.getNumericValue()) &&
                     std::abs(a.getNumericValue()) <= 1e9, "stale-appearance");
                matrix.push_back(a.getNumericValue());
            }
            Need(matrix[0] > 0 && matrix[3] > 0 && matrix[1] == 0 && matrix[2] == 0, "stale-appearance");
        } else if (step == 2) Need(args.size() == 1 && args[0].isName() &&
                                   args[0].getName() == "/MeasuredAP", "stale-appearance");
        else Need(args.empty(), "stale-appearance");
        ++step; args.clear();
    }
    void handleEOF() override { Need(step == 4 && args.empty(), "stale-appearance"); }
};
std::vector<unsigned char> MeasuredRaster(CGPDFDocumentRef document, size_t page,
    size_t width, size_t height, double left, double bottom, CGRect const *clip = nullptr) {
    // Caller checked every dimension, product and operation charge BEFORE
    // writer/CGPDF decode or this allocation. Never downsample or retry larger.
    std::vector<unsigned char> pixels(width * height * 4, 0);
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    Need(space != nullptr, "stale-appearance");
    CGContextRef context = CGBitmapContextCreate(pixels.data(), width, height, 8, width * 4,
        space, static_cast<CGBitmapInfo>(kCGBitmapByteOrder32Big | kCGImageAlphaPremultipliedLast));
    CGColorSpaceRelease(space);
    Need(context != nullptr, "stale-appearance");
    CGContextSetAllowsAntialiasing(context, true); CGContextSetShouldAntialias(context, true);
    CGContextSetShouldSmoothFonts(context, false); CGContextSetAllowsFontSmoothing(context, false);
    CGContextSetAllowsFontSubpixelPositioning(context, true); CGContextSetShouldSubpixelPositionFonts(context, true);
    CGContextSetAllowsFontSubpixelQuantization(context, false); CGContextSetShouldSubpixelQuantizeFonts(context, false);
    CGContextScaleCTM(context, 4, 4); CGContextTranslateCTM(context, -left, -bottom);
    if (clip) CGContextClipToRect(context, *clip);
    CGContextDrawPDFPage(context, CGPDFDocumentGetPage(document, page));
    CGContextRelease(context); return pixels;
}
void ProveMeasuredVisibility(H normal, H widget, StoredAppearanceText const& text, size_t& pixelBudget) {
    bool hasBackground = text.hasBackground();
    if (text.painted.empty() && !hasBackground) return; // Existing empty-value/no-paint case.
    if (!text.painted.empty()) Need(!text.glyphInk.empty(), "stale-appearance");
    H d = normal.getDict();
    auto m = d.hasKey("/Matrix") ? Numbers(d.getKey("/Matrix"), 6) : std::vector<double>{1, 0, 0, 1, 0, 0};
    Need(m[0] > 0 && m[3] > 0 && m[1] == 0 && m[2] == 0, "stale-appearance");
    auto matrix = CGAffineTransformMake(m[0], 0, 0, m[3], m[4], m[5]);
    auto invocation = QPDFAnnotationObjectHelper(widget).getPageContentForAppearance("/MeasuredAP", 0,
        an_print, an_invisible | an_hidden | an_no_view);
    Need(!invocation.empty() && invocation.size() <= 65536, "stale-appearance");
    MeasuredPlacement measured; ParseBoundedContents(invocation, &measured);
    auto const& p = measured.matrix;
    auto placement = CGAffineTransformMake(p[0], p[1], p[2], p[3], p[4], p[5]);
    auto combined = CGAffineTransformConcat(matrix, placement);
    Need(std::isfinite(combined.a) && std::isfinite(combined.d) && combined.a > 0 && combined.d > 0,
         "stale-appearance");
    // One fixed pixel halo for rasterization, derived in AP coordinates. Domain
    // already includes ALL full font/glyph bounds, origins and final advances.
    auto bounds = text.domain;
    bounds[0] -= 0.25 / combined.a; bounds[2] += 0.25 / combined.a;
    bounds[1] -= 0.25 / combined.d; bounds[3] += 0.25 / combined.d;
    auto canvas = CGRectApplyAffineTransform(CGRectMake(bounds[0], bounds[1], bounds[2]-bounds[0], bounds[3]-bounds[1]), combined);
    double l = std::floor(CGRectGetMinX(canvas) * 4), b = std::floor(CGRectGetMinY(canvas) * 4);
    double r = std::ceil(CGRectGetMaxX(canvas) * 4), t = std::ceil(CGRectGetMaxY(canvas) * 4);
    Need(std::isfinite(l) && std::isfinite(b) && std::isfinite(r) && std::isfinite(t) &&
         r > l && t > b && r-l <= 4096 && t-b <= 4096, "stale-appearance");
    size_t width = static_cast<size_t>(r-l), height = static_cast<size_t>(t-b);
    Need(width <= MiB / height, "stale-appearance"); // <= 4 MiB per RGBA raster.
    size_t glyphCount = text.glyphInk.size(), pagesPerGlyph = hasBackground ? 3 : 1;
    bool measureColour = hasBackground && glyphCount != 0;
    size_t pixels = width * height, count = 2 + pagesPerGlyph * glyphCount + measureColour;
    size_t renders = 2 + (hasBackground ? 3 : 2) * glyphCount + measureColour;
    Need(pixels <= pixelBudget / renders, "stale-appearance"); pixelBudget -= pixels * renders;
    Need(text.glyphsFit, "stale-appearance");
    for (auto ink : text.glyphInk) {
        auto device = CGRectApplyAffineTransform(ink, combined);
        Need(device.size.width * 4 >= 1 && device.size.height * 4 >= 1, "stale-appearance");
    }
    // All caps precede foreign graph copying, writing, CGPDF decoding/rendering.
    // Original AP is copied unchanged. Controls vary clipping and paint but use
    // the SAME copied Resources/font objects and ORIGINAL Matrix/placement.
    QPDF proof; proof.emptyPDF();
    H original = proof.copyForeignObject(normal);
    H resources = original.getDict().getKey("/Resources");
    auto addPage = [&](H ap) {
        H xobjects = H::newDictionary(); xobjects.replaceKey("/MeasuredAP", ap);
        H pageResources = H::newDictionary(); pageResources.replaceKey("/XObject", xobjects);
        H page = H::newDictionary(); page.replaceKey("/Type", H::newName("/Page"));
        page.replaceKey("/MediaBox", MeasuredBox({l/4, b/4, r/4, t/4}));
        page.replaceKey("/Resources", pageResources); page.replaceKey("/Contents", proof.newStream(invocation));
        QPDFPageDocumentHelper(proof).addPage(QPDFPageObjectHelper(proof.makeIndirectObject(page)), false);
    };
    auto control = [&](std::string const& syntax, bool clipToBBox = false) {
        H stream = proof.newStream(syntax); H dictionary = stream.getDict();
        dictionary.replaceKey("/Type", H::newName("/XObject")); dictionary.replaceKey("/Subtype", H::newName("/Form"));
        dictionary.replaceKey("/Resources", resources);
        dictionary.replaceKey("/BBox", clipToBBox ? original.getDict().getKey("/BBox") : MeasuredBox(bounds));
        if (d.hasKey("/Matrix")) dictionary.replaceKey("/Matrix", original.getDict().getKey("/Matrix"));
        return stream;
    };
    using Replay = StoredAppearanceText::Replay;
    addPage(original); addPage(control(text.control()));
    for (size_t i = 0; i < text.painted.size(); ++i) if (text.painted[i] != ' ') {
        auto glyph = static_cast<int>(i);
        addPage(control(text.control(glyph)));
        if (hasBackground) {
            addPage(control(text.control(glyph, Replay::clipped), true));
            addPage(control(text.control(glyph, Replay::glyphOnly)));
        }
    }
    if (measureColour) addPage(control(text.backgroundOnlySyntax(), true));
    NSData *data = Write(proof); // Existing bounded qpdf writer; memory only.
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
    Need(provider != nullptr, "stale-appearance");
    MeasuredDocument document; document.value = CGPDFDocumentCreateWithProvider(provider); CGDataProviderRelease(provider);
    Need(document.value && CGPDFDocumentGetNumberOfPages(document.value) == count, "stale-appearance");
    {
        auto actual = MeasuredRaster(document.value, 1, width, height, l/4, b/4);
        auto current = MeasuredRaster(document.value, 2, width, height, l/4, b/4);
        Need(actual == current, "stale-appearance"); // Zero tolerance, every pixel/channel.
    }
    std::vector<unsigned char> backdrop;
    if (measureColour) backdrop = MeasuredRaster(document.value, count, width, height, l/4, b/4);
    for (size_t index = 0; index < glyphCount; ++index) {
        size_t page = 3 + pagesPerGlyph * index;
        auto glyph = MeasuredRaster(document.value, page, width, height, l/4, b/4);
        bool opaqueInk = false;
        if (hasBackground) {
            Need(glyph == MeasuredRaster(document.value, page + 1, width, height, l/4, b/4), "stale-appearance");
            auto glyphOnly = MeasuredRaster(document.value, page + 2, width, height, l/4, b/4);
            // Require contrast where the original rectangle actually supplies an opaque backdrop.
            for (size_t at = 0; at < glyph.size(); at += 4)
                opaqueInk |= glyphOnly[at+3] == 255 && glyph[at+3] == 255 && backdrop[at+3] == 255 &&
                    !std::equal(backdrop.data() + at, backdrop.data() + at + 3, glyph.data() + at);
        } else {
            auto clip = CGRectApplyAffineTransform(text.glyphClips[index], combined);
            auto clipped = MeasuredRaster(document.value, page, width, height, l/4, b/4, &clip);
            Need(glyph == clipped, "stale-appearance"); // No neighbour may conceal this glyph's clipping.
            for (size_t at = 0; at < glyph.size(); at += 4)
                opaqueInk |= glyph[at+3] == 255 && (glyph[at] < 255 || glyph[at+1] < 255 || glyph[at+2] < 255);
        }
        Need(opaqueInk, "stale-appearance");
    }
}
H ProveCurrentWidgetAppearance(H widget, H form, size_t& pixelBudget) {
    H need = form.isDictionary() ? form.getKey("/NeedAppearances") : H::newNull();
    Need(!(need.isBool() && need.getBoolValue()), "need-appearances");
    H ap = widget.getKey("/AP"); Need(ap.isDictionary(), "missing-appearance");
    H normal = ap.getKey("/N"); Need(!normal.isNull(), "missing-appearance");
    H type = Inherited(widget, "/FT"), value = Inherited(widget, "/V"), flags = Inherited(widget, "/Ff");
    Need(type.isName() && (flags.isNull() || (flags.isInteger() && flags.getIntValue() >= 0)), "stale-appearance");
    auto bits = flags.isNull() ? 0LL : flags.getIntValue();
    if (type.getName() == "/Btn") {
        bool push = (bits & (1LL << 16)) != 0;
        Need((bits & ~((1LL << 16) | (1LL << 15) | 7LL)) == 0 &&
             !(push && (bits & (1LL << 15))), "stale-appearance");
        if (push) Need(value.isNull() && Inherited(widget, "/DV").isNull(), "stale-appearance");
        else {
            H state = widget.getKey("/AS");
            Need(state.isName() && normal.isDictionary() && normal.hasKey(state.getName()), "missing-appearance");
            Need(value.isName(), "stale-appearance");
            bool radio = (bits & (1LL << 15)) != 0;
            if (radio && state.getName() == "/Off") {
                Need(value.getName() == "/Off" || !normal.hasKey(value.getName()), "stale-appearance");
            } else Need(value.getName() == state.getName(), "stale-appearance");
        }
        H selected = QPDFAnnotationObjectHelper(widget).getAppearanceStream("/N");
        Need(selected.isStream(), "missing-appearance"); return selected;
    }
    Need(type.getName() == "/Tx", "stale-appearance");
    // Only the three common field flags are admitted: no multiline, password,
    // comb, rich text, file selection, or other unproved value presentation.
    Need((bits & ~7LL) == 0 && Inherited(widget, "/RV").isNull(), "stale-appearance");
    Need(value.isNull() || value.isString(), "stale-appearance");
    Need(!value.isNull() || Inherited(widget, "/DV").isNull(), "stale-appearance");
    std::string expected = value.isNull() ? "" : value.getStringValue();
    Need(PlainASCII(expected) && expected.size() <= 256, "stale-appearance");
    Need(normal.isStream() && normal.isStreamOfType("/XObject", "/Form"), "missing-appearance");
    H resources = normal.getDict().getKey("/Resources"); Need(resources.isDictionary(), "appearance-resources");
    Absent(normal.getDict(), {"/Group", "/OPI", "/Ref", "/PS", "/OC"}, "stale-appearance");
    auto decoded = StreamBytes(normal, true);
    Need(decoded.size() <= 65536, "stale-appearance");
    LiteralAppearanceStrings literals;
    StoredAppearanceText text(resources, Rect(normal.getDict().getKey("/BBox")));
    ParseBoundedContents(decoded, &text, &literals);
    Need(text.painted == expected && (expected.empty() || text.nonemptyShown), "stale-appearance");
    ValidateAppearanceGraph(normal);
    ProveMeasuredVisibility(normal, widget, text, pixelBudget);
    return normal;
}

struct FieldNode { H object; H parent; std::vector<H> kids; };
struct FieldGraph {
    H form;
    std::map<QPDFObjGen, FieldNode> nodes;
    std::vector<H> roots;
    explicit FieldGraph(H catalog) {
        form = catalog.getKey("/AcroForm");
        if (form.isNull()) return;
        Need(form.isDictionary(), "form-type");
        Absent(form, {"/XFA", "/CO"}, "form-dynamic");
        H need = form.getKey("/NeedAppearances");
        Need(need.isNull() || need.isBool(), "appearance-regeneration");
        roots = Array(form.getKey("/Fields"));
        for (auto root : roots) visit(root, H::newNull(), 0);
    }
    void visit(H f, H parent, unsigned depth) {
        Need(nodes.size() < 1000 && depth <= 32, "field-limit", 2);
        Need(f.isDictionary() && f.isIndirect(), "field-identity");
        Need(nodes.count(f.getObjGen()) == 0, "field-cycle-or-alias");
        H actual = f.getKey("/Parent");
        Need(parent.isNull() ? actual.isNull() : actual.isSameObjectAs(parent), "field-parent");
        auto kids = f.hasKey("/Kids") ? Array(f.getKey("/Kids")) : std::vector<H>{};
        nodes.emplace(f.getObjGen(), FieldNode{f, parent, kids});
        Need(!f.hasKey("/Kids") || !kids.empty(), "empty-field-kids");
        for (auto child : kids) visit(child, f, depth + 1);
    }
    std::string type(H f) const {
        for (unsigned depth = 0; depth <= 32; ++depth) {
            H ft = f.getKey("/FT");
            if (!ft.isNull()) { Need(ft.isName(), "field-type"); return ft.getName(); }
            H parent = f.getKey("/Parent"); if (parent.isNull()) return ""; f = parent;
        }
        throw Refusal{5, "field-cycle"};
    }
    // Construct a detach plan before mutating. A partial group keeps its entire
    // definition/value; only its Kids array changes. Prune an empty ancestor only
    // if it is a transparent grouping node without semantic/default properties.
    H retained(H f, std::set<QPDFObjGen> const& selected,
               std::vector<std::pair<H,H>>& edits, std::set<QPDFObjGen>& removed) const {
        auto const& node = nodes.at(f.getObjGen());
        if (selected.count(f.getObjGen())) {
            Need(node.kids.empty(), "selected-nonterminal"); removed.insert(f.getObjGen()); return H::newNull();
        }
        if (node.kids.empty()) return f;
        std::vector<H> keep;
        for (auto kid : node.kids) { H k = retained(kid, selected, edits, removed); if (!k.isNull()) keep.push_back(k); }
        if (keep.size() == node.kids.size()) return f;
        if (keep.empty()) {
            // A non-merged terminal Tx/Btn field can own widget-only children.
            // Detach that field iff EVERY widget was explicitly selected and
            // no child is itself a named/typed field. This is not deletion of
            // an unselected group definition. Incoming references are checked
            // against the complete removed set before applying the plan.
            bool entireTerminal = (type(f) == "/Tx" || type(f) == "/Btn") &&
                std::all_of(node.kids.begin(), node.kids.end(), [&](H child) {
                    return Name(child, "/Subtype") == "/Widget" && !child.hasKey("/T") &&
                           !child.hasKey("/FT") && selected.count(child.getObjGen()) == 1;
                });
            if (!entireTerminal) for (auto const& k : f.getKeys())
                Need(k == "/Kids" || k == "/Parent" || k == "/T", "semantic-empty-ancestor");
            removed.insert(f.getObjGen()); return H::newNull();
        }
        edits.emplace_back(f, H::newArray(keep)); return f;
    }
};

struct SelectionPage {
    std::vector<H> selected, survivors;
    std::vector<std::vector<double>> rectangles;
    H resources;
    std::string content;
};

NSString *SelectionUUID(NSString *seed) {
    NSData *bytes = [seed dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(bytes.bytes, (CC_LONG)bytes.length, digest);
    return [[NSUUID alloc] initWithUUIDBytes:digest].UUIDString;
}

NSString *WidgetFieldName(H widget) {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (auto field = widget; !field.isNull(); field = field.getKey("/Parent")) {
        H title = field.getKey("/T");
        if (title.isNull()) continue;
        Need(title.isString(), "field-name");
        auto value = title.getUTF8Value();
        NSString *part = [[NSString alloc] initWithBytes:value.data() length:value.size() encoding:NSUTF8StringEncoding];
        Need(part.length && [part rangeOfString:@"."].location == NSNotFound, "field-name");
        [parts insertObject:part atIndex:0];
    }
    return [parts componentsJoinedByString:@"."];
}

NSDictionary *Prepare(NSData *data, NSInteger debugPage, NSArray<NSString *> *ids, NSDictionary *typed = nil) {
    NSArray<NSDictionary *> *targets = typed[@"selection"];
    BOOL (^poll)(void) = typed[@"poll"];
    auto check = [&]() { if (poll) Need(poll(), "cancelled", 4); };
    const auto count = typed ? targets.count : ids.count;
    Need(data.length > 0 && data.length <= InputLimit && count > 0 && count <= 64, "input-limit", 2);
    check();
    RefuseKnownEncryptedSource(data);
    std::set<std::string> names;
    for (id value in ids) {
        Need([value isKindOfClass:NSString.class] && [value lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 0 &&
             [value lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= 256 &&
             [value rangeOfString:[NSString stringWithFormat:@"%C", (unichar)0]].location == NSNotFound, "selection-id");
        Need(names.insert([value UTF8String]).second, "duplicate-selection");
    }
    QPDF pdf; Read(pdf, data, typed != nil);
    QPDFPageDocumentHelper pagesHelper(pdf); pagesHelper.validate(false);
    auto pages = pagesHelper.getAllPages();
    Need(!pages.empty() && pages.size() <= 1000, "page-limit", 2);
    std::map<size_t, SelectionPage> plans;
    NSMutableDictionary<NSString *, NSDictionary *> *lookup = [NSMutableDictionary dictionary];
    for (NSDictionary *target in targets) {
        NSString *key = target[@"key"];
        NSInteger index = [target[@"page"] integerValue];
        Need(index >= 0 && static_cast<size_t>(index) < pages.size() && !lookup[key], "selection-target");
        plans.try_emplace(index);
        lookup[key] = target;
    }
    if (typed) Need([typed[@"pageCount"] unsignedIntegerValue] == pages.size(), "manifest-page-count");
    else {
        Need(debugPage >= 0 && static_cast<size_t>(debugPage) < pages.size(), "selection-page");
        plans.try_emplace(debugPage);
    }
    std::map<size_t, std::vector<double>> pageMedia;
    for (auto const& entry : plans) {
    check();
    auto pageIndex = entry.first;
    H page = pages[pageIndex].getObjectHandle();
    auto media = Rect(pages[pageIndex].getMediaBox()), crop = Rect(pages[pageIndex].getCropBox());
    Need(media == crop && media[0] == 0 && media[1] == 0, "page-box");
    pageMedia.emplace(pageIndex, media);
    H rotation = pages[pageIndex].getAttribute("/Rotate", false);
    Need(rotation.isNull() || (rotation.isInteger() && rotation.getIntValue() == 0), "page-rotation");
    H unit = page.getKey("/UserUnit");
    Need(unit.isNull() || (unit.isNumber() && unit.getNumericValue() == 1), "page-unit");
    Absent(page, {"/Group", "/AA"}, "page-compositing");
    BoundedBytes pageBytes(8 * MiB, "content-limit");
    H contents = page.getKey("/Contents");
    auto streams = contents.isArray() ? Array(contents, 16384) :
        contents.isNull() ? std::vector<H>{} : std::vector<H>{contents};
    for (auto stream : streams) {
        Need(stream.isStream(), "stream-data");
        auto decoded = StreamBytes(stream, true, 8 * MiB - pageBytes.bytes.size(), "content-limit");
        pageBytes.write(reinterpret_cast<unsigned char const *>(decoded.data()), decoded.size());
        const unsigned char newline = '\n'; pageBytes.write(&newline, 1);
    }
    BalancedContent balanced; ParseBoundedContents(pageBytes.bytes, &balanced);
    }
    FieldGraph fields(pdf.getRoot());
    if (typed && !fields.form.isNull()) {
        H need = fields.form.getKey("/NeedAppearances");
        Need(need.isNull() || (need.isBool() && !need.getBoolValue()), "appearance-regeneration");
    }
    std::set<QPDFObjGen> annotationObjects, chosen;
    std::set<std::string> matched;
    NSMutableSet<NSString *> *matchedTargets = [NSMutableSet set];
    NSMutableDictionary<NSString *, NSNumber *> *ordinals = [NSMutableDictionary dictionary];
    NSUInteger scanned = 0;
    size_t visibilityPixelBudget = 32 * MiB; // Samples across the ENTIRE operation, not per selected field.
    for (size_t p = 0; p < pages.size(); ++p) {
        check();
        H owner = pages[p].getObjectHandle();
        auto annots = owner.hasKey("/Annots") ? Array(owner.getKey("/Annots")) : std::vector<H>{};
        auto plan = plans.find(p);
        for (size_t ordinal = 0; ordinal < annots.size(); ++ordinal) {
            check();
            if (typed) Need(++scanned <= 4096, "annotation-limit", 2);
            auto a = annots[ordinal];
            Need(a.isDictionary() && a.isIndirect() && annotationObjects.insert(a.getObjGen()).second, "annotation-identity");
            if (a.hasKey("/P")) Need(a.getKey("/P").isSameObjectAs(owner), "annotation-page");
            auto name = Text(a, "/NM");
            auto subtype = Name(a, "/Subtype");
            if (subtype == "/Widget")
                Need(fields.nodes.count(a.getObjGen()) == 1, "unregistered-page-field");
            bool picked = false;
            if (typed) {
                NSString *key;
                if (subtype == "/Widget") {
                    auto reference = a.getObjGen();
                    NSString *seed = [NSString stringWithFormat:@"%@:%@:widget:%d:%d", typed[@"revision"],
                        typed[@"hash"], reference.getObj(), reference.getGen()];
                    key = [@"widget:" stringByAppendingString:SelectionUUID(seed)];
                } else {
                    H rawName = a.getKey("/NM");
                    Need(rawName.isNull() || rawName.isString(), "annotation-name");
                    auto utf8 = rawName.isNull() ? std::string{} : rawName.getUTF8Value();
                    NSString *storedName = [[NSString alloc] initWithBytes:utf8.data() length:utf8.size() encoding:NSUTF8StringEncoding];
                    NSString *identity = [[NSUUID alloc] initWithUUIDString:storedName ?: @""].UUIDString;
                    if (!identity) identity = SelectionUUID([NSString stringWithFormat:@"%@:%zu:%zu", typed[@"hash"], p, ordinal]);
                    key = [@"annotation:" stringByAppendingString:identity];
                }
                if (NSDictionary *target = lookup[key]) {
                    Need(p == [target[@"page"] unsignedIntegerValue] && ![matchedTargets containsObject:key], "ambiguous-selection");
                    if (subtype == "/Widget")
                        Need([WidgetFieldName(a) isEqualToString:target[@"field"]], "selection-field");
                    [matchedTargets addObject:key];
                    ordinals[key] = @(ordinal);
                    picked = true;
                }
            } else if (names.count(name)) {
                Need(p == static_cast<size_t>(debugPage) && matched.insert(name).second, "ambiguous-selection");
                picked = true;
            }
            if (!picked) { if (plan != plans.end()) plan->second.survivors.push_back(a); continue; }
            Need(plan != plans.end(), "selection-page");
            auto const& media = pageMedia.at(p);
            Absent(a, {"/A", "/AA", "/IRT", "/Popup", "/OC", "/StructParent"}, "selected-relationship");
            Need(!a.hasKey("/Type") || Name(a, "/Type") == "/Annot", "annotation-type");
            H opacity = a.getKey("/CA");
            Need(opacity.isNull() || (opacity.isNumber() && opacity.getNumericValue() == 1), "annotation-opacity");
            Need(!a.hasKey("/BM") || Name(a, "/BM") == "/Normal", "annotation-blend");
            Need(subtype == "/Square" || subtype == "/Widget", "selected-subtype");
            if (subtype == "/Widget") {
                Need(fields.nodes.count(a.getObjGen()) == 1, "unregistered-selected-field");
                Need((fields.type(a) == "/Tx" || fields.type(a) == "/Btn") &&
                     fields.nodes.at(a.getObjGen()).kids.empty(), "selected-field-type");
                H field = a;
                for (unsigned depth = 0; depth <= 32; ++depth) {
                    H value = field.getKey("/V"), da = field.getKey("/DA");
                    if (fields.type(a) == "/Tx") Need(value.isNull() || value.isString(), "text-field-value");
                    Need(da.isNull() || da.isString(), "text-field-default-appearance");
                    field = field.getKey("/Parent"); if (field.isNull()) break;
                }
            } else Absent(a, {"/Parent", "/FT", "/Kids"}, "selected-square-field");
            H flags = a.getKey("/F");
            Need(flags.isInteger() && flags.getIntValue() == an_print, "selected-flags");
            auto rect = Rect(a.getKey("/Rect"));
            Need(rect[0] >= media[0] && rect[1] >= media[1] && rect[2] <= media[2] && rect[3] <= media[3], "selected-bounds");
            if (typed) for (auto const& existing : plan->second.rectangles)
                Need(!Intersects(rect, existing), "selected-overlap");
            H ap = a.getKey("/AP"); Need(ap.isDictionary(), "missing-appearance");
            H normal = subtype == "/Widget" ? ProveCurrentWidgetAppearance(a, fields.form, visibilityPixelBudget) : ap.getKey("/N");
            // Existing stored appearances only. New field authoring is deferred.
            Need(normal.isStream() && normal.isStreamOfType("/XObject", "/Form"), "missing-appearance");
            H d = normal.getDict(); Rect(d.getKey("/BBox"));
            H formType = d.getKey("/FormType");
            Need(formType.isNull() || (formType.isInteger() && formType.getIntValue() == 1), "appearance-form-type");
            Need(d.getKey("/Resources").isDictionary(), "appearance-resources");
            Absent(d, {"/Group", "/OPI", "/Ref", "/PS"}, "appearance-compositing");
            if (d.hasKey("/Matrix")) {
                auto m = Numbers(d.getKey("/Matrix"), 6);
                Need(m[0] > 0 && m[3] > 0 && m[1] == 0 && m[2] == 0, "unsupported-appearance-matrix");
            }
            Need(!StreamBytes(normal, true).empty(), "empty-appearance");
            ValidateAppearanceGraph(normal);
            chosen.insert(a.getObjGen()); plan->second.selected.push_back(a); plan->second.rectangles.push_back(rect);
        }
    }
    Need(typed ? matchedTargets.count == lookup.count : matched == names, "missing-selection");
    for (auto const& entry : fields.nodes)
        if (Name(entry.second.object, "/Subtype") == "/Widget")
            Need(annotationObjects.count(entry.first) == 1, "field-without-page-widget");
    for (auto const& entry : plans) for (auto survivor : entry.second.survivors) {
        H f = survivor.getKey("/F"); Need(f.isNull() || f.isInteger(), "survivor-flags");
        auto flags = f.isNull() ? 0 : f.getIntValue();
        if (flags & (an_hidden | an_invisible)) continue;
        auto rect = Rect(survivor.getKey("/Rect"));
        for (auto const& selectedRect : entry.second.rectangles) Need(!Intersects(rect, selectedRect), "survivor-stacking");
    }
    std::vector<std::pair<H,H>> edits;
    std::vector<H> roots;
    std::set<QPDFObjGen> removed = chosen;
    for (auto root : fields.roots) {
        H keep = fields.retained(root, chosen, edits, removed); if (!keep.isNull()) roots.push_back(keep);
    }
    // Only the exact owner/key edges in the detach plan disappear. An alias
    // to an indirect replacement array must refuse even when reached first.
    std::vector<std::pair<H,std::string>> replacedEdges;
    for (auto const& entry : plans) replacedEdges.emplace_back(pages[entry.first].getObjectHandle(), "/Annots");
    bool replaceFields = !fields.form.isNull() && (!typed || roots.size() != fields.roots.size());
    if (replaceFields) replacedEdges.emplace_back(fields.form, "/Fields");
    for (auto const& edit : edits) replacedEdges.emplace_back(edit.first, "/Kids");
    std::set<QPDFObjGen> replacedArrays;
    for (auto const& edge : replacedEdges) {
        H array = edge.first.getKey(edge.second);
        if (array.isIndirect()) replacedArrays.insert(array.getObjGen());
    }
    std::function<void(H,unsigned)> incoming;
    auto dictionaryEdges = [&](H d, unsigned depth) {
        for (auto const& key : d.getKeys()) {
            bool replaced = false;
            for (auto const& edge : replacedEdges)
                if (key == edge.second && d.isSameObjectAs(edge.first)) replaced = true;
            if (!replaced) incoming(d.getKey(key), depth + 1);
        }
    };
    incoming = [&](H h, unsigned depth) {
        Need(depth <= 64, "incoming-limit", 2);
        if (h.isIndirect()) {
            Need(!removed.count(h.getObjGen()) && !replacedArrays.count(h.getObjGen()), "incoming-selected-reference");
            return; // every live indirect object's contents are inspected below
        }
        if (h.isDictionary()) dictionaryEdges(h, depth);
        else if (h.isArray()) for (auto v : Array(h, 16384)) incoming(v, depth + 1);
    };
    dictionaryEdges(pdf.getTrailer(), 0);
    for (auto const& entry : pdf.getXRefTable()) {
        check();
        if (entry.second.getType() == 0 || removed.count(entry.first) || replacedArrays.count(entry.first)) continue;
        H owner = pdf.getObject(entry.first);
        if (owner.isDictionary() || owner.isStream()) dictionaryEdges(owner.isStream() ? owner.getDict() : owner, 0);
        else if (owner.isArray()) for (auto v : Array(owner, 16384)) incoming(v, 0);
    }
    Need(!pdf.anyWarnings(), "selection-warning");

    // Build selected-only content with the public AP -> Rect/BBox/Matrix helper.
    // No draw(), generateAppearance(), font substitution or page-wide flatten.
    NSMutableArray<NSString *> *fieldNames = [NSMutableArray array];
    NSMutableArray<NSDictionary *> *proofs = [NSMutableArray array];
    NSData *debugOverlay = nil;
    size_t overlayBytesTotal = 0;
    for (auto& [pageIndex, plan] : plans) {
    check();
    H xobjects = H::newDictionary();
    auto& content = plan.content;
    auto const& selected = plan.selected;
    for (size_t i = 0; i < selected.size(); ++i) {
        auto a = selected[i]; QPDFAnnotationObjectHelper helper(a);
        std::string resource = "/LDUPdfSelected" + std::to_string(i);
        H ap = helper.getAppearanceStream("/N");
        Need(ap.isStream(), "missing-appearance");
        auto invocation = helper.getPageContentForAppearance(resource, 0, an_print,
            an_invisible | an_hidden | an_no_view);
        Need(!invocation.empty() && invocation.size() <= 65536, "appearance-placement");
        xobjects.replaceKey(resource, ap); content += "q\n" + invocation + "\nQ\n";
        if (Name(a, "/Subtype") == "/Widget") {
            auto name = Text(a, "/T");
            if (!name.empty()) [fieldNames addObject:[[NSString alloc] initWithBytes:name.data() length:name.size() encoding:NSUTF8StringEncoding]];
        }
    }
    // Local copies avoid changing inherited/shared resource dictionaries.
    H local = pages[pageIndex].getAttribute("/Resources", false);
    Need(local.isNull() || local.isDictionary(), "page-resources");
    local = local.isNull() ? H::newDictionary() : local.shallowCopy();
    H pageX = local.getKey("/XObject");
    Need(pageX.isNull() || pageX.isDictionary(), "page-xobjects");
    pageX = pageX.isNull() ? H::newDictionary() : pageX.shallowCopy();
    // Resource collision is a refusal rather than replacing a base binding.
    for (auto const& k : xobjects.getKeys()) {
        Need(!pageX.hasKey(k), "resource-name-collision"); pageX.replaceKey(k, xobjects.getKey(k));
    }
    QPDF overlay; overlay.setSuppressWarnings(true); overlay.setAttemptRecovery(false); overlay.emptyPDF();
    overlay.setLogger(pdf.getLogger());
    H overlayPage = H::newDictionary(); overlayPage.replaceKey("/Type", H::newName("/Page"));
    // All borrowed source handles/input stay alive until overlay writing finishes.
    H copiedResources = H::newDictionary(), copiedXObjects = H::newDictionary();
    for (auto const& k : xobjects.getKeys()) copiedXObjects.replaceKey(k, overlay.copyForeignObject(xobjects.getKey(k)));
    copiedResources.replaceKey("/XObject", copiedXObjects);
    // Geometry is a new value, not a foreign indirect array.
    // Preserve the admitted coordinate object representations when authoring
    // the fresh overlay. newArray(Rectangle) creates real-typed integral values
    // which serialize as integer tokens and fail exact readback type checks.
    // This does not normalize source geometry or weaken the comparison.
    std::vector<H> overlayMedia;
    auto sourceMedia = pages[pageIndex].getAttribute("/MediaBox", false);
    for (int i = 0; i < 4; ++i)
        overlayMedia.push_back(H::parse(sourceMedia.getArrayItem(i).unparseResolved()));
    overlayPage.replaceKey("/MediaBox", H::newArray(overlayMedia));
    overlayPage.replaceKey("/Resources", copiedResources);
    overlayPage.replaceKey("/Contents", overlay.newStream(content));
    QPDFPageDocumentHelper(overlay).addPage(QPDFPageObjectHelper(overlayPage), false);
    NSData *overlayBytes = Write(overlay);
    Need(!overlay.anyWarnings(), "overlay-warning", 4);
    if (typed) {
        overlayBytesTotal += overlayBytes.length;
        Need(overlayBytesTotal <= OutputLimit, "overlay-limit", 2);
        NSMutableArray *rectangles = [NSMutableArray array];
        for (auto const& rect : plan.rectangles)
            [rectangles addObject:@[@(rect[0]), @(rect[1]), @(rect[2]), @(rect[3])]];
        [proofs addObject:@{@"page":@(pageIndex), @"overlayPDF":overlayBytes, @"rectangles":rectangles}];
    } else debugOverlay = overlayBytes;
    local.replaceKey("/XObject", pageX);
    plan.resources = local;
    }

    // Inputs are immutable NSData. The complete detach/resource plan is now
    // validated; mutate only this private graph. Serialization/readback can
    // still refuse, in which case no prepared bytes escape this function.
    for (auto const& edit : edits) { H f = edit.first; f.replaceKey("/Kids", edit.second); }
    if (replaceFields) fields.form.replaceKey("/Fields", H::newArray(roots));
    for (auto const& entry : plans)
        pages[entry.first].getObjectHandle().replaceKey("/Annots", H::newArray(entry.second.survivors));
    NSData *base = typed ? nil : Write(pdf);

    for (auto const& [pageIndex, plan] : plans) {
    check();
    pages[pageIndex].getObjectHandle().replaceKey("/Resources", plan.resources);
    // q/Q encloses existing base streams without decoding/coalescing/redrawing.
    if (typed) {
        H contents = pages[pageIndex].getObjectHandle().getKey("/Contents");
        auto streams = contents.isArray() ? Array(contents, 16384) :
            contents.isNull() ? std::vector<H>{} : std::vector<H>{contents};
        streams.insert(streams.begin(), pdf.newStream("q\n"));
        streams.push_back(pdf.newStream("\nQ\n" + plan.content));
        pages[pageIndex].getObjectHandle().replaceKey("/Contents", H::newArray(streams));
    } else {
        pages[pageIndex].addPageContents(pdf.newStream("q\n"), true);
        pages[pageIndex].addPageContents(pdf.newStream("\nQ\n" + plan.content), false);
    }
    }
    NSData *candidate = Write(pdf, typed != nil);
    check();
    Need(!pdf.anyWarnings(), "final-warning", 4);
    if (typed) return @{@"candidatePDF":candidate, @"proofs":proofs, @"ordinals":ordinals};
    return @{@"basePDF":base, @"overlayPDF":debugOverlay, @"candidatePDF":candidate,
             @"removedFieldNames":fieldNames};
}
NSDictionary *Prepared(NSData *data, NSInteger pageIndex, NSArray<NSString *> *annotationIDs,
                       NSDictionary *typed, NSError **error) {
    @try { try { return Prepare(data, pageIndex, annotationIDs, typed); }
        catch (Refusal const& refusal) {
            NSLog(@"T017_STRUCTURAL_GATE %s code=%ld", refusal.gate, (long)refusal.code);
            if (error) *error = [NSError errorWithDomain:@"LDUPdf.Stage" code:refusal.code
                userInfo:@{@"LDUPdfStructuralGate":[NSString stringWithUTF8String:refusal.gate]}];
            return nil;
        } catch (QPDFExc const& failure) {
            NSLog(@"T017_STRUCTURAL_GATE qpdf-error code=%d", (int)failure.getErrorCode());
            // Preserve the protected-source refusal without exposing its text
            // or accepting an empty-password decrypt/export path.
            if (error) *error = [NSError errorWithDomain:@"LDUPdf.Stage"
                code:(failure.getErrorCode() == qpdf_e_password ? 8 : 5)
                userInfo:@{@"LDUPdfStructuralGate":@"strict-parser-refusal"}];
            return nil;
        } catch (std::bad_alloc const&) {
            if (error) *error = [NSError errorWithDomain:@"LDUPdf.Stage" code:2
                userInfo:@{@"LDUPdfStructuralGate":@"allocation-limit"}];
            return nil;
        } catch (...) {
            // Never expose qpdf exception text: it may contain document content.
            if (error) *error = [NSError errorWithDomain:@"LDUPdf.Stage" code:5
                userInfo:@{@"LDUPdfStructuralGate":@"strict-parser-refusal"}];
            return nil;
        }
    } @catch (NSException *exception) {
        if (error) *error = [NSError errorWithDomain:@"LDUPdf.Stage" code:4 userInfo:nil];
        return nil;
    }
}
}

#if DEBUG
NSDictionary<NSString *, id> *LDUPdfPrepareSelectedStructural(NSData *data, NSInteger pageIndex,
    NSArray<NSString *> *annotationIDs, NSError **error) {
    return Prepared(data, pageIndex, annotationIDs, nil, error);
}
#endif

@interface LDUPdfTypedFlatten : NSObject
+ (NSDictionary *)prepare:(NSDictionary *)request;
@end

@implementation LDUPdfTypedFlatten
+ (NSDictionary *)prepare:(NSDictionary *)request {
    NSError *error = nil;
    NSDictionary *result = Prepared(request[@"bytes"], -1, nil, request, &error);
    return result ?: @{@"error":@(error.code)};
}
@end


// T027 is a separate operation from the unchanged DEBUG T017 adapter above.
// These public pinned APIs are needed by the shipping worker link profile too.
#include <CoreGraphics/CoreGraphics.h>
#include <qpdf/QPDF.hh>
#include <qpdf/QPDFObjectHandle.hh>
#include <qpdf/QPDFPageObjectHelper.hh>
#include <qpdf/QPDFWriter.hh>
#include <qpdf/QPDFPageDocumentHelper.hh>
#include <qpdf/QPDFLogger.hh>
#include <qpdf/Pipeline.hh>
#include <cmath>
#include <functional>
#include <map>
#include <new>
#include <set>
#include <vector>
#include <qpdf/BufferInputSource.hh>
#include <qpdf/QPDFTokenizer.hh>
namespace OutlineLinks {
using Object = QPDFObjectHandle;
constexpr size_t Limit = 32u * 1024u * 1024u;
struct Refused { NSInteger code; };
void Require(bool condition, NSInteger code = 5) { if (!condition) throw Refused{code}; }
class QPDF_DLL_CLASS Bytes final : public Pipeline {
public:
    std::string value;
    Bytes() : Pipeline("outline-private-memory", nullptr) {}
    void write(unsigned char const *data, size_t count) override {
        Require(count <= Limit - value.size(), 2);
        value.append(reinterpret_cast<char const *>(data), count);
    }
    void finish() override {}
};
std::string Raw(Object stream) {
    Bytes sink; bool attempted = false;
    Require(stream.pipeStreamData(&sink, &attempted, 0, qpdf_dl_none, false, false));
    return std::move(sink.value);
}
void Read(QPDF& pdf, NSData *bytes) {
    Require(bytes.length > 0 && bytes.length <= Limit, 2);
    auto logger = QPDFLogger::create();
    logger->setInfo(logger->discard()); logger->setWarn(logger->discard()); logger->setError(logger->discard());
    pdf.setLogger(logger); pdf.setSuppressWarnings(true); pdf.setAttemptRecovery(false); pdf.setMaxWarnings(1);
    pdf.processMemoryFile("generated-outline-memory", static_cast<char const *>(bytes.bytes), bytes.length);
    Require(!pdf.isEncrypted(), 8);
    auto xref = pdf.getXRefTable(); Require(xref.size() <= 16384, 2);
    std::set<QPDFObjGen> seen; size_t nodes = 0, budget = 64u * 1024u * 1024u;
    std::function<void(Object,unsigned)> visit = [&](Object value, unsigned depth) {
        Require(++nodes <= 200000 && depth <= 64, 2);
        if (value.isIndirect()) {
            auto entry = xref.find(value.getObjGen());
            Require(entry != xref.end() && entry->second.getType() != 0);
            if (!seen.insert(value.getObjGen()).second) return;
        }
        if (value.isStream()) {
            auto raw = Raw(value); Require(raw.size() <= budget, 2); budget -= raw.size();
            auto length = value.getDict().getKey("/Length");
            Require(length.isInteger() && length.getIntValue() >= 0 &&
                static_cast<unsigned long long>(length.getIntValue()) == raw.size());
            visit(value.getDict(), depth + 1);
        } else if (value.isDictionary()) {
            Require(value.getKeys().size() <= 10000, 2);
            for (auto const& key : value.getKeys()) visit(value.getKey(key), depth + 1);
        } else if (value.isArray()) {
            Require(value.getArrayNItems() <= 16384, 2);
            for (auto item : value.getArrayAsVector()) visit(item, depth + 1);
        } else if (value.isString()) {
            Require(value.getStringValue().size() <= budget, 2); budget -= value.getStringValue().size();
        } else Require(!value.isReserved() && !value.isOperator() && !value.isInlineImage());
    };
    visit(pdf.getTrailer(), 0);
    for (auto const& entry : xref) if (entry.second.getType() != 0) visit(pdf.getObject(entry.first), 0);
    Require(!pdf.anyWarnings());
}
// Serialization conservation against the already-normalized private graph.
// The independent CG verifier must still compare ORIGINAL -> selected delta.
struct Exact {
    std::map<QPDFObjGen,QPDFObjGen> forward, reverse; size_t nodes = 0;
    void compare(Object a, Object b, unsigned depth = 0) {
        Require(++nodes <= 200000 && depth <= 64, 2);
        Require(a.isIndirect() == b.isIndirect(), 4);
        if (a.isIndirect()) {
            auto found = forward.find(a.getObjGen());
            if (found != forward.end()) { Require(found->second == b.getObjGen(), 4); return; }
            Require(!reverse.count(b.getObjGen()), 4);
            forward[a.getObjGen()] = b.getObjGen(); reverse[b.getObjGen()] = a.getObjGen();
        }
        Require(a.getTypeCode() == b.getTypeCode(), 4);
        if (a.isStream()) { Require(Raw(a) == Raw(b), 4); compare(a.getDict(), b.getDict(), depth + 1); }
        else if (a.isDictionary()) {
            Require(a.getKeys() == b.getKeys(), 4);
            for (auto const& key : a.getKeys()) compare(a.getKey(key), b.getKey(key), depth + 1);
        } else if (a.isArray()) {
            Require(a.getArrayNItems() == b.getArrayNItems(), 4);
            for (int i = 0; i < a.getArrayNItems(); ++i) compare(a.getArrayItem(i), b.getArrayItem(i), depth + 1);
        } else Require(a.unparseBinary() == b.unparseBinary(), 4);
    }
};
struct Node { Object object; int parent; std::vector<int> children; bool open; };
// Native facts have no invented coordinates for Fit: the paired NSNulls
// discriminate it from XYZ. The real serialized destination must agree exactly.
void Destination(Object item, std::vector<QPDFPageObjectHelper>& pages, NSArray *fact) {
    Object dest = item.getKey("/Dest");
    if (item.hasKey("/A")) {
        auto action = item.getKey("/A");
        Require(!item.hasKey("/Dest") && action.isDictionary() &&
            action.getKey("/S").isNameAndEquals("/GoTo") && !action.hasKey("/Next"));
        dest = action.getKey("/D");
    }
    bool fit = [fact[2] isKindOfClass:NSNull.class] && [fact[3] isKindOfClass:NSNull.class];
    Require(dest.isArray() && dest.getArrayNItems() == (fit ? 2 : 5));
    Require(dest.getArrayItem(1).isNameAndEquals(fit ? "/Fit" : "/XYZ"));
    NSInteger page = [fact[1] integerValue]; auto target = dest.getArrayItem(0);
    Require(page >= 0 && static_cast<size_t>(page) < pages.size() && target.isIndirect() &&
        target.getObjGen() == pages[page].getObjectHandle().getObjGen(), 4);
    auto box = pages[page].getMediaBox(); Require(box.isArray() && box.getArrayNItems() == 4);
    double bounds[4];
    for (int i = 0; i < 4; ++i) {
        auto n = box.getArrayItem(i); Require(n.isNumber()); bounds[i] = n.getNumericValue(); Require(std::isfinite(bounds[i]));
    }
    Require(bounds[2] > bounds[0] && bounds[3] > bounds[1]);
    if (fit) return;
    for (int i = 2; i <= 3; ++i) {
        Require([fact[i] isKindOfClass:NSNumber.class]);
        auto n = dest.getArrayItem(i); Require(n.isNumber()); double v = n.getNumericValue();
        Require(std::isfinite(v) && v >= bounds[i-2] && v <= bounds[i] && v == [fact[i] doubleValue], 4);
    }
    auto zoom = dest.getArrayItem(4);
    Require(zoom.isNull() || (zoom.isNumber() && std::isfinite(zoom.getNumericValue()) && zoom.getNumericValue() >= 0));
}
NSData *Normalize(NSData *bytes, NSArray<NSArray *> *facts) {
    Require(facts && facts.count <= 1024, 2);
    // Observe and refuse protection before entering the qpdf crypto provider.
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)bytes);
    Require(provider != nullptr, 2);
    CGPDFDocumentRef document = CGPDFDocumentCreateWithProvider(provider);
    CGDataProviderRelease(provider);
    Require(document != nullptr);
    bool encrypted = CGPDFDocumentIsEncrypted(document); CGPDFDocumentRelease(document);
    Require(!encrypted, 8);
    QPDF pdf; Read(pdf, bytes);
    auto pages = QPDFPageDocumentHelper(pdf).getAllPages();
    Require(!pages.empty() && pages.size() <= 1000, 2);
    Object root = pdf.getRoot().getKey("/Outlines");
    // An absent generated tree is acceptable only for the real empty postedit
    // state. Nonempty expected facts never authorize recreating a dropped node.
    Require(root.isNull() ? facts.count == 0 : root.isDictionary());
    std::vector<Node> nodes; std::set<QPDFObjGen> seen;
    if (!root.isNull()) { Require(root.isIndirect()); seen.insert(root.getObjGen()); }
    size_t titleBytes = 0;
    std::function<std::vector<int>(Object,int,unsigned)> walk = [&](Object parent, int parentIndex, unsigned depth) {
        std::vector<int> siblings;
        Object item = parent.getKey("/First");
        while (!item.isNull()) {
            Require(depth <= 32 && nodes.size() < 1024 && nodes.size() < facts.count, 2);
            Require(item.isDictionary() && item.isIndirect() && seen.insert(item.getObjGen()).second);
            NSUInteger ordinal = nodes.size(); NSArray *fact = facts[ordinal];
            Require([fact isKindOfClass:NSArray.class] && fact.count == 6);
            Require([fact[0] isKindOfClass:NSString.class]);
            for (NSUInteger i : {1u, 4u, 5u}) Require([fact[i] isKindOfClass:NSNumber.class]);
            Require(([fact[2] isKindOfClass:NSNull.class] && [fact[3] isKindOfClass:NSNull.class]) ||
                ([fact[2] isKindOfClass:NSNumber.class] && [fact[3] isKindOfClass:NSNumber.class]));
            auto title = item.getKey("/Title"); Require(title.isString());
            std::string text = title.getUTF8Value(); titleBytes += text.size();
            Require(!text.empty() && text.size() <= 4096 && titleBytes <= 1048576, 2);
            NSString *actual = [[NSString alloc] initWithBytes:text.data() length:text.size() encoding:NSUTF8StringEncoding];
            Require(actual && [actual isEqual:fact[0]] && [fact[4] unsignedIntegerValue] == depth, 4);
            Destination(item, pages, fact);
            int index = static_cast<int>(nodes.size());
            nodes.push_back({item, parentIndex, {}, [fact[5] boolValue]}); siblings.push_back(index);
            auto children = walk(item, index, depth + 1); nodes[index].children = std::move(children);
            item = item.getKey("/Next");
        }
        return siblings;
    };
    std::vector<int> roots;
    if (!root.isNull()) roots = walk(root, -1, 0);
    Require(nodes.size() == facts.count, 4);
    // Only derived linkage is written. Titles, destinations, F/C/custom keys,
    // pages and every non-outline dictionary are untouched in this memory graph.
    std::function<int(Object,std::vector<int> const&)> link = [&](Object parent, std::vector<int> const& children) {
        int visible = 0;
        if (children.empty()) { parent.removeKey("/First"); parent.removeKey("/Last"); }
        else { parent.replaceKey("/First", nodes[children.front()].object); parent.replaceKey("/Last", nodes[children.back()].object); }
        for (size_t i = 0; i < children.size(); ++i) {
            auto& node = nodes[children[i]]; auto object = node.object;
            object.replaceKey("/Parent", parent);
            if (i) object.replaceKey("/Prev", nodes[children[i-1]].object); else object.removeKey("/Prev");
            if (i + 1 < children.size()) object.replaceKey("/Next", nodes[children[i+1]].object); else object.removeKey("/Next");
            int descendants = link(object, node.children);
            if (descendants) object.replaceKey("/Count", Object::newInteger(node.open ? descendants : -descendants));
            else if (object.hasKey("/Count")) object.replaceKey("/Count", Object::newInteger(0));
            visible += 1 + (node.open ? descendants : 0);
        }
        return visible;
    };
    if (!root.isNull()) {
        int total = link(root, roots);
        root.removeKey("/Parent"); root.removeKey("/Prev"); root.removeKey("/Next");
        if (total || root.hasKey("/Count")) root.replaceKey("/Count", Object::newInteger(total));
    }
    Require(!pdf.anyWarnings()); Bytes output;
    { QPDFWriter writer(pdf); writer.setOutputPipeline(&output); writer.setStreamDataMode(qpdf_s_preserve);
      writer.setContentNormalization(false); writer.setPreserveUnreferencedObjects(true); writer.write(); }
    Require(!output.value.empty() && !pdf.anyWarnings(), 4);
    NSData *result = [NSData dataWithBytes:output.value.data() length:output.value.size()];
    QPDF checked; Read(checked, result); Exact proof;
    proof.compare(pdf.getRoot(), checked.getRoot());
    proof.compare(pdf.getTrailer().getKey("/Info"), checked.getTrailer().getKey("/Info"));
    Require(!pdf.anyWarnings() && !checked.anyWarnings(), 4);
    return result;
}
} // namespace OutlineLinks
NSData *LDUPdfNormalizeGeneratedOutlineLinks(NSData *candidate, NSArray<NSArray *> *nativePreorder, NSError **error) {
    @try { try { return OutlineLinks::Normalize(candidate, nativePreorder); }
        catch (OutlineLinks::Refused const& failure) {
            if (error) *error = [NSError errorWithDomain:@"LDUPdf.Stage" code:failure.code userInfo:nil];
        } catch (std::bad_alloc const&) {
            if (error) *error = [NSError errorWithDomain:@"LDUPdf.Stage" code:2 userInfo:nil];
        } catch (...) {
            if (error) *error = [NSError errorWithDomain:@"LDUPdf.Stage" code:5 userInfo:nil];
        }
    } @catch (NSException *exception) {
        if (error) *error = [NSError errorWithDomain:@"LDUPdf.Stage" code:4 userInfo:nil];
    }
    return nil;
}

namespace OutlineLinks {
// A separate parsed original remains immutable for both pre-write and readback
// conservation. Only the second original graph is ever changed. No foreign page
// object or candidate non-outline object is imported into that graph.
struct BoundTree {
    Object root;
    std::vector<Node> nodes;
    std::vector<int> roots;
    std::vector<std::string> ids;
};
bool SameRef(Object a, Object b) {
    return a.isNull() && b.isNull() ? true :
        a.isIndirect() && b.isIndirect() && a.getObjGen() == b.getObjGen();
}
NSArray<NSArray *> *PayloadFacts(NSArray<NSArray *> *facts) {
    Require([facts isKindOfClass:NSArray.class] && facts.count <= 1024, 2);
    NSMutableArray *payload = [NSMutableArray arrayWithCapacity:facts.count];
    std::set<std::string> ids;
    for (NSArray *row in facts) {
        Require([row isKindOfClass:NSArray.class] && row.count == 7);
        Require([row[0] isKindOfClass:NSString.class] &&
            [(NSString *)row[0] lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= 36);
        NSUUID *uuid = [[NSUUID alloc] initWithUUIDString:row[0]];
        Require(uuid != nil && ids.insert(std::string(uuid.UUIDString.UTF8String)).second, 4);
        Require([row[1] isKindOfClass:NSString.class]);
        for (NSUInteger i : {2u, 5u, 6u}) Require([row[i] isKindOfClass:NSNumber.class]);
        bool fit = [row[3] isKindOfClass:NSNull.class] && [row[4] isKindOfClass:NSNull.class];
        Require(fit || ([row[3] isKindOfClass:NSNumber.class] && [row[4] isKindOfClass:NSNumber.class]));
        Require(std::isfinite([row[2] doubleValue]) && [row[2] doubleValue] == [row[2] integerValue] &&
            [row[2] integerValue] >= 0 && [row[2] integerValue] < 1000);
        if (!fit) Require(std::isfinite([row[3] doubleValue]) && std::isfinite([row[4] doubleValue]));
        Require([row[5] doubleValue] == [row[5] integerValue] && [row[5] integerValue] >= 0 &&
            [row[5] integerValue] <= 32);
        Require([row[6] doubleValue] == 0 || [row[6] doubleValue] == 1);
        [payload addObject:[row subarrayWithRange:NSMakeRange(1, 6)]];
    }
    return payload;
}
BoundTree BindTree(QPDF& pdf, NSArray<NSArray *> *facts) {
    auto payload = PayloadFacts(facts);
    auto pages = QPDFPageDocumentHelper(pdf).getAllPages();
    Require(!pages.empty() && pages.size() <= 1000, 2);
    BoundTree tree; tree.root = pdf.getRoot().getKey("/Outlines");
    if (tree.root.isNull()) { Require(facts.count == 0, 4); return tree; }
    Require(tree.root.isDictionary() && tree.root.isIndirect());
    Require(!tree.root.hasKey("/Parent") && !tree.root.hasKey("/Prev") && !tree.root.hasKey("/Next"));
    if (tree.root.hasKey("/Type")) Require(tree.root.getKey("/Type").isNameAndEquals("/Outlines"));
    std::set<QPDFObjGen> seen{tree.root.getObjGen()}; size_t titleBytes = 0;
    std::function<std::vector<int>(Object,int,unsigned)> walk = [&](Object parent, int parentIndex, unsigned depth) {
        std::vector<int> siblings; Object previous = Object::newNull();
        Object item = parent.getKey("/First");
        while (!item.isNull()) {
            Require(depth <= 32 && tree.nodes.size() < 1024 && tree.nodes.size() < facts.count, 2);
            Require(item.isDictionary() && item.isIndirect() && seen.insert(item.getObjGen()).second);
            Require(SameRef(item.getKey("/Parent"), parent) && SameRef(item.getKey("/Prev"), previous));
            NSUInteger index = tree.nodes.size(); NSArray *fact = payload[index];
            Object title = item.getKey("/Title"); Require(title.isString());
            std::string text = title.getUTF8Value(); titleBytes += text.size();
            Require(!text.empty() && text.size() <= 4096 && titleBytes <= 1048576, 2);
            NSString *decoded = [[NSString alloc] initWithBytes:text.data() length:text.size() encoding:NSUTF8StringEncoding];
            Require(decoded && [decoded isEqual:fact[0]] && [fact[4] unsignedIntegerValue] == depth, 4);
            Destination(item, pages, fact);
            NSUUID *uuid = [[NSUUID alloc] initWithUUIDString:facts[index][0]];
            tree.ids.push_back(std::string(uuid.UUIDString.UTF8String));
            tree.nodes.push_back({item, parentIndex, {}, [fact[5] boolValue]}); siblings.push_back(static_cast<int>(index));
            auto children = walk(item, static_cast<int>(index), depth + 1);
            tree.nodes[index].children = std::move(children);
            previous = item; item = item.getKey("/Next");
        }
        Require(SameRef(parent.getKey("/Last"), previous));
        return siblings;
    };
    tree.roots = walk(tree.root, -1, 0); Require(tree.nodes.size() == facts.count, 4);
    // Validate source counters rather than repairing them. Generated counters
    // were already normalized from the real native disclosure state.
    std::function<int(std::vector<int> const&)> visible = [&](std::vector<int> const& children) {
        int total = 0;
        for (int i : children) {
            auto const& node = tree.nodes[i]; int descendants = visible(node.children);
            auto count = node.object.getKey("/Count");
            if (!node.children.empty()) {
                Require(count.isInteger() && count.getIntValue() == (node.open ? descendants : -descendants));
            } else Require(count.isNull() || (count.isInteger() && count.getIntValue() == 0));
            total += 1 + (node.open ? descendants : 0);
        }
        return total;
    };
    int total = visible(tree.roots); auto count = tree.root.getKey("/Count");
    Require((total == 0 && count.isNull()) || (count.isInteger() && count.getIntValue() == total));
    Require(!pdf.anyWarnings()); return tree;
}
// Only the actual selected scalar/direct payload is transferred. Unknown refs
// in new SE/AA/custom payloads refuse; shallowCopy alone would import ownership
// of a foreign graph, including pages/fonts. No copyForeignObject is used.
Object DirectPayload(Object object, unsigned depth, size_t& budget) {
    Require(budget > 0 && depth <= 32, 2); --budget;
    Require(!object.isIndirect() && !object.isStream());
    if (object.isDictionary()) {
        Object result = Object::newDictionary();
        for (auto const& key : object.getKeys()) result.replaceKey(key, DirectPayload(object.getKey(key), depth + 1, budget));
        return result;
    }
    if (object.isArray()) {
        Object result = Object::newArray();
        for (auto value : object.getArrayAsVector()) result.appendItem(DirectPayload(value, depth + 1, budget));
        return result;
    }
    Require(object.isNull() || object.isBool() || object.isNumber() || object.isName() || object.isString());
    return object.shallowCopy();
}
void NonOutlineProof(QPDF& original, QPDF& final) {
    Exact proof; auto a = original.getRoot(), b = final.getRoot();
    Require(a.isIndirect() && b.isIndirect(), 4);
    proof.forward[a.getObjGen()] = b.getObjGen(); proof.reverse[b.getObjGen()] = a.getObjGen();
    auto keys = a.getKeys(), other = b.getKeys(); keys.erase("/Outlines"); other.erase("/Outlines");
    Require(keys == other, 4);
    for (auto const& key : keys) proof.compare(a.getKey(key), b.getKey(key));
    // Serialization bookkeeping is not document payload. Every other trailer
    // key (including Info/custom/security keys) retains full graph semantics.
    auto trailerKeys = original.getTrailer().getKeys(), finalKeys = final.getTrailer().getKeys();
    for (auto const& key : {"/Root", "/Size", "/ID", "/Prev", "/XRefStm"}) {
        trailerKeys.erase(key); finalKeys.erase(key);
    }
    auto stripXrefFields = [](Object trailer, std::set<std::string>& keys) {
        if (trailer.getKey("/Type").isNameAndEquals("/XRef"))
            for (auto const& key : {"/Type", "/W", "/Index", "/Length", "/Filter", "/DecodeParms"}) keys.erase(key);
    };
    stripXrefFields(original.getTrailer(), trailerKeys); stripXrefFields(final.getTrailer(), finalKeys);
    Require(trailerKeys == finalKeys, 4);
    for (auto const& key : trailerKeys) proof.compare(original.getTrailer().getKey(key), final.getTrailer().getKey(key));
    Require(!original.anyWarnings() && !final.anyWarnings(), 4);
}
void Relink(BoundTree& tree) {
    std::function<int(Object,std::vector<int> const&)> link = [&](Object parent, std::vector<int> const& children) {
        int visible = 0;
        if (children.empty()) { parent.removeKey("/First"); parent.removeKey("/Last"); }
        else { parent.replaceKey("/First", tree.nodes[children.front()].object); parent.replaceKey("/Last", tree.nodes[children.back()].object); }
        for (size_t i = 0; i < children.size(); ++i) {
            auto& node = tree.nodes[children[i]]; auto object = node.object;
            object.replaceKey("/Parent", parent);
            if (i) object.replaceKey("/Prev", tree.nodes[children[i-1]].object); else object.removeKey("/Prev");
            if (i + 1 < children.size()) object.replaceKey("/Next", tree.nodes[children[i+1]].object); else object.removeKey("/Next");
            int descendants = link(object, node.children);
            if (descendants) object.replaceKey("/Count", Object::newInteger(node.open ? descendants : -descendants));
            else if (object.hasKey("/Count")) object.replaceKey("/Count", Object::newInteger(0));
            visible += 1 + (node.open ? descendants : 0);
        }
        return visible;
    };
    if (!tree.root.isNull()) {
        int total = link(tree.root, tree.roots);
        if (total || tree.root.hasKey("/Count")) tree.root.replaceKey("/Count", Object::newInteger(total));
    }
}
NSData *Apply(NSData *source, NSData *candidate, NSArray<NSArray *> *beforeFacts,
    NSArray<NSArray *> *afterFacts, NSString *kind, NSString *selectedID) {
    auto beforePayload = PayloadFacts(beforeFacts), afterPayload = PayloadFacts(afterFacts);
    Require([kind isKindOfClass:NSString.class] && [selectedID isKindOfClass:NSString.class] &&
        kind.length <= 6 && selectedID.length <= 36);
    NSUUID *selectedUUID = [[NSUUID alloc] initWithUUIDString:selectedID]; Require(selectedUUID != nil);
    std::string selected(selectedUUID.UUIDString.UTF8String);
    bool add = [kind isEqualToString:@"add"], rename = [kind isEqualToString:@"rename"], remove = [kind isEqualToString:@"remove"];
    Require(add || rename || remove);
    // CG observes encryption before invoking qpdf's crypto provider. Normalize
    // validates the generated forward tree and refuses dropped title/dest/node.
    Require(source.length > 0 && source.length <= Limit && candidate.length > 0 && candidate.length <= Limit, 2);
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)source); Require(provider != nullptr, 2);
    CGPDFDocumentRef document = CGPDFDocumentCreateWithProvider(provider); CGDataProviderRelease(provider); Require(document != nullptr);
    bool encrypted = CGPDFDocumentIsEncrypted(document); CGPDFDocumentRelease(document); Require(!encrypted, 8);
    QPDF original, base; Read(original, source); Read(base, source);
    auto before = BindTree(original, beforeFacts), baseBefore = BindTree(base, beforeFacts);
    NSData *normalized = Normalize(candidate, afterPayload);
    QPDF generated; Read(generated, normalized); auto after = BindTree(generated, afterFacts);
    auto pages = QPDFPageDocumentHelper(base).getAllPages();
    Require(pages.size() == QPDFPageDocumentHelper(generated).getAllPages().size(), 4);
    std::map<std::string,int> oldIndices;
    for (size_t i = 0; i < before.ids.size(); ++i) oldIndices[before.ids[i]] = static_cast<int>(i);
    auto selectedIt = oldIndices.find(selected);
    Require(add ? selectedIt == oldIndices.end() : selectedIt != oldIndices.end(), 4);
    int selectedIndex = add ? -1 : selectedIt->second;
    auto wantedIDs = before.ids;
    if (add) wantedIDs.push_back(selected);
    if (remove) wantedIDs.erase(wantedIDs.begin() + selectedIndex);
    Require(after.ids == wantedIDs, 4);
    // The only legal topology changes are append at root or splice one node's
    // children at that node's old location. Request contributes identity only.
    for (size_t i = 0; i < after.ids.size(); ++i) {
        auto old = oldIndices.find(after.ids[i]);
        if (old == oldIndices.end()) { Require(add && after.nodes[i].parent == -1, 4); continue; }
        int j = old->second, parent = before.nodes[j].parent;
        if (remove && parent == selectedIndex) parent = before.nodes[selectedIndex].parent;
        if (remove && parent > selectedIndex) --parent;
        Require(after.nodes[i].parent == parent, 4);
        NSArray *left = beforePayload[j], *right = afterPayload[i];
        for (NSUInteger field = 0; field < 4; ++field) {
            if (rename && j == selectedIndex && field == 0) continue;
            Require([left[field] isEqual:right[field]], 4);
        }
        if (!before.nodes[j].children.empty() && !after.nodes[i].children.empty())
            Require(before.nodes[j].open == after.nodes[i].open, 4);
    }
    if (rename) Require(![beforePayload[selectedIndex][0] isEqual:afterPayload[selectedIndex][0]], 4);
    BoundTree applied; applied.root = baseBefore.root; applied.roots = after.roots; applied.ids = after.ids;
    if (applied.root.isNull() && !after.nodes.empty()) {
        Object root = Object::newDictionary(); root.replaceKey("/Type", Object::newName("/Outlines"));
        applied.root = base.makeIndirectObject(root); base.getRoot().replaceKey("/Outlines", applied.root);
    }
    for (size_t i = 0; i < after.ids.size(); ++i) {
        auto old = oldIndices.find(after.ids[i]); Object object;
        if (old != oldIndices.end()) {
            object = baseBefore.nodes[old->second].object;
            if (rename && old->second == selectedIndex) {
                auto title = after.nodes[i].object.getKey("/Title"); Require(title.isString(), 4);
                // Copy the actual byte string/encoding; no request title writer.
                object.replaceKey("/Title", title.shallowCopy());
            }
        } else {
            object = Object::newDictionary(); size_t budget = 10000;
            auto generatedObject = after.nodes[i].object;
            for (auto const& key : generatedObject.getKeys()) {
                if (key == "/Parent" || key == "/Prev" || key == "/Next" || key == "/First" || key == "/Last" || key == "/Count") continue;
                if (key == "/Dest") {
                    auto destination = generatedObject.getKey(key); Require(destination.isArray() && !destination.isIndirect());
                    Object remapped = Object::newArray();
                    NSInteger ordinal = [afterPayload[i][1] integerValue];
                    remapped.appendItem(pages[ordinal].getObjectHandle());
                    for (int offset = 1; offset < destination.getArrayNItems(); ++offset) remapped.appendItem(DirectPayload(destination.getArrayItem(offset), 0, budget));
                    object.replaceKey(key, remapped);
                } else object.replaceKey(key, DirectPayload(generatedObject.getKey(key), 0, budget));
            }
            Require(object.getKey("/Title").isString() && object.getKey("/Dest").isArray(), 4);
            object = base.makeIndirectObject(object);
        }
        applied.nodes.push_back({object, after.nodes[i].parent, after.nodes[i].children, after.nodes[i].open});
    }
    Relink(applied);
    // Prove the entire allowed outline delta against the immutable original,
    // including arbitrary retained payloads/root attributes. Only structural
    // links, affected ancestor counts and the one renamed title are excluded.
    std::set<int> changedCounts;
    if (remove) {
        int ancestor = before.nodes[selectedIndex].parent;
        while (ancestor >= 0) { changedCounts.insert(ancestor); ancestor = before.nodes[ancestor].parent; }
    }
    auto attributes = [](Object left, Object right, bool ignoreCount, bool ignoreTitle) {
        auto keys = left.getKeys(), other = right.getKeys();
        for (auto const& key : {"/Parent", "/Prev", "/Next", "/First", "/Last"}) { keys.erase(key); other.erase(key); }
        if (ignoreCount) { keys.erase("/Count"); other.erase("/Count"); }
        if (ignoreTitle) { keys.erase("/Title"); other.erase("/Title"); }
        Require(keys == other, 4); Exact proof;
        for (auto const& key : keys) proof.compare(left.getKey(key), right.getKey(key));
    };
    if (!before.root.isNull()) attributes(before.root, applied.root, add || remove, false);
    for (size_t i = 0; i < after.ids.size(); ++i) {
        auto old = oldIndices.find(after.ids[i]);
        if (old != oldIndices.end()) attributes(before.nodes[old->second].object, applied.nodes[i].object,
            changedCounts.count(old->second) != 0, rename && old->second == selectedIndex);
        else {
            // Direct payload equality plus an identity-only destination mapping;
            // candidate page contents intentionally have no adoption authority.
            auto page = [afterPayload[i][1] integerValue];
            auto generatedPages = QPDFPageDocumentHelper(generated).getAllPages();
            Exact proof;
            auto foreignPage = generatedPages[page].getObjectHandle(), originalPage = pages[page].getObjectHandle();
            proof.forward[foreignPage.getObjGen()] = originalPage.getObjGen();
            proof.reverse[originalPage.getObjGen()] = foreignPage.getObjGen();
            auto keys = after.nodes[i].object.getKeys(), other = applied.nodes[i].object.getKeys();
            for (auto const& key : {"/Parent", "/Prev", "/Next", "/First", "/Last", "/Count"}) { keys.erase(key); other.erase(key); }
            Require(keys == other, 4);
            for (auto const& key : keys) proof.compare(after.nodes[i].object.getKey(key), applied.nodes[i].object.getKey(key));
        }
    }
    // Bind the applied graph to the actual native postedit state before output;
    // verify everything outside the outline against the immutable original.
    (void)BindTree(base, afterFacts); NonOutlineProof(original, base);
    Require(!base.anyWarnings()); Bytes output;
    { QPDFWriter writer(base); writer.setOutputPipeline(&output); writer.setStreamDataMode(qpdf_s_preserve);
      writer.setContentNormalization(false); writer.setPreserveUnreferencedObjects(true); writer.write(); }
    Require(!output.value.empty() && !base.anyWarnings(), 4);
    NSData *result = [NSData dataWithBytes:output.value.data() length:output.value.size()];
    QPDF checked; Read(checked, result); (void)BindTree(checked, afterFacts);
    Exact serializedProof; serializedProof.compare(base.getRoot(), checked.getRoot());
    serializedProof.compare(base.getTrailer().getKey("/Info"), checked.getTrailer().getKey("/Info"));
    NonOutlineProof(original, checked);
    Require(!generated.anyWarnings() && !checked.anyWarnings(), 4);
    return result;
}
} // namespace OutlineLinks
NSData *LDUPdfApplyGeneratedOutlineEdits(NSData *source, NSData *candidate,
    NSArray<NSArray *> *beforePreorder, NSArray<NSArray *> *afterPreorder,
    NSString *operationKind, NSString *selectedID, NSError **error) {
    @try { try { return OutlineLinks::Apply(source, candidate, beforePreorder, afterPreorder, operationKind, selectedID); }
        catch (OutlineLinks::Refused const& failure) {
            if (error) *error = [NSError errorWithDomain:@"LDUPdf.Stage" code:failure.code userInfo:nil];
        } catch (std::bad_alloc const&) {
            if (error) *error = [NSError errorWithDomain:@"LDUPdf.Stage" code:2 userInfo:nil];
        } catch (...) {
            if (error) *error = [NSError errorWithDomain:@"LDUPdf.Stage" code:5 userInfo:nil];
        }
    } @catch (NSException *exception) {
        if (error) *error = [NSError errorWithDomain:@"LDUPdf.Stage" code:4 userInfo:nil];
    }
    return nil;
}

#if DEBUG
namespace {
NSData *TrialMetadataOnlyFullRewrite(NSData *source, NSError **error);
}

NSData *LDUPdfPerturbReaderOutlineQualification(NSData *data, NSString *mode, NSError **error) {
    using namespace OutlineLinks;
    @try { try {
        if ([mode isEqualToString:@"t079MetadataOnlyFullRewrite"]) {
            return TrialMetadataOnlyFullRewrite(data, error);
        }
        bool color = [mode isEqualToString:@"readerColorTokenLoss"];
        bool flags = [mode isEqualToString:@"readerOutlineFlagsLoss"];
        bool privateValue = [mode isEqualToString:@"readerOutlinePrivateLoss"];
        bool fitDestination = [mode isEqualToString:@"readerFitDestinationLoss"];
        bool fitOutline = [mode isEqualToString:@"readerFitOutlineLoss"];
        bool fitLink = [mode isEqualToString:@"readerFitLinkLoss"];
        Require(color || flags || privateValue || fitDestination || fitOutline || fitLink);
        Require(data.length > 0 && data.length <= Limit);
        CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
        Require(provider != nullptr);
        CGPDFDocumentRef document = CGPDFDocumentCreateWithProvider(provider);
        CGDataProviderRelease(provider); Require(document != nullptr);
        bool encrypted = CGPDFDocumentIsEncrypted(document); CGPDFDocumentRelease(document);
        Require(!encrypted);
        QPDF pdf; OutlineLinks::Read(pdf, data);
        auto serialize = [&]() -> NSData * {
            Require(!pdf.anyWarnings()); Bytes output;
            { QPDFWriter writer(pdf); writer.setOutputPipeline(&output); writer.setStreamDataMode(qpdf_s_preserve);
              writer.setContentNormalization(false); writer.setPreserveUnreferencedObjects(true); writer.write(); }
            Require(!output.value.empty() && !pdf.anyWarnings());
            NSData *result = [NSData dataWithBytes:output.value.data() length:output.value.size()];
            Require(![result isEqualToData:data]);
            QPDF checked; OutlineLinks::Read(checked, result);
            // Only the named in-memory mutation is allowed. Prove that the
            // returned bytes retain every other reachable object and raw stream.
            Exact serializationProof;
            serializationProof.compare(pdf.getRoot(), checked.getRoot());
            serializationProof.compare(pdf.getTrailer().getKey("/Info"), checked.getTrailer().getKey("/Info"));
            Require(!checked.anyWarnings()); return result;
        };
        auto nodes = [](QPDF& graph) {
            auto root = graph.getRoot().getKey("/Outlines");
            Require(root.isDictionary() && root.isIndirect());
            std::set<QPDFObjGen> seen{root.getObjGen()}; std::vector<Object> result;
            std::function<void(Object,unsigned)> walk = [&](Object node, unsigned depth) {
                while (!node.isNull()) {
                    Require(depth <= 32 && result.size() < 1024 && node.isDictionary() && node.isIndirect());
                    Require(seen.insert(node.getObjGen()).second); result.push_back(node);
                    walk(node.getKey("/First"), depth + 1); node = node.getKey("/Next");
                }
            };
            walk(root.getKey("/First"), 1); Require(!result.empty()); return result;
        };
        auto before = nodes(pdf); size_t target = before.size();
        if (fitDestination || fitOutline || fitLink) {
            auto pages = QPDFPageDocumentHelper(pdf).getAllPages();
            Require(!pages.empty() && pages.size() <= 1000);
            Object destination = Object::newNull();
            for (size_t i = 0; i < before.size(); ++i) {
                auto item = before[i], dest = item.getKey("/Dest");
                if (item.hasKey("/A")) {
                    auto action = item.getKey("/A");
                    Require(!item.hasKey("/Dest") && action.isDictionary() &&
                        action.getKey("/S").isNameAndEquals("/GoTo") && !action.hasKey("/Next"));
                    dest = action.getKey("/D");
                }
                if (dest.isArray() && dest.getArrayNItems() == 2 && dest.getArrayItem(1).isNameAndEquals("/Fit")) {
                    target = i; destination = dest; break;
                }
            }
            Require(target < before.size());
            size_t pageIndex = pages.size();
            for (size_t i = 0; i < pages.size(); ++i)
                if (SameRef(destination.getArrayItem(0), pages[i].getObjectHandle())) pageIndex = i;
            Require(pageIndex < pages.size());
            if (fitDestination) {
                auto box = pages[pageIndex].getMediaBox();
                Require(box.isArray() && box.getArrayNItems() == 4);
                for (auto value : box.getArrayAsVector()) Require(value.isNumber() && std::isfinite(value.getNumericValue()));
                auto changed = Object::newArray({destination.getArrayItem(0), Object::newName("/XYZ"),
                    box.getArrayItem(0), box.getArrayItem(1), Object::newNull()});
                auto node = before[target];
                if (node.hasKey("/A")) {
                    auto original = node.getKey("/A"), action = original.shallowCopy();
                    action.replaceKey("/D", changed);
                    node.replaceKey("/A", original.isIndirect() ? pdf.makeIndirectObject(action) : action);
                } else node.replaceKey("/Dest", changed);
            } else if (fitOutline) {
                auto root = pdf.getRoot().getKey("/Outlines");
                std::map<QPDFObjGen, size_t> indices;
                for (size_t i = 0; i < before.size(); ++i) indices[before[i].getObjGen()] = i;
                std::vector<size_t> parents;
                for (auto item : before) {
                    auto parent = item.getKey("/Parent"); Require(parent.isIndirect());
                    auto found = indices.find(parent.getObjGen());
                    Require(SameRef(parent, root) || found != indices.end());
                    parents.push_back(SameRef(parent, root) ? before.size() : found->second);
                }
                // Splice the removed node's children into its former position.
                // Preorder and every retained payload stay unchanged.
                std::vector<std::vector<size_t>> children(before.size() + 1);
                for (size_t i = 0; i < before.size(); ++i) if (i != target)
                    children[parents[i] == target ? parents[target] : parents[i]].push_back(i);
                std::function<int(Object,size_t,unsigned)> link = [&](Object parent, size_t index, unsigned depth) {
                    Require(depth <= 32);
                    auto const& siblings = children[index];
                    if (siblings.empty()) { parent.removeKey("/First"); parent.removeKey("/Last"); }
                    else { parent.replaceKey("/First", before[siblings.front()]); parent.replaceKey("/Last", before[siblings.back()]); }
                    int visible = 0;
                    for (size_t j = 0; j < siblings.size(); ++j) {
                        auto i = siblings[j]; auto item = before[i];
                        auto count = item.getKey("/Count");
                        Require(count.isNull() || count.isInteger());
                        bool open = count.isInteger() && count.getIntValue() > 0;
                        item.replaceKey("/Parent", parent);
                        if (j) item.replaceKey("/Prev", before[siblings[j-1]]); else item.removeKey("/Prev");
                        if (j + 1 < siblings.size()) item.replaceKey("/Next", before[siblings[j+1]]); else item.removeKey("/Next");
                        int descendants = link(item, i, depth + 1);
                        if (descendants || item.hasKey("/Count")) item.replaceKey("/Count", Object::newInteger(open ? descendants : -descendants));
                        visible += 1 + (open ? descendants : 0);
                    }
                    return visible;
                };
                root.replaceKey("/Count", Object::newInteger(link(root, before.size(), 0)));
            } else {
                Object owner = Object::newNull(), annotations = Object::newNull(); int selected = -1;
                for (auto page : pages) {
                    auto list = page.getObjectHandle().getKey("/Annots");
                    if (list.isNull()) continue;
                    Require(list.isArray() && list.getArrayNItems() <= 1000);
                    for (int i = 0; i < list.getArrayNItems(); ++i) {
                        auto item = list.getArrayItem(i); Require(item.isDictionary());
                        if (!item.getKey("/Subtype").isNameAndEquals("/Link")) continue;
                        double width = 1; auto border = item.getKey("/Border"), bs = item.getKey("/BS");
                        Require(!item.hasKey("/AP") && !(item.hasKey("/Border") && item.hasKey("/BS")));
                        if (item.hasKey("/Border")) {
                            Require(border.isArray() && border.getArrayNItems() == 3 && border.getArrayItem(2).isNumber());
                            width = border.getArrayItem(2).getNumericValue();
                        } else if (item.hasKey("/BS")) {
                            Require(bs.isDictionary()); auto w = bs.getKey("/W");
                            Require(!bs.hasKey("/W") || w.isNumber());
                            if (bs.hasKey("/W")) width = w.getNumericValue();
                        }
                        Require(std::isfinite(width) && width >= 0);
                        if (!width) continue;
                        Require(selected == -1); selected = i; annotations = list; owner = page.getObjectHandle();
                    }
                }
                Require(selected >= 0);
                auto changed = annotations.shallowCopy(); changed.eraseItem(selected);
                owner.replaceKey("/Annots", annotations.isIndirect() ? pdf.makeIndirectObject(changed) : changed);
            }
            // CoreGraphics checks the actual returned target in the Swift
            // callsite before these bytes can reach the production verifier.
            return serialize();
        }
        for (size_t i = 0; i < before.size(); ++i) {
            auto value = before[i].getKey("/FixturePrivate");
            if (!value.isDictionary() || value.isIndirect()) continue;
            auto text = value.getKey("/Value");
            if (!text.isString() || text.isIndirect() || text.getStringValue() != "retain me") continue;
            Require(target == before.size()); target = i;
        }
        Require(target < before.size()); auto node = before[target];
        auto c = node.getKey("/C"), f = node.getKey("/F"), nested = node.getKey("/FixturePrivate");
        Require(c.isArray() && !c.isIndirect() && c.getArrayNItems() == 3);
        for (int i = 0; i < 3; ++i) Require(c.getArrayItem(i).isNumber() && !c.getArrayItem(i).isIndirect());
        Require(c.getArrayItem(2).unparse() == "0.6" && f.isInteger() && !f.isIndirect() && f.getIntValue() == 2);
        auto hiddenParent = nested.getKey("/Parent");
        Require(hiddenParent.isDictionary() && !hiddenParent.isIndirect() &&
            hiddenParent.getKey("/Value").isString() &&
            hiddenParent.getKey("/Value").getStringValue() == "private parent canary");
        if (color) c.setArrayItem(2, Object::newReal("0.6000000000000001"));
        else if (flags) node.replaceKey("/F", Object::newInteger(3));
        else hiddenParent.replaceKey("/Value", Object::newString("private Parent canary"));
        NSData *result = serialize();
        QPDF checked; OutlineLinks::Read(checked, result); auto after = nodes(checked);
        Require(after.size() == before.size()); auto actual = after[target];
        Require(actual.getKey("/C").getArrayItem(2).unparse() == (color ? "0.6000000000000001" : "0.6"));
        Require(actual.getKey("/F").isInteger() && actual.getKey("/F").getIntValue() == (flags ? 3 : 2));
        Require(actual.getKey("/FixturePrivate").getKey("/Value").isString() &&
            actual.getKey("/FixturePrivate").getKey("/Value").getStringValue() == "retain me");
        Require(actual.getKey("/FixturePrivate").getKey("/Parent").getKey("/Value").isString() &&
            actual.getKey("/FixturePrivate").getKey("/Parent").getKey("/Value").getStringValue() ==
                (privateValue ? "private Parent canary" : "private parent canary"));
        Require(!checked.anyWarnings()); return result;
    } catch (...) {
        // A control that could not mutate must never masquerade as detected loss.
        if (error) *error = [NSError errorWithDomain:@"LDUPdf.Stage" code:5 userInfo:nil];
    } } @catch (NSException *exception) {
        if (error) *error = [NSError errorWithDomain:@"LDUPdf.Stage" code:5 userInfo:nil];
    }
    return nil;
}
#endif

// T028 production DISPLAY profile. T017's editing proof and T027's grammar above
// are unchanged. Only saved Form AP graphs enter a fresh, private single page.
#include <algorithm>
namespace ReaderDisplayOnly {
using H = QPDFObjectHandle;
using OutlineLinks::Require;
constexpr size_t InputLimit = 16u * 1024u * 1024u;
std::vector<double> Numbers(H a, int count) {
    Require(a.isArray() && a.getArrayNItems() == count);
    std::vector<double> out;
    for (auto n : a.getArrayAsVector()) {
        Require(n.isNumber()); double v = n.getNumericValue();
        Require(std::isfinite(v) && std::abs(v) <= 100000); out.push_back(v);
    }
    return out;
}
std::vector<double> Rect(H a) {
    auto r = Numbers(a, 4); Require(r[2] > r[0] && r[3] > r[1]); return r;
}
H GeometryValue(H a) {
    // Numeric values only, never borrow a page/Parent/resource graph.
    if (a.isArray()) {
        std::vector<H> values;
        for (auto value : a.getArrayAsVector()) values.push_back(H::parse(value.unparseResolved()));
        return H::newArray(values);
    }
    return H::parse(a.unparseResolved());
}
class QPDF_DLL_CLASS DecodedBytes final : public Pipeline {
public:
    size_t count = 0;
    DecodedBytes() : Pipeline("reader-appearance-budget", nullptr) {}
    void write(unsigned char const *, size_t n) override {
        Require(n <= 8u * 1024u * 1024u - count, 2); count += n;
    }
    void finish() override {}
};
// Read's existing production inspector bounds the full source graph/raw streams.
// This narrower closure additionally bounds decoded AP resources, refuses cycles
// and prevents copyForeignObject from importing pages, fields or active payloads.
void AppearanceGraph(H root, size_t& budget) {
    std::set<QPDFObjGen> active, done; size_t nodes = 0;
    std::function<void(H,unsigned)> visit = [&](H h, unsigned depth) {
        Require(++nodes <= 16384 && depth <= 32, 2);
        bool indirect = h.isIndirect(); auto id = h.getObjGen();
        if (indirect) {
            Require(!active.count(id)); if (done.count(id)) return;
            active.insert(id);
        }
        if (h.isStream()) {
            DecodedBytes sink; bool attempted = false;
            Require(h.pipeStreamData(&sink, &attempted, 0, qpdf_dl_generalized, false, false));
            Require(h.getDict().getKey("/Filter").isNull() || attempted);
            Require(sink.count <= budget, 2); budget -= sink.count;
            visit(h.getDict(), depth + 1);
        } else if (h.isDictionary()) {
            auto type = h.getKey("/Type");
            Require(h.getDictAsMap().count("/OC") == 0 && h.getDictAsMap().count("/OCProperties") == 0 &&
                    !type.isNameAndEquals("/OCG") && !type.isNameAndEquals("/OCMD"), 8);
            for (auto name : {"/Page", "/Pages", "/Annot", "/Catalog", "/Action", "/Filespec"})
                Require(!type.isNameAndEquals(name));
            for (auto key : {"/FT", "/Annots", "/AcroForm", "/Parent", "/P", "/A", "/AA",
                             "/OpenAction", "/JS", "/JavaScript", "/Launch", "/URI", "/Dest",
                             "/XFA", "/EF", "/Ref", "/OPI", "/PS"}) Require(!h.hasKey(key));
            auto action = h.getKey("/S");
            for (auto name : {"/JavaScript", "/Launch", "/URI", "/GoTo", "/GoToR", "/Named",
                              "/SubmitForm", "/ImportData", "/Rendition", "/Sound", "/Movie"})
                Require(!action.isNameAndEquals(name));
            for (auto const& key : h.getKeys()) visit(h.getKey(key), depth + 1);
        } else if (h.isArray()) {
            Require(h.getArrayNItems() <= 16384, 2);
            for (auto item : h.getArrayAsVector()) visit(item, depth + 1);
        }
        if (indirect) { active.erase(id); done.insert(id); }
    };
    visit(root, 0);
}
// Closed Popups are thread metadata, never page ink. Prove actual same-page
// reciprocal ownership before visibility filtering or appearance selection.
void ClosedPopup(H a, H page, H annots) {
    auto state = a.getKey("/Open");
    Require(a.isIndirect() && state.isBool() && !state.getBoolValue());
    (void)Rect(a.getKey("/Rect"));
    auto parent = a.getKey("/Parent");
    Require(parent.isIndirect() && parent.isDictionary() && !parent.isSameObjectAs(a) &&
        !parent.getKey("/Subtype").isNameAndEquals("/Popup") &&
        parent.getKey("/Popup").isSameObjectAs(a));
    auto parentSubtype = parent.getKey("/Subtype"); bool markup = false;
    for (auto name : {"/Text", "/FreeText", "/Line", "/Square", "/Circle", "/Polygon", "/PolyLine",
                     "/Highlight", "/Underline", "/Squiggly", "/StrikeOut", "/Stamp", "/Caret", "/Ink", "/FileAttachment"})
        markup = markup || parentSubtype.isNameAndEquals(name);
    Require(markup);
    auto parentOpen = parent.getKey("/Open");
    Require(!parent.hasKey("/Open") || (parentOpen.isBool() && !parentOpen.getBoolValue()));
    size_t owners = 0;
    for (auto item : annots.getArrayAsVector()) if (item.isSameObjectAs(parent)) ++owners;
    Require(owners == 1);
    for (auto item : {a, parent}) {
        auto p = item.getKey("/P");
        Require(!item.hasKey("/P") || (p.isIndirect() && p.isSameObjectAs(page)));
    }
}
struct LinkBorder { double width; std::vector<double> color; };
LinkBorder StaticLink(H a) {
    // Missing AP only. Saved appearances always retain their exact paint path.
    Require(!a.hasKey("/AP"));
    // Unknown appearance extensions, QuadPoints, effects and transparency have
    // no independent static-border proof. Actions are retained only as inert
    // source data and are never copied into the display page.
    const std::set<std::string> keys{"/Type", "/Subtype", "/Rect", "/P", "/F", "/Border", "/BS", "/C",
        "/A", "/Dest", "/H", "/Contents", "/NM", "/M", "/StructParent"};
    for (auto const& key : a.getKeys()) Require(keys.count(key) != 0);
    Require(!a.hasKey("/Type") || a.getKey("/Type").isNameAndEquals("/Annot"));
    auto rect = Rect(a.getKey("/Rect"));
    double width = 1; // PDF 1.7: absent Border/BS defaults to solid [0 0 1].
    Require(!(a.hasKey("/Border") && a.hasKey("/BS")));
    if (a.hasKey("/Border")) {
        auto border = Numbers(a.getKey("/Border"), 3);
        Require(border[0] == 0 && border[1] == 0); width = border[2];
    } else if (a.hasKey("/BS")) {
        auto bs = a.getKey("/BS"); Require(bs.isDictionary());
        for (auto const& key : bs.getKeys()) Require(key == "/Type" || key == "/W" || key == "/S");
        Require(!bs.hasKey("/Type") || bs.getKey("/Type").isNameAndEquals("/Border"));
        Require(!bs.hasKey("/S") || bs.getKey("/S").isNameAndEquals("/S"));
        auto w = bs.getKey("/W"); Require(!bs.hasKey("/W") || w.isNumber());
        width = bs.hasKey("/W") ? w.getNumericValue() : 1;
    }
    Require(std::isfinite(width) && width >= 0 && width <= 64 &&
        width <= std::min(rect[2]-rect[0], rect[3]-rect[1]) / 2);
    std::vector<double> color{0};
    if (a.hasKey("/C")) {
        auto c = a.getKey("/C"); Require(c.isArray());
        int n = c.getArrayNItems(); Require(n == 1 || n == 3 || n == 4);
        color = Numbers(c, n);
        for (double component : color) Require(component >= 0 && component <= 1);
    }
    return {width, color};
}
// T037: fixed display-only fallback for the closed EmbeddedFile annotation
// shape. Never read/decode/copy the payload stream; only its bounded dictionary
// and declared length are examined. No annotation/FS/action reaches overlay PDF.
void StaticAttachment(H a) {
    Require(a.getKey("/Subtype").isNameAndEquals("/FileAttachment") && a.getDictAsMap().count("/AP") == 0);
    const std::set<std::string> keys{"/Type", "/Subtype", "/Rect", "/P", "/F", "/FS", "/NM", "/Contents", "/Name"};
    for (auto const& key : a.getKeys()) Require(keys.count(key) != 0);
    Require(a.getDictAsMap().count("/Name") == 0 || (!a.getKey("/Name").isIndirect() && a.getKey("/Name").isNameAndEquals("/PushPin")));
    Require(a.getDictAsMap().count("/Type") == 0 || a.getKey("/Type").isNameAndEquals("/Annot"));
    for (auto key : {"/NM", "/Contents"})
        if ((a.getDictAsMap().count(key) != 0)) Require(a.getKey(key).isString() && a.getKey(key).getStringValue().size() <= 1024);
    (void)Rect(a.getKey("/Rect"));
    auto flags = a.getKey("/F");
    Require(a.getDictAsMap().count("/F") == 0 || (flags.isInteger() && flags.getIntValue() >= 0 && flags.getIntValue() <= 1023));
    Require(flags.isNull() || !(flags.getIntValue() & (8 | 16 | 256)));
    auto fs = a.getKey("/FS"); Require(fs.isDictionary() && fs.getKey("/Type").isNameAndEquals("/Filespec"));
    for (auto const& key : fs.getKeys()) Require(key == "/Type" || key == "/F" || key == "/UF" || key == "/EF");
    for (auto name : {"/F", "/UF"}) {
        if (fs.getDictAsMap().count(name) == 0 && std::string(name) == "/UF") continue;
        auto value = fs.getKey(name); Require(value.isString());
        auto text = value.getUTF8Value();
        Require(!text.empty() && text.size() <= 255);
        NSString *decoded = [[NSString alloc] initWithBytes:text.data() length:text.size() encoding:NSUTF8StringEncoding];
        Require(decoded != nil && decoded.length > 0 && decoded.length <= 255 &&
            [decoded stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length > 0 &&
            ![decoded hasPrefix:@"."] && ![decoded hasSuffix:@"."] && ![decoded hasSuffix:@" "] &&
            [decoded rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"/\\:%"]].location == NSNotFound &&
            [decoded rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location == NSNotFound);
        for (NSUInteger i = 0; i < decoded.length; ++i) {
            auto c = [decoded characterAtIndex:i];
            Require(!(c >= 0x202a && c <= 0x202e) && !(c >= 0x2066 && c <= 0x2069));
        }
    }
    auto ef = fs.getKey("/EF"); Require(ef.isDictionary() && ef.hasKey("/F"));
    for (auto const& key : ef.getKeys()) Require(key == "/F" || key == "/UF");
    auto stream = ef.getKey("/F"); Require(stream.isStream());
    Require(ef.getDictAsMap().count("/UF") == 0 || ef.getKey("/UF").isSameObjectAs(stream));
    auto d = stream.getDict(); Require(d.getKey("/Type").isNameAndEquals("/EmbeddedFile"));
    for (auto const& key : d.getKeys()) Require(key == "/Type" || key == "/Length" || key == "/Params");
    auto params = d.getKey("/Params"); Require(params.isDictionary());
    for (auto const& key : params.getKeys()) Require(key == "/Size");
    auto size = params.getKey("/Size"), length = d.getKey("/Length");
    Require(size.isInteger() && size.getIntValue() > 0 && size.getIntValue() <= 16u * 1024u * 1024u &&
        length.isInteger() && length.getIntValue() == size.getIntValue());
}
NSDictionary *Prepare(NSData *source, NSInteger ordinal) {
    Require(source.length > 0 && source.length <= InputLimit, 2);
    // Positive encryption observation precedes qpdf's crypto provider. Never
    // unlock/decrypt/serialize protected input to fit this plaintext profile.
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)source);
    Require(provider != nullptr, 2);
    CGPDFDocumentRef cg = CGPDFDocumentCreateWithProvider(provider);
    CGDataProviderRelease(provider);
    Require(cg != nullptr);
    bool encrypted = CGPDFDocumentIsEncrypted(cg);
    size_t count = CGPDFDocumentGetNumberOfPages(cg);
    CGPDFDocumentRelease(cg);
    Require(!encrypted, 8);
    Require(count > 0 && count <= 1000 && ordinal >= 0 && static_cast<size_t>(ordinal) < count);
    QPDF pdf; OutlineLinks::Read(pdf, source);
    auto sourceRoot = pdf.getRoot();
    Require(sourceRoot.getDictAsMap().count("/OCProperties") == 0, 8);
    auto pages = QPDFPageDocumentHelper(pdf).getAllPages(); Require(pages.size() == count, 4);
    auto page = pages[ordinal].getObjectHandle();
    auto media = pages[ordinal].getAttribute("/MediaBox", false);
    auto crop = pages[ordinal].getAttribute("/CropBox", false);
    if (crop.isNull()) crop = media;
    auto m = Rect(media), c = Rect(crop);
    Require(std::min(m[2], c[2]) > std::max(m[0], c[0]) &&
            std::min(m[3], c[3]) > std::max(m[1], c[1]));
    auto rotate = pages[ordinal].getAttribute("/Rotate", false);
    Require(rotate.isNull() || (rotate.isInteger() && rotate.getIntValue() % 90 == 0 &&
            rotate.getIntValue() >= -360 && rotate.getIntValue() <= 360));
    auto unit = page.getKey("/UserUnit");
    // Other UserUnit scales have no approved independent geometry proof yet.
    Require(unit.isNull() || (unit.isNumber() && unit.getNumericValue() == 1));
    auto form = pdf.getRoot().getKey("/AcroForm");
    Require(form.isNull() || form.isDictionary());
    auto needs = form.isNull() ? H::newNull() : form.getKey("/NeedAppearances");
    Require(needs.isNull() || (needs.isBool() && !needs.getBoolValue()));

    // Bind each annotation to its actual page and array position, including
    // aliases on other pages. /NM is neither required nor consulted.
    std::set<QPDFObjGen> annotationRefs; std::vector<H> directAnnotations;
    size_t annotationCount = 0;
    for (auto owner : pages) {
        auto owningPage = owner.getObjectHandle(), annots = owningPage.getKey("/Annots");
        if (annots.isNull()) continue;
        Require(annots.isArray() && annots.getArrayNItems() <= 1000, 2);
        for (auto a : annots.getArrayAsVector()) {
            Require(++annotationCount <= 16384, 2); Require(a.isDictionary());
            // Refuse even hidden/no-AP annotations before any visibility filter.
            Require(a.getDictAsMap().count("/OC") == 0, 8);
            if (a.isIndirect()) Require(annotationRefs.insert(a.getObjGen()).second);
            else {
                Require(directAnnotations.size() < 1000, 2);
                for (auto previous : directAnnotations) Require(!a.isSameObjectAs(previous));
                directAnnotations.push_back(a);
            }
            auto p = a.getKey("/P");
            Require(p.isNull() || (p.isIndirect() && p.isSameObjectAs(owningPage)));
        }
    }
    for (auto owner : pages) {
        auto owningPage = owner.getObjectHandle(), list = owningPage.getKey("/Annots");
        if (list.isNull()) continue;
        for (auto a : list.getArrayAsVector()) {
            auto subtype = a.getKey("/Subtype"); Require(subtype.isName());
            auto flags = a.getKey("/F");
            Require(!a.hasKey("/F") || (flags.isInteger() && flags.getIntValue() >= 0 && flags.getIntValue() <= 1023));
            if (subtype.isNameAndEquals("/Popup")) ClosedPopup(a, owningPage, list);
            if (a.hasKey("/Popup")) {
                auto popup = a.getKey("/Popup");
                Require(popup.isDictionary() && popup.getKey("/Subtype").isNameAndEquals("/Popup") &&
                    popup.getKey("/Parent").isSameObjectAs(a));
                size_t matches = 0;
                for (auto item : list.getArrayAsVector()) if (item.isSameObjectAs(popup)) ++matches;
                Require(matches == 1); ClosedPopup(popup, owningPage, list);
            }
            if (subtype.isNameAndEquals("/FileAttachment") && a.getDictAsMap().count("/AP") == 0) StaticAttachment(a);
            if (subtype.isNameAndEquals("/Link") && !a.hasKey("/AP")) {
                auto f = flags.isNull() ? 0 : flags.getIntValue();
                Require(!(f & (8 | 16 | 256)));
                (void)StaticLink(a);
            }
        }
    }
    QPDF overlay; overlay.emptyPDF(); overlay.setLogger(pdf.getLogger());
    overlay.setSuppressWarnings(true); overlay.setAttemptRecovery(false);
    H xobjects = H::newDictionary(); std::string contents; size_t selected = 0; bool staticPaint = false;
    std::vector<H> sourceAppearances;
    size_t decodedBudget = 32u * 1024u * 1024u;
    auto annots = page.getKey("/Annots");
    // ISO 32000-1 Table 165: Invisible suppresses unknown types without a
    // handler, not standard annotations. This list adds no action handler:
    // admitted appearances still use only the existing exact Form paint path.
    static const std::set<std::string> standardAnnotationTypes{
        "/Text", "/Link", "/FreeText", "/Line", "/Square", "/Circle", "/Polygon", "/PolyLine",
        "/Highlight", "/Underline", "/Squiggly", "/StrikeOut", "/Stamp", "/Caret", "/Ink",
        "/Popup", "/FileAttachment", "/Sound", "/Movie", "/Widget", "/Screen", "/PrinterMark",
        "/TrapNet", "/Watermark", "/3D", "/Redact"};
    if (!annots.isNull()) for (auto a : annots.getArrayAsVector()) {
        auto f = a.getKey("/F");
        Require(f.isNull() || (f.isInteger() && f.getIntValue() >= 0 && f.getIntValue() <= 1023));
        auto flags = f.isNull() ? 0 : f.getIntValue();
        auto subtype = a.getKey("/Subtype"); Require(subtype.isName());
        if ((flags & (2 | 32)) || ((flags & 1) && !standardAnnotationTypes.count(subtype.getName()))) continue;
        if (subtype.isNameAndEquals("/Popup")) continue; // Proven closed above.
        if (subtype.isNameAndEquals("/Link") && !a.hasKey("/AP")) {
            auto border = StaticLink(a);
            if (border.width == 0) continue;
            auto r = Rect(a.getKey("/Rect"));
            auto number = [](double n) { return H::newReal(n, 12).unparse(); };
            contents += "q\n";
            for (double component : border.color) contents += number(component) + " ";
            contents += border.color.size() == 1 ? "G\n" : border.color.size() == 3 ? "RG\n" : "K\n";
            // The independently calibrated stroke is centered on Rect's edges.
            // This is static display content, with no annotation/action graph.
            contents += number(border.width) + " w\n0 j\n[] 0 d\n" +
                number(r[0]) + " " + number(r[1]) + " " +
                number(r[2]-r[0]) + " " + number(r[3]-r[1]) + " re S\nQ\n";
            staticPaint = true; continue;
        }
        if (subtype.isNameAndEquals("/FileAttachment") && a.getDictAsMap().count("/AP") == 0) {
            StaticAttachment(a);
            auto r = Rect(a.getKey("/Rect"));
            Require(r[0] >= c[0] && r[1] >= c[1] && r[2] <= c[2] && r[3] <= c[3]);
            auto number = [](double n) { return H::newReal(n, 12).unparse(); };
            const double w = r[2] - r[0], h = r[3] - r[1];
            // Fixed literal geometry/colors only. Actual Rect controls placement;
            // no filename, custom icon/style, payload or input PDF operators.
            contents += "q\n0 0 1 rg\n" + number(r[0] + w/8) + " " + number(r[1] + h/8) + " " +
                number(w*3/4) + " " + number(h*3/4) + " re f\n1 1 1 rg\n" +
                number(r[0] + w*3/8) + " " + number(r[1] + h/4) + " " + number(w/4) + " " + number(h/2) + " re f\nQ\n";
            staticPaint = true; continue;
        }
        // NoZoom/NoRotate need a viewport-specific proof, not ordinary Form placement.
        Require(!(flags & (8 | 16)));
        auto rect = Rect(a.getKey("/Rect"));
        auto ap = a.getKey("/AP"); Require(ap.isDictionary());
        auto normal = ap.getKey("/N");
        if (normal.isDictionary()) {
            Require(!normal.getKeys().empty() && normal.getKeys().size() <= 256, 2);
            for (auto const& key : normal.getKeys()) {
                auto candidate = normal.getKey(key);
                Require(candidate.isStream() && candidate.isStreamOfType("/XObject", "/Form"));
            }
            auto state = a.getKey("/AS"); Require(state.isName());
            Require(normal.hasKey(state.getName())); normal = normal.getKey(state.getName());
        }
        Require(normal.isStream() && normal.isStreamOfType("/XObject", "/Form"));
        auto d = normal.getDict(), bbox = d.getKey("/BBox"); auto b = Rect(bbox);
        auto ft = d.getKey("/FormType");
        Require(ft.isNull() || (ft.isInteger() && ft.getIntValue() == 1));
        Require(d.getKey("/Resources").isDictionary());
        // Preserve exact AP payload/resources. Unsupported compositing refuses.
        Require(!d.hasKey("/Group"));
        std::vector<double> matrix{1, 0, 0, 1, 0, 0};
        if (d.hasKey("/Matrix")) matrix = Numbers(d.getKey("/Matrix"), 6);
        // Axis-aligned or quarter-turned/reflected intrinsic transforms are
        // provable here; sheared bounds are explicitly outside this profile.
        Require((matrix[1] == 0 && matrix[2] == 0 && matrix[0] != 0 && matrix[3] != 0) ||
                (matrix[0] == 0 && matrix[3] == 0 && matrix[1] != 0 && matrix[2] != 0));
        double left = 0, bottom = 0, right = 0, top = 0; bool first = true;
        for (double x : {b[0], b[2]}) for (double y : {b[1], b[3]}) {
            double tx = matrix[0]*x + matrix[2]*y + matrix[4];
            double ty = matrix[1]*x + matrix[3]*y + matrix[5];
            Require(std::isfinite(tx) && std::isfinite(ty));
            if (first) { left = right = tx; bottom = top = ty; first = false; }
            else { left = std::min(left, tx); right = std::max(right, tx);
                   bottom = std::min(bottom, ty); top = std::max(top, ty); }
        }
        Require(right > left && top > bottom);
        double sx = (rect[2]-rect[0])/(right-left), sy = (rect[3]-rect[1])/(top-bottom);
        double dx = rect[0]-sx*left, dy = rect[1]-sy*bottom;
        for (double n : {sx, sy, dx, dy}) Require(std::isfinite(n) && std::abs(n) <= 100000);
        AppearanceGraph(normal, decodedBudget);
        std::string alias = "/readerAP" + std::to_string(selected++);
        xobjects.replaceKey(alias, overlay.copyForeignObject(normal)); sourceAppearances.push_back(normal);
        // newReal emits PDF numeric tokens; names are controlled, never input strings.
        auto number = [](double n) { return H::newReal(n, 12).unparse(); };
        contents += "q\n" + number(sx) + " 0 0 " + number(sy) + " " + number(dx) + " " + number(dy)
            + " cm\n" + alias + " Do\nQ\n";
    }
    Require(!pdf.anyWarnings());
    if (!selected && !staticPaint) return @{@"pageCount": @(count), @"overlayPDF": NSNull.null};
    H outputPage = H::newDictionary(), resources = H::newDictionary();
    outputPage.replaceKey("/Type", H::newName("/Page"));
    outputPage.replaceKey("/MediaBox", GeometryValue(media));
    outputPage.replaceKey("/CropBox", GeometryValue(crop));
    if (!rotate.isNull()) outputPage.replaceKey("/Rotate", GeometryValue(rotate));
    if (!unit.isNull()) outputPage.replaceKey("/UserUnit", GeometryValue(unit));
    resources.replaceKey("/XObject", xobjects); outputPage.replaceKey("/Resources", resources);
    outputPage.replaceKey("/Contents", overlay.newStream(contents));
    QPDFPageDocumentHelper(overlay).addPage(QPDFPageObjectHelper(outputPage), false);
    OutlineLinks::Bytes output;
    { QPDFWriter writer(overlay); writer.setOutputPipeline(&output);
      writer.setStreamDataMode(qpdf_s_preserve); writer.setContentNormalization(false); writer.write(); }
    Require(!output.value.empty() && !pdf.anyWarnings() && !overlay.anyWarnings(), 4);
    NSData *bytes = [NSData dataWithBytes:output.value.data() length:output.value.size()];
    QPDF checked; OutlineLinks::Read(checked, bytes); OutlineLinks::Exact proof;
    proof.compare(overlay.getRoot(), checked.getRoot());
    auto checkedPages = QPDFPageDocumentHelper(checked).getAllPages(); Require(checkedPages.size() == 1, 4);
    auto checkedX = checkedPages[0].getAttribute("/Resources", false).getKey("/XObject");
    OutlineLinks::Exact savedProof;
    for (size_t i = 0; i < sourceAppearances.size(); ++i)
        savedProof.compare(sourceAppearances[i], checkedX.getKey("/readerAP" + std::to_string(i)));
    Require(!pdf.anyWarnings() && !checked.anyWarnings() && !overlay.anyWarnings(), 4);
    return @{@"pageCount": @(count), @"overlayPDF": bytes};
}
} // namespace ReaderDisplayOnly
NSDictionary<NSString *, id> *LDUPdfReaderDisplayOverlay(NSData *source, NSInteger pageIndex, NSError **error) {
    @try { try { return ReaderDisplayOnly::Prepare(source, pageIndex); }
        catch (OutlineLinks::Refused const& failure) {
            if (error) *error = [NSError errorWithDomain:@"LDUPdf.Stage" code:failure.code userInfo:nil];
        } catch (std::bad_alloc const&) {
            if (error) *error = [NSError errorWithDomain:@"LDUPdf.Stage" code:2 userInfo:nil];
        } catch (...) {
            if (error) *error = [NSError errorWithDomain:@"LDUPdf.Stage" code:5 userInfo:nil];
        }
    } @catch (NSException *exception) {
        if (error) *error = [NSError errorWithDomain:@"LDUPdf.Stage" code:4 userInfo:nil];
    }
    return nil;
}

// T043 is original-graph authoring only. It never consumes a PDFKit resave and
// does not change any older operation's parser, serializer or proof policy.
namespace CommentMutation {
using H = QPDFObjectHandle;
using OutlineLinks::Require;
constexpr size_t Limit = 32u * 1024u * 1024u;
void Safe(BOOL (^point)(void)) { Require(point && point(), 3); }
class QPDF_DLL_CLASS Bytes final : public Pipeline {
public:
    std::string value;
    BOOL (^point)(void);
    explicit Bytes(BOOL (^checkpoint)(void)) : Pipeline("comment-private-memory", nullptr), point(checkpoint) {}
    void write(unsigned char const *data, size_t count) override {
        Safe(point); Require(count <= Limit - value.size(), 2);
        value.append(reinterpret_cast<char const *>(data), count);
    }
    void finish() override { Safe(point); }
};
std::string Stream(H stream, bool decoded, BOOL (^point)(void)) {
    Bytes sink(point); bool attempted = false;
    Require(stream.pipeStreamData(&sink, &attempted, 0,
        decoded ? qpdf_dl_generalized : qpdf_dl_none, false, false), 9);
    if (decoded) Require(!stream.getDict().hasKey("/Filter") || attempted, 9);
    return std::move(sink.value);
}
struct Exact {
    BOOL (^point)(void);
    std::map<QPDFObjGen, QPDFObjGen> forward, reverse;
    size_t nodes = 0, streamBudget = 64u * 1024u * 1024u;
    explicit Exact(BOOL (^checkpoint)(void)) : point(checkpoint) {}
    void compare(H a, H b, unsigned depth = 0) {
        Safe(point); Require(++nodes <= 200000 && depth <= 64, 2);
        Require(a.isIndirect() == b.isIndirect(), 9);
        if (a.isIndirect()) {
            auto found = forward.find(a.getObjGen());
            if (found != forward.end()) { Require(found->second == b.getObjGen(), 9); return; }
            Require(!reverse.count(b.getObjGen()), 9);
            forward[a.getObjGen()] = b.getObjGen(); reverse[b.getObjGen()] = a.getObjGen();
        }
        Require(a.getTypeCode() == b.getTypeCode(), 9);
        if (a.isStream()) {
            for (bool decoded : {false, true}) {
                auto left = Stream(a, decoded, point), right = Stream(b, decoded, point);
                Require(left.size() <= streamBudget, 2); streamBudget -= left.size();
                Require(right.size() <= streamBudget, 2); streamBudget -= right.size();
                Require(left == right, 9);
            }
            dict(a.getDict(), b.getDict(), depth + 1);
        } else if (a.isDictionary()) dict(a, b, depth + 1);
        else if (a.isArray()) {
            Require(a.getArrayNItems() == b.getArrayNItems(), 9);
            for (int i = 0; i < a.getArrayNItems(); ++i) compare(a.getArrayItem(i), b.getArrayItem(i), depth + 1);
        } else Require(a.unparseBinary() == b.unparseBinary(), 9);
    }
    void dict(H a, H b, unsigned depth, bool trailer = false) {
        auto keys = a.getKeys(), other = b.getKeys();
        if (trailer) { keys.erase("/Size"); other.erase("/Size"); }
        Require(keys == other, 9);
        for (auto const& key : keys) compare(a.getKey(key), b.getKey(key), depth + 1);
    }
};
struct ClassicTrailerLocation { size_t xref, trailer, startxref; };

ClassicTrailerLocation LocateClassicTrailer(const std::string& bytes, BOOL (^point)(void)) {
    const std::string marker = "\nstartxref\n";
    auto pos = bytes.rfind(marker); Require(pos != std::string::npos && bytes.size() - pos < 128, 9);
    auto number = pos + marker.size(), end = bytes.find('\n', number); Require(end != std::string::npos && end > number, 9);
    size_t offset = 0;
    for (size_t i = number; i < end; ++i) { Require(bytes[i] >= '0' && bytes[i] <= '9' && offset <= Limit / 10, 9); offset = offset * 10 + size_t(bytes[i] - '0'); }
    Require(offset < pos && bytes.compare(offset, 5, "xref\n") == 0 && bytes.substr(end) == "\n%%EOF\n", 9);
    BufferInputSource table("comment-writer-xref", bytes.substr(offset)); QPDFTokenizer lexer; size_t tokens = 0, trailerOffset = 0;
    auto next = [&]() { Safe(point); Require(++tokens <= 100000, 2); return lexer.readToken(table, "comment-writer-xref", false, 128); };
    Require(next().isWord("xref"), 9);
    while (true) {
        auto first = next(); if (first.isWord("trailer")) { trailerOffset = offset + size_t(table.getLastOffset()); break; }
        Require(first.isInteger(), 9); auto countToken = next(); Require(countToken.isInteger(), 9);
        auto text = countToken.getValue(); Require(!text.empty() && text.size() <= 5, 9); size_t count = 0;
        for (char c : text) { Require(c >= '0' && c <= '9', 9); count = count * 10 + size_t(c - '0'); }
        Require(count > 0 && count <= 20000, 2);
        for (size_t i = 0; i < count; ++i) { Require(next().isInteger() && next().isInteger(), 9); auto flag = next(); Require(flag.isWord("n") || flag.isWord("f"), 9); }
    }
    Require(trailerOffset > 0 && trailerOffset < pos, 9);
    return {offset, trailerOffset, pos};
}

void RestoreID(std::string& bytes, ClassicTrailerLocation location, H finalTrailer,
    bool hasID, const std::string& originalID) {
    Require(!finalTrailer.hasKey("/Prev") && !finalTrailer.hasKey("/XRefStm"), 9);
    if (hasID) finalTrailer.replaceKey("/ID", H::parse(originalID)); else finalTrailer.removeKey("/ID");
    auto suffix = "trailer\n" + finalTrailer.unparseResolved() + bytes.substr(location.startxref);
    Require(location.trailer + suffix.size() <= Limit, 2); bytes.replace(location.trailer, bytes.size() - location.trailer, suffix);
}
int Integer(id value, int low, int high) {
    Require([value isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)value) != CFBooleanGetTypeID());
    double n = [value doubleValue];
    Require(std::isfinite(n) && n == std::floor(n) && n >= low && n <= high);
    return static_cast<int>(n);
}
NSString *Identity(H annotation) {
    H name = annotation.getKey("/NM");
    if (!annotation.hasKey("/NM")) return nil;
    Require(name.isString()); auto utf8 = name.getUTF8Value();
    NSString *text = [[NSString alloc] initWithBytes:utf8.data() length:utf8.size() encoding:NSUTF8StringEncoding];
    Require(text != nil);
    return [[NSUUID alloc] initWithUUIDString:text].UUIDString;
}
struct Occurrence { H object, page; int pageIndex, index, flags; };

// Rebind all observed selection fields using actual QPDFObjGen and actual page
// occurrences. A caller ordinal/UUID alone never chooses an object to change.
NSData *Apply(NSData *source, NSArray<NSArray *> *selection, NSNumber *visible, BOOL (^point)(void)) {
    Safe(point); Require(source.length > 0 && source.length <= 16u * 1024u * 1024u, 2);
    Require([selection isKindOfClass:NSArray.class] && selection.count > 0 && selection.count <= 4096);
    if (visible) Require(CFGetTypeID((__bridge CFTypeRef)visible) == CFBooleanGetTypeID());
    QPDF pdf; OutlineLinks::Read(pdf, source); Safe(point);
    H trailer = pdf.getTrailer();
    // No incremental/hybrid/object-stream trailer adaptation here.
    for (auto key : {"/Prev", "/XRefStm", "/Encrypt", "/Type"}) Require(!trailer.hasKey(key));
    auto pages = QPDFPageDocumentHelper(pdf).getAllPages();
    Require(!pages.empty() && pages.size() <= 1000, 2);
    std::map<QPDFObjGen, Occurrence> inventory;
    std::map<QPDFObjGen, QPDFObjGen> annotationArrays;
    std::set<QPDFObjGen> pageRefs;
    std::set<std::string> ids;
    for (size_t p = 0; p < pages.size(); ++p) {
        Safe(point); H page = pages[p].getObjectHandle();
        Require(page.isIndirect() && pageRefs.insert(page.getObjGen()).second);
        H annots = page.getKey("/Annots"); if (!page.hasKey("/Annots")) continue;
        Require(annots.isArray() && annots.getArrayNItems() <= 1000, 2);
        if (annots.isIndirect()) Require(annotationArrays.emplace(annots.getObjGen(), page.getObjGen()).second);
        for (int i = 0; i < annots.getArrayNItems(); ++i) {
            Safe(point); H object = annots.getArrayItem(i);
            Require(object.isIndirect() && object.isDictionary());
            H f = object.getKey("/F"); int flags = 0;
            if (object.hasKey("/F")) { Require(f.isInteger() && f.getIntValue() >= 0 && f.getIntValue() <= 1023); flags = int(f.getIntValue()); }
            if (object.hasKey("/P")) {
                H owner = object.getKey("/P"); Require(owner.isIndirect() && owner.getObjGen() == page.getObjGen());
            }
            Require(inventory.emplace(object.getObjGen(), Occurrence{object, page, int(p), i, flags}).second);
            Require(inventory.size() <= 4096, 2);
            NSString *uuid = Identity(object);
            if (uuid) Require(ids.insert(uuid.UTF8String).second);
        }
    }
    std::set<QPDFObjGen> selected, affectedPages, affectedArrays;
    bool changed = false;
    for (NSArray *row in selection) {
        Safe(point); Require([row isKindOfClass:NSArray.class] && row.count == 8);
        QPDFObjGen ref(Integer(row[0], 1, 20000), Integer(row[1], 0, 65535));
        QPDFObjGen pageRef(Integer(row[2], 1, 20000), Integer(row[3], 0, 65535));
        auto found = inventory.find(ref); Require(found != inventory.end() && selected.insert(ref).second);
        auto& item = found->second;
        Require(item.page.getObjGen() == pageRef && item.pageIndex == Integer(row[4], 0, 999) &&
            item.index == Integer(row[5], 0, 999) && item.flags == Integer(row[7], 0, 1023));
        Require([row[6] isKindOfClass:NSString.class] && [Identity(item.object) isEqual:row[6]]);
        H subtype = item.object.getKey("/Subtype"); Require(subtype.isName());
        static const std::set<std::string> types{"/Text", "/FreeText", "/Highlight", "/Underline", "/Squiggly",
            "/StrikeOut", "/Ink", "/Line", "/Square", "/Circle", "/Polygon", "/PolyLine", "/Stamp"};
        Require(types.count(subtype.getName()) && (item.flags & (1 | 64 | 128 | 256 | 512)) == 0);
        for (auto key : {"/Popup", "/Parent", "/A", "/AA", "/Dest", "/FS", "/OC", "/State", "/StateModel"})
            Require(!item.object.hasKey(key));
        int next = visible ? (visible.boolValue ? item.flags & ~(2 | 32) : item.flags | 2) : item.flags;
        changed = changed || !visible || next != item.flags;
        affectedPages.insert(pageRef);
        H annots = item.page.getKey("/Annots"); if (annots.isIndirect()) affectedArrays.insert(annots.getObjGen());
    }
    Require(changed);
    // Independently close ordinary reply relationships, including cycles and
    // explicit multi-selection. A surviving child may never target a removal.
    std::map<QPDFObjGen, QPDFObjGen> parents;
    for (auto const& entry : inventory) {
        Safe(point); H object = entry.second.object;
        if (!object.hasKey("/IRT")) { Require(!object.hasKey("/RT")); continue; }
        H parent = object.getKey("/IRT"); Require(parent.isIndirect());
        auto target = inventory.find(parent.getObjGen());
        Require(target != inventory.end() && target->first != entry.first &&
            target->second.page.getObjGen() == entry.second.page.getObjGen());
        Require(!object.hasKey("/RT") || object.getKey("/RT").isNameAndEquals("/R"));
        if (!visible && !selected.count(entry.first)) Require(!selected.count(target->first));
        parents.emplace(entry.first, target->first);
    }
    for (auto const& entry : inventory) {
        std::set<QPDFObjGen> seen; auto ref = entry.first;
        while (true) {
            Safe(point); Require(seen.insert(ref).second && seen.size() <= 4096);
            auto next = parents.find(ref); if (next == parents.end()) break; ref = next->second;
        }
    }
    // Scan each live object's direct body, not only the catalog. Indirect
    // bodies are visited once through xref, so aliases cannot hide incoming
    // links or turn an unrelated array into a selected Annots exemption.
    size_t nodes = 0;
    std::function<void(H,QPDFObjGen,unsigned,bool,bool)> walk;
    walk = [&](H value, QPDFObjGen owner, unsigned depth, bool annotsItems, bool reply) {
        Safe(point); Require(++nodes <= 200000 && depth <= 64, 2);
        if (value.isIndirect()) {
            auto ref = value.getObjGen();
            if (selected.count(ref)) {
                Require(annotsItems || (reply && (visible || selected.count(owner))));
            }
            if (affectedArrays.count(ref)) {
                Require(pageRefs.count(owner) && value.isArray() && annotationArrays.at(ref) == owner && annotsItems);
            }
            return;
        }
        if (value.isDictionary()) {
            for (auto const& key : value.getKeys()) {
                bool annotationRole = depth == 0 && pageRefs.count(owner) && key == "/Annots";
                bool replyRole = depth == 0 && inventory.count(owner) && key == "/IRT";
                walk(value.getKey(key), owner, depth + 1, annotationRole, replyRole);
            }
        } else if (value.isArray()) {
            Require(value.getArrayNItems() <= 16384, 2);
            for (auto child : value.getArrayAsVector()) walk(child, owner, depth + 1, annotsItems, false);
        }
    };
    auto xref = pdf.getXRefTable();
    for (auto const& entry : xref) if (entry.second.getType() != 0) {
        Safe(point); H object = pdf.getObject(entry.first);
        // A direct shallow copy exposes the body without treating its own
        // identity as an incoming reference; descendants retain actual refs.
        if (object.isStream()) walk(object.getDict(), entry.first, 0, false, false);
        else if (object.isDictionary() || object.isArray())
            walk(object.unsafeShallowCopy(), entry.first, 0, affectedArrays.count(entry.first), false);
    }
    walk(trailer, QPDFObjGen(), 0, false, false);
    auto applyDelta = [&](QPDF& target) {
        for (auto ref : selected) {
            Safe(point); auto const& item = inventory.at(ref);
            if (visible) {
                int flags = visible.boolValue ? item.flags & ~(2 | 32) : item.flags | 2;
                if (flags != item.flags) target.getObject(ref).replaceKey("/F", H::newInteger(flags));
            }
        }
        if (!visible) for (auto pageRef : affectedPages) {
            Safe(point); H page = target.getObject(pageRef), annots = page.getKey("/Annots");
            std::vector<H> kept;
            for (auto object : annots.getArrayAsVector()) if (!selected.count(object.getObjGen())) kept.push_back(object);
            annots.setArrayFromVector(kept); // retain the original direct/indirect role
        }
    };
    // Keep a separately parsed original-derived expected graph, never handed
    // to QPDFWriter. Writer mutations cannot become their own expected values,
    // including for original objects outside the reachable catalog graph.
    QPDF expected; OutlineLinks::Read(expected, source); Safe(point);
    applyDelta(expected); applyDelta(pdf);

    // Reuse the repository's bounded qpdf classic-xref trailer technique.
    // Only this writer's own suffix is touched, never original/SDK payloads.
    H oldID = expected.getTrailer().getKey("/ID"); bool hasID = expected.getTrailer().hasKey("/ID");
    if (hasID) {
        Require(!oldID.isIndirect() && oldID.isArray() && oldID.getArrayNItems() == 2);
        for (H id : oldID.getArrayAsVector()) Require(!id.isIndirect() && id.isString());
    }
    const std::string originalID = hasID ? oldID.unparseResolved() : "";
    Safe(point); Bytes output(point); std::map<QPDFObjGen,QPDFObjGen> mapping;
    {
        QPDFWriter writer(pdf); writer.setOutputPipeline(&output); writer.setObjectStreamMode(qpdf_o_disable);
        writer.setStreamDataMode(qpdf_s_preserve); writer.setDecodeLevel(qpdf_dl_none);
        writer.setCompressStreams(false); writer.setContentNormalization(false); writer.setPreserveUnreferencedObjects(true);
        writer.write();
        for (auto const& entry : xref) if (entry.second.getType() != 0)
            mapping.emplace(entry.first, writer.getRenumberedObjGen(entry.first));
    }
    Safe(point); Require(!pdf.anyWarnings());
    std::string& bytes = output.value;
    const auto location = LocateClassicTrailer(bytes, point);
    NSData *raw = [NSData dataWithBytes:bytes.data() length:bytes.size()]; QPDF written; OutlineLinks::Read(written, raw);
    RestoreID(bytes, location, written.getTrailer(), hasID, originalID);
    NSData *result = [NSData dataWithBytes:bytes.data() length:bytes.size()]; QPDF checked; OutlineLinks::Read(checked, result);
    Exact proof(point); proof.dict(expected.getTrailer(), checked.getTrailer(), 0, true);
    auto checkedXref = checked.getXRefTable(); size_t live = 0;
    for (auto const& entry : checkedXref) if (entry.second.getType() != 0) ++live;
    Require(live == mapping.size(), 9);
    for (auto const& entry : mapping) {
        Safe(point); auto found = checkedXref.find(entry.second);
        Require(entry.second.isIndirect() && found != checkedXref.end() && found->second.getType() != 0, 9);
        proof.compare(expected.getObject(entry.first), checked.getObject(entry.second));
    }
    Safe(point); Require(!expected.anyWarnings() && !pdf.anyWarnings() && !checked.anyWarnings(), 9);
    return result;
}
} // namespace CommentMutation
NSData *LDUPdfMutateSelectedComments(NSData *source, NSArray<NSArray *> *selection, NSNumber *visible,
    BOOL (NS_NOESCAPE ^point)(void), NSError **error) {
    @try { try { return CommentMutation::Apply(source, selection, visible, point); }
        catch (OutlineLinks::Refused const& failure) {
            if (error) *error = [NSError errorWithDomain:@"LDUPdf.Stage" code:failure.code userInfo:nil];
        } catch (std::bad_alloc const&) {
            if (error) *error = [NSError errorWithDomain:@"LDUPdf.Stage" code:2 userInfo:nil];
        } catch (...) {
            if (error) *error = [NSError errorWithDomain:@"LDUPdf.Stage" code:5 userInfo:nil];
        }
    } @catch (NSException *exception) {
        if (error) *error = [NSError errorWithDomain:@"LDUPdf.Stage" code:4 userInfo:nil];
    }
    return nil;
}

namespace {
using OutlineLinks::Require;
constexpr size_t T079ByteLimit = 4096;
using PhysicalObjects = std::set<QPDFObjGen>;
struct T079SharedInfo {};
struct T079UnreachedObject {};

bool OnlyKeys(H dictionary, const std::set<std::string>& allowed) {
    if (!dictionary.isDictionary()) return false;
    for (const auto& field : dictionary.getDictAsMap()) {
        if (!allowed.count(field.first) || field.second.isNull()) return false;
    }
    return true;
}

bool PDFSpaceOnly(const std::string& text) {
    return text.find_first_not_of(" \t\r\n\f") == std::string::npos;
}

// Tokenize the exact physical extent before consulting the resolved graph.
// A dictionary cannot hide a second payload, duplicate name or null entry
// behind a qpdf normalization or an object lookup.
void T079RequireDictionaryExtent(const std::string& text) {
    using Tokenizer = QPDFTokenizer;
    BufferInputSource source("t079-dictionary-extent", text);
    Tokenizer lexer;
    lexer.allowEOF();
    std::vector<Tokenizer::Token> tokens;
    while (true) {
        auto token = lexer.readToken(source, "t079-dictionary-extent", false, T079ByteLimit);
        if (token.getType() == Tokenizer::tt_eof) break;
        Require(token.getType() != Tokenizer::tt_bad && tokens.size() < T079ByteLimit);
        tokens.push_back(std::move(token));
    }
    size_t index = 0;
    auto type = [&]() {
        return index < tokens.size() ? tokens[index].getType() : Tokenizer::tt_eof;
    };
    std::function<void(unsigned)> value = [&](unsigned depth) {
        Require(depth <= 8);
        auto kind = type();
        if (kind == Tokenizer::tt_dict_open) {
            ++index;
            std::set<std::string> keys;
            while (type() != Tokenizer::tt_dict_close) {
                Require(type() == Tokenizer::tt_name && keys.insert(tokens[index].getValue()).second);
                ++index;
                value(depth + 1);
            }
        } else if (kind == Tokenizer::tt_array_open) {
            ++index;
            while (type() != Tokenizer::tt_array_close) value(depth + 1);
        } else {
            Require(kind == Tokenizer::tt_integer || kind == Tokenizer::tt_real ||
                kind == Tokenizer::tt_name || kind == Tokenizer::tt_string);
            if (kind == Tokenizer::tt_integer && index + 2 < tokens.size() &&
                tokens[index + 1].isInteger() && tokens[index + 2].isWord("R")) index += 2;
        }
        ++index;
    };
    Require(type() == Tokenizer::tt_dict_open);
    value(0);
    Require(index == tokens.size());
}

// Reconcile the one classic table with qpdf and account for each physical byte
// range. No free slots other than object zero, comments, gaps with payloads,
// unindexed objects, or prior revisions enter this evaluation.
PhysicalObjects T079PhysicalInventory(QPDF& pdf, const std::string& bytes,
    CommentMutation::ClassicTrailerLocation location) {
    Require(bytes.size() > 9 && bytes.size() <= T079ByteLimit);
    Require(location.xref < location.trailer && location.trailer + 7 < location.startxref);
    Require(bytes.compare(0, 7, "%PDF-1.") == 0 && bytes[7] >= '0' && bytes[7] <= '7' && bytes[8] == '\n');
    size_t prefix = 9;
    if (bytes[prefix] == '%') {
        Require(bytes.find('\n', prefix) == prefix + 5);
        for (size_t i = prefix + 1; i < prefix + 5; ++i) {
            Require(static_cast<unsigned char>(bytes[i]) >= 128);
        }
        prefix += 6;
    }
    Require(bytes.find('%', prefix) == bytes.size() - 6);

    auto trailer = pdf.getTrailer();
    Require(OnlyKeys(trailer, {"/Root", "/Size", "/Info", "/ID"}));
    if (trailer.hasKey("/ID")) {
        auto id = trailer.getKey("/ID");
        Require(!id.isIndirect() && id.isArray() && id.getArrayNItems() == 2);
        for (auto value : id.getArrayAsVector()) Require(!value.isIndirect() && value.isString());
    }
    auto size = trailer.getKey("/Size");
    Require(!size.isIndirect() && size.isInteger() && size.getIntValue() >= 2 && size.getIntValue() <= 16);
    const int count = int(size.getIntValue());
    auto xref = pdf.getXRefTable();
    auto free = xref.find(QPDFObjGen(0, 65535));
    if (free != xref.end()) {
        Require(free->second.getType() == 0);
        xref.erase(free);
    }
    Require(xref.size() == size_t(count - 1));

    std::string table = "xref\n0 " + std::to_string(count) + "\n0000000000 65535 f \n";
    std::map<size_t, QPDFObjGen> offsets;
    PhysicalObjects physical;
    for (int number = 1; number < count; ++number) {
        QPDFObjGen ref(number, 0);
        auto entry = xref.find(ref);
        Require(entry != xref.end() && entry->second.getType() == 1);
        auto offset = entry->second.getOffset();
        Require(offset >= qpdf_offset_t(prefix) && offset < qpdf_offset_t(location.xref));
        Require(offsets.emplace(size_t(offset), ref).second);
        physical.insert(ref);
        auto digits = std::to_string(offset);
        table += std::string(10 - digits.size(), '0') + digits + " 00000 n \n";
    }
    Require(bytes.substr(location.xref, location.trailer - location.xref) == table);
    const auto authoredTrailerBytes = bytes.substr(location.trailer + 7, location.startxref - location.trailer - 7);
    T079RequireDictionaryExtent(authoredTrailerBytes);
    auto authoredTrailer = H::parse(&pdf, authoredTrailerBytes);
    Require(!authoredTrailer.isIndirect() && authoredTrailer.isDictionary()
        && authoredTrailer.unparseResolved() == trailer.unparseResolved());
    Require(PDFSpaceOnly(bytes.substr(prefix, offsets.begin()->first - prefix)));

    for (auto current = offsets.begin(); current != offsets.end(); ++current) {
        auto nextObject = current;
        ++nextObject;
        const size_t limit = nextObject == offsets.end() ? location.xref : nextObject->first;
        const auto ref = current->second;
        const auto header = std::to_string(ref.getObj()) + " 0 obj\n";
        const auto extent = bytes.substr(current->first, limit - current->first);
        Require(extent.compare(0, header.size(), header) == 0);
        BufferInputSource body("t079-object-extent", extent);
        body.seek(header.size(), SEEK_SET);
        QPDFTokenizer lexer;
        auto object = pdf.getObject(ref);
        auto dictionary = object.isStream() ? object.getDict() : object;
        Require(dictionary.isDictionary());
        const auto closing = object.isStream() ? "stream" : "endobj";
        size_t boundary = 0;
        for (size_t i = 0; i < extent.size(); ++i) {
            auto token = lexer.readToken(body, "t079-object-extent", false, T079ByteLimit);
            if (token.isWord(closing)) { boundary = size_t(body.getLastOffset()); break; }
            Require(token.getType() != QPDFTokenizer::tt_bad);
        }
        Require(boundary > header.size());
        const auto dictionaryBytes = extent.substr(header.size(), boundary - header.size());
        T079RequireDictionaryExtent(dictionaryBytes);
        auto parsed = H::parse(&pdf, dictionaryBytes);
        Require(!parsed.isIndirect() && parsed.isDictionary()
            && parsed.unparseResolved() == dictionary.unparseResolved());
        if (object.isStream()) {
            auto length = parsed.getKey("/Length");
            Require(!length.isIndirect() && length.isInteger());
            const auto raw = OutlineLinks::Raw(object);
            auto payloadStart = boundary + 7;
            Require(extent.compare(boundary, 7, "stream\n") == 0 && length.getIntValue() == qpdf_offset_t(raw.size()));
            Require(extent.compare(payloadStart, raw.size(), raw) == 0);
            boundary = payloadStart + raw.size();
            if (boundary < extent.size() && extent[boundary] == '\n') ++boundary;
            Require(extent.compare(boundary, 10, "endstream\n") == 0);
            boundary += 10;
            Require(extent.compare(boundary, 6, "endobj") == 0);
        }
        Require(boundary + 6 < extent.size() && PDFSpaceOnly(extent.substr(boundary + 6)));
    }
    Require(!pdf.anyWarnings());
    return physical;
}

void T079ProveExclusiveInfo(QPDF& pdf, const PhysicalObjects& physical, QPDFObjGen info) {
    size_t nodes = 0;
    std::function<void(H, unsigned)> walk = [&](H value, unsigned depth) {
        Require(++nodes <= 4096 && depth <= 16);
        if (value.isIndirect()) {
            // The only allowed incoming edge is skipped explicitly below.
            if (value.getObjGen() == info) throw T079SharedInfo{};
            Require(physical.count(value.getObjGen()));
        } else if (value.isDictionary()) {
            for (const auto& field : value.getDictAsMap()) walk(field.second, depth + 1);
        } else if (value.isArray()) {
            for (auto child : value.getArrayAsVector()) walk(child, depth + 1);
        }
    };
    for (const auto& field : pdf.getTrailer().getDictAsMap()) {
        if (field.first != "/Info") walk(field.second, 0);
    }
    // Inspect every physical object body, including Info and any object not
    // reached by Root. In each body, inspect all direct containers and check
    // every indirect edge against the same xref inventory.
    for (auto ref : physical) {
        auto object = pdf.getObject(ref);
        walk(object.isStream() ? object.getDict() : object.unsafeShallowCopy(), 0);
    }
}

bool DirectNumber(H value) { return !value.isIndirect() && value.isNumber(); }

class T079PageContent final : public H::ParserCallbacks {
public:
    explicit T079PageContent(std::set<std::string> fontNames) : fonts(std::move(fontNames)) {}

private:
    std::set<std::string> fonts;
    std::vector<H> operands;
    unsigned saveDepth = 0;
    bool text = false, fontSet = false, path = false;

    void numbers(size_t count) {
        Require(operands.size() == count);
        for (auto value : operands) Require(DirectNumber(value) && std::isfinite(value.getNumericValue()));
    }

    void handleObject(H object) override {
        Require(!object.isIndirect());
        if (!object.isOperator()) {
            Require(operands.size() < 4 && (object.isNumber() || object.isName() || object.isString()));
            operands.push_back(object);
            return;
        }
        const auto op = object.getOperatorValue();
        if (op == "q" || op == "Q") {
            Require(!text && !path);
            numbers(0);
            if (op == "q") { Require(saveDepth < 8); ++saveDepth; }
            else { Require(saveDepth > 0); --saveDepth; }
        } else if (op == "rg" || op == "RG") {
            numbers(3);
        } else if (op == "g" || op == "G") {
            numbers(1);
        } else if (op == "re") {
            Require(!text);
            numbers(4);
            path = true;
        } else if (op == "f" || op == "S") {
            Require(!text && path);
            numbers(0);
            path = false;
        } else if (op == "BT" || op == "ET") {
            Require(!path && text == (op == "ET"));
            numbers(0);
            text = op == "BT";
            fontSet = false;
        } else if (op == "Tf") {
            Require(text && operands.size() == 2 && operands[0].isName() && fonts.count(operands[0].getName())
                && DirectNumber(operands[1]) && std::isfinite(operands[1].getNumericValue())
                && operands[1].getNumericValue() > 0);
            fontSet = true;
        } else if (op == "Td") {
            Require(text);
            numbers(2);
        } else {
            Require(op == "Tj" && text && fontSet && operands.size() == 1 && operands[0].isString());
        }
        operands.clear();
    }

    void handleEOF() override {
        Require(operands.empty() && saveDepth == 0 && !text && !path);
    }
};

// Bound the carrier class by PDF roles, never metadata text, object numbers,
// page coordinates, font resource names or ID bytes from the fixtures.
PhysicalObjects T079ProvePassiveGraph(H trailer, const PhysicalObjects& physical, QPDFObjGen info) {
    auto retainedPhysical = physical;
    Require(retainedPhysical.erase(info) == 1);
    PhysicalObjects reached;
    auto role = [&](H value, const char* type, const std::set<std::string>& keys) {
        Require(value.isIndirect() && retainedPhysical.count(value.getObjGen())
            && reached.insert(value.getObjGen()).second && OnlyKeys(value, keys));
        auto typeValue = value.getKey("/Type");
        Require(!typeValue.isIndirect() && typeValue.isNameAndEquals(type));
    };
    auto root = trailer.getKey("/Root");
    role(root, "/Catalog", {"/Type", "/Pages"});
    auto pages = root.getKey("/Pages");
    role(pages, "/Pages", {"/Type", "/Count", "/Kids"});
    auto count = pages.getKey("/Count");
    auto kids = pages.getKey("/Kids");
    Require(!count.isIndirect() && count.isInteger() && count.getIntValue() == 1
        && !kids.isIndirect() && kids.isArray() && kids.getArrayNItems() == 1);
    auto page = kids.getArrayItem(0);
    role(page, "/Page", {"/Type", "/Parent", "/MediaBox", "/CropBox", "/Resources", "/Contents"});
    auto parent = page.getKey("/Parent");
    Require(parent.isIndirect() && parent.getObjGen() == pages.getObjGen());
    for (auto key : {"/MediaBox", "/CropBox"}) {
        if (!page.hasKey(key) && std::string(key) == "/CropBox") continue;
        auto box = page.getKey(key);
        Require(!box.isIndirect() && box.isArray() && box.getArrayNItems() == 4);
        for (auto number : box.getArrayAsVector())
            Require(DirectNumber(number) && std::isfinite(number.getNumericValue()));
        Require(box.getArrayItem(0).getNumericValue() < box.getArrayItem(2).getNumericValue() &&
            box.getArrayItem(1).getNumericValue() < box.getArrayItem(3).getNumericValue());
    }
    auto resources = page.getKey("/Resources");
    Require(!resources.isIndirect() && OnlyKeys(resources, {"/Font"}));
    auto fonts = resources.getKey("/Font");
    Require(!fonts.isIndirect() && fonts.isDictionary() && !fonts.getDictAsMap().empty());
    std::set<std::string> fontNames;
    for (const auto& entry : fonts.getDictAsMap()) {
        fontNames.insert(entry.first);
        auto font = entry.second;
        role(font, "/Font", {"/Type", "/Subtype", "/BaseFont", "/Encoding"});
        auto subtype = font.getKey("/Subtype"), baseFont = font.getKey("/BaseFont"), encoding = font.getKey("/Encoding");
        static const std::set<std::string> baseFonts{
            "/Courier", "/Courier-Bold", "/Courier-Oblique", "/Courier-BoldOblique",
            "/Helvetica", "/Helvetica-Bold", "/Helvetica-Oblique", "/Helvetica-BoldOblique",
            "/Times-Roman", "/Times-Bold", "/Times-Italic", "/Times-BoldItalic"
        };
        Require(!subtype.isIndirect() && subtype.isNameAndEquals("/Type1")
            && !baseFont.isIndirect() && baseFont.isName() && baseFonts.count(baseFont.getName())
            && !encoding.isIndirect() && encoding.isNameAndEquals("/WinAnsiEncoding"));
    }
    auto content = page.getKey("/Contents");
    Require(content.isIndirect() && content.isStream() && retainedPhysical.count(content.getObjGen())
        && reached.insert(content.getObjGen()).second && OnlyKeys(content.getDict(), {"/Length"}));
    T079PageContent tokens(std::move(fontNames));
    H::parseContentStream(content, &tokens);
    // Every reached member came through a typed edge from trailer Root.
    // Any other physical member would be at risk of loss with retention off.
    if (reached != retainedPhysical) throw T079UnreachedObject{};
    return reached;
}

void T079ProveRetained(QPDF& expected, QPDF& candidate, const PhysicalObjects& physical,
    const std::map<QPDFObjGen, QPDFObjGen>& mapping, bool ignoreID) {
    auto before = expected.getTrailer(), after = candidate.getTrailer();
    auto beforeFields = before.getDictAsMap(), afterFields = after.getDictAsMap();
    // Size is proved against each complete physical xref; Root is a mapped edge.
    beforeFields.erase("/Size");
    beforeFields.erase("/Info");
    afterFields.erase("/Size");
    if (ignoreID) {
        beforeFields.erase("/ID");
        afterFields.erase("/ID");
    }
    Require(beforeFields.size() == afterFields.size() && physical.size() == mapping.size());
    OutlineLinks::Exact proof;
    for (const auto& field : beforeFields) {
        auto corresponding = afterFields.find(field.first);
        Require(corresponding != afterFields.end());
        proof.compare(field.second, corresponding->second);
    }
    for (const auto& pair : mapping) {
        Require(physical.count(pair.second));
        proof.compare(expected.getObject(pair.first), candidate.getObject(pair.second));
    }
    Require(proof.forward == mapping && proof.reverse.size() == physical.size()
        && !expected.anyWarnings() && !candidate.anyWarnings());
}

NSData *T079Rewrite(NSData *source, BOOL (^checkpoint)(void), NSData **rawEvidence, NSError **error) {
    Require(source.length > 0 && source.length <= T079ByteLimit, 2);
    CommentMutation::Safe(checkpoint);
    const std::string sourceBytes(static_cast<const char *>(source.bytes), source.length);
    QPDF pdf;
    OutlineLinks::Read(pdf, source);
    auto physical = T079PhysicalInventory(pdf, sourceBytes, CommentMutation::LocateClassicTrailer(sourceBytes, checkpoint));
    auto trailer = pdf.getTrailer(), info = trailer.getKey("/Info");
    Require(info.isIndirect() && physical.count(info.getObjGen()) && OnlyKeys(info,
        {"/Title", "/Author", "/Subject", "/Keywords", "/Creator", "/Producer", "/CreationDate", "/ModDate"}));
    Require(!info.getDictAsMap().empty());
    for (const auto& field : info.getDictAsMap()) Require(!field.second.isIndirect() && field.second.isString());
    const auto infoRef = info.getObjGen();
    PhysicalObjects retained;
    try {
        T079ProveExclusiveInfo(pdf, physical, infoRef);
        retained = T079ProvePassiveGraph(trailer, physical, infoRef);
    } catch (T079SharedInfo const&) {
        if (error) *error = [NSError errorWithDomain:@"LDUPdf.Stage" code:5
            userInfo:@{NSLocalizedDescriptionKey: @"T079 Info object has another incoming reference"}];
        return nil;
    } catch (T079UnreachedObject const&) {
        if (error) *error = [NSError errorWithDomain:@"LDUPdf.Stage" code:5
            userInfo:@{NSLocalizedDescriptionKey: @"T079 non-Info physical object is outside the retained role graph"}];
        return nil;
    }

    QPDF expected;
    OutlineLinks::Read(expected, source);
    auto oldID = expected.getTrailer().getKey("/ID");
    const bool hasID = expected.getTrailer().hasKey("/ID");
    const auto originalID = hasID ? oldID.unparseResolved() : "";
    Require(!pdf.anyWarnings() && !expected.anyWarnings());

    CommentMutation::Safe(checkpoint);
    trailer.removeKey("/Info");
    // With every retained object reached from Root, the only admissible
    // omission is the independently accounted and exclusively owned Info.
    pdf.replaceObject(infoRef, H::newNull());
    CommentMutation::Bytes output(checkpoint);
    QPDFWriter writer(pdf);
    writer.setOutputPipeline(&output);
    writer.setStreamDataMode(qpdf_s_preserve);
    writer.setContentNormalization(false);
    writer.setPreserveUnreferencedObjects(false);
    writer.write();

    NSData *raw = [NSData dataWithBytes:output.value.data() length:output.value.size()];
    if (rawEvidence) *rawEvidence = raw;
    Require(!pdf.anyWarnings());
    auto& bytes = output.value;
    auto location = CommentMutation::LocateClassicTrailer(bytes, checkpoint);
    QPDF written;
    OutlineLinks::Read(written, raw);
    std::map<QPDFObjGen, QPDFObjGen> mapping;
    PhysicalObjects retainedSlots;
    for (auto ref : retained) {
        auto writtenRef = writer.getRenumberedObjGen(ref);
        Require(writtenRef.isIndirect() && retainedSlots.insert(writtenRef).second);
        mapping.emplace(ref, writtenRef);
    }
    auto rawObjects = T079PhysicalInventory(written, bytes, location);
    Require(rawObjects == retainedSlots);
    T079ProveRetained(expected, written, rawObjects, mapping, true);

    CommentMutation::RestoreID(bytes, location, written.getTrailer(), hasID, originalID);
    NSData *candidate = [NSData dataWithBytes:bytes.data() length:bytes.size()];
    QPDF checked;
    OutlineLinks::Read(checked, candidate);
    auto finalLocation = CommentMutation::LocateClassicTrailer(bytes, checkpoint);
    Require(finalLocation.xref == location.xref && finalLocation.trailer == location.trailer);
    Require(bytes.compare(0, location.trailer, static_cast<const char *>(raw.bytes), location.trailer) == 0);
    Require(bytes.substr(finalLocation.startxref) ==
        std::string(static_cast<const char *>(raw.bytes) + location.startxref, raw.length - location.startxref));
    auto finalObjects = T079PhysicalInventory(checked, bytes, finalLocation);
    T079ProveRetained(expected, checked, finalObjects, mapping, false);
    CommentMutation::Safe(checkpoint);
    return candidate;
}

#if DEBUG
NSData *TrialMetadataOnlyFullRewrite(NSData *source, NSError **error) {
    Require(NSClassFromString(@"XCTestCase") != Nil);
    NSData *raw = nil;
    NSMutableDictionary<NSString *, id> *evidence = [NSMutableDictionary dictionary];
    try {
        NSData *candidate = T079Rewrite(source, ^BOOL{ return YES; }, &raw, error);
        if (!candidate) return nil;
        evidence[@"candidate"] = candidate;
    } catch (OutlineLinks::Refused const& failure) {
        if (!raw) throw;
        evidence[@"failure"] = [NSString stringWithFormat:@"T079 final proof (stage code %ld)", (long)failure.code];
    }
    if (raw) evidence[@"raw"] = raw;
    return [NSPropertyListSerialization dataWithPropertyList:evidence format:NSPropertyListBinaryFormat_v1_0
        options:0 error:nullptr];
}
#endif
} // namespace

NSData *LDUPdfRewriteBoundedMetadata(NSData *source, BOOL (NS_NOESCAPE ^safePoint)(void), NSInteger *status) {
    @try {
        try {
            NSError *error = nil;
            NSData *result = T079Rewrite(source, safePoint, nullptr, &error);
            *status = result ? 0 : error ? error.code : 5;
            return result;
        } catch (OutlineLinks::Refused const& failure) {
            *status = failure.code;
        } catch (...) {
            *status = 5;
        }
    } @catch (NSException *exception) {
        *status = 5;
    }
    return nil;
}
