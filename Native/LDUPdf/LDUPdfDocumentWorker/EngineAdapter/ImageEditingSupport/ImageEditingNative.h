#pragma once
#import <Foundation/Foundation.h>
#include <PDFium/fpdfview.h>

/// Borrows the document while RunStage holds its EXISTING Process mutex/library.
/// No init, teardown, save, final path, FD or independent synchronization owner.
/// Internal packet produced only after independent CG source observation:
/// page,index,mode,beforeMatrix,sourceBytes,sourceJPEG,width,height,matrix,crop,
/// pixels (top-down opaque BGRA), jpeg (optional encoded JPEG bytes).
/// The existing RunStage owner must full-save after success; helper generates
/// the changed page BEFORE its loaded page closes. 0 success; existing Stage
/// codes 2 resourceLimit,4 verificationFailed,5 unsupported,10 revisionConflict.
NSInteger LDUPdfApplyImageEdit(FPDF_DOCUMENT document, NSDictionary *packet);
