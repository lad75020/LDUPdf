#pragma once
#import <Foundation/Foundation.h>
#if DEBUG
#include <PDFium/fpdfview.h>

/// Called ONLY inside RunStage's process-wide lock and initialized library.
/// Owns loaded pages/objects/text pages; borrows document. No init, save or I/O.
/// Codes: 0 success, 4 verificationFailed, 5 unsupportedContent,
/// 9 fidelityRequiresReview, 10 revisionConflict. Exceptions are contained.
NSInteger LDUPdfApplyContentEditProbe(FPDF_DOCUMENT document, NSString *mode);
#endif
