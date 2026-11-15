#pragma once
#import <Foundation/Foundation.h>
#if DEBUG
#include <PDFium/fpdfview.h>

/// Borrowed document, ONLY inside RunStage's existing process lock/library.
/// Appends one PDFKit-generated transparent vector page as a form XObject.
/// No init/teardown, saving, annotation authoring, filesystem or form environment.
/// All acquired handles are closed before return. Codes use LDUPdf.Stage:
/// 0 success, 2 resourceLimit, 4 verificationFailed, 5 unsupportedContent.
NSInteger LDUPdfAppendSelectedAppearance(FPDF_DOCUMENT document, NSData *overlayPDF, int pageIndex);
#endif
