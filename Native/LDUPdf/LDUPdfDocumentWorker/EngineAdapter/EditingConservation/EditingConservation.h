#pragma once
#import <Foundation/Foundation.h>

// T033/T034 only. Called once AFTER real public PDFium generation/full save,
// from RunStage while its existing process reservation is still held. T033's
// memory-only authoredText completes precise new-font W/TJ serialization BEFORE
// the raw conservation proof. Nil for removal/images. Original
// bytes remain immutable; no SDK handle, file path, library or mutex is owned.
NSData * _Nullable LDUPdfConserveEditing(NSData *source, NSData *generated,
    NSInteger selectedPage, bool text, NSDictionary * _Nullable authoredText,
    BOOL (^checkpoint)(void), NSInteger& code
#if DEBUG
    , NSInteger qualificationRawLoss
#endif
);
// Closed T036 entry: consumes only the actual native plan and full-save bytes.
NSData * _Nullable LDUPdfConservePresentation(NSData *source, NSData *generated,
    NSDictionary *plan, BOOL (^checkpoint)(void), NSInteger& code
#if DEBUG
    , NSInteger qualificationRawLoss
#endif
);
