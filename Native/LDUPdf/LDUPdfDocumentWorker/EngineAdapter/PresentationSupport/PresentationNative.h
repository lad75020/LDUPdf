#pragma once
#import <Foundation/Foundation.h>
#include <PDFium/fpdfview.h>

NS_ASSUME_NONNULL_BEGIN
// BORROWED document only. Caller is PDFiumQualificationJob.mm, inside its
// existing Process mutex, Library/Document and native.Call. No init, mutex,
// process, file IO or raw handle export exists here. Codes match LDUPdf.Stage:
// 2 bounds, 4 verification, 5 unsupported, 10 stale selection.
NSDictionary * _Nullable LDUPdfPresentationObjects(FPDF_DOCUMENT document, NSInteger *code);
NSInteger LDUPdfApplyPresentation(FPDF_DOCUMENT document, NSDictionary *plan, BOOL (^ _Nullable checkpoint)(void) = nil);
NS_ASSUME_NONNULL_END
