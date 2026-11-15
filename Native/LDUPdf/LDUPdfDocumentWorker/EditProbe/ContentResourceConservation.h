#pragma once
#import <Foundation/Foundation.h>
#if DEBUG && defined(__cplusplus)
#include <PDFium/fpdfview.h>
#include <memory>

// Operation-local, memory-only original manifest and separate load buffer.
// Under RunStage's existing Process mutex: prepareSource(original), workingInput,
// load ONE document from those retained bytes, verifyNative before mutation,
// then finish(actual full save) after the existing lifetime audit. No retained
// native handles, library initialization, file authority, I/O or RPC.
class LDUPdfContentResourceConservation final {
  public:
    static std::unique_ptr<LDUPdfContentResourceConservation> prepareSource(
        NSData *original, NSString *mode, NSInteger& code);
    // Immutable operation-owned bytes; the caller also retains them until the
    // single native Document closes. Returns original bytes for a single stream.
    NSData *workingInput(NSInteger& code);
    bool verifyNative(FPDF_DOCUMENT workingDocument, NSInteger& code);
    NSData *finish(NSData *generated, NSInteger& code);
    ~LDUPdfContentResourceConservation();
    LDUPdfContentResourceConservation(LDUPdfContentResourceConservation const&) = delete;
    LDUPdfContentResourceConservation& operator=(LDUPdfContentResourceConservation const&) = delete;
  private:
    struct Impl;
    explicit LDUPdfContentResourceConservation(std::unique_ptr<Impl>);
    std::unique_ptr<Impl> impl;
};
#endif
