#pragma once
#import <Foundation/Foundation.h>

@class LDUPdfSDKLinkIDs;
// Independently reads IDs from the actual source/SDK memory using Core Graphics.
LDUPdfSDKLinkIDs * _Nullable LDUPdfObserveSDKLinkIDs(NSData *source, NSData *candidate,
    BOOL (^checkpoint)(void), NSInteger& code);

// Private, closed task payload. Constructed ONLY by the explicit NativeStage
// forwarding methods, never decoded from an arbitrary dictionary on the wire.
// Executes synchronously under RunStage's existing Process/Library/Document.
NSData * _Nullable LDUPdfAuthorSelectedContent(NSData *source, NSDictionary *intent,
    BOOL (^checkpoint)(void), NSInteger& code);
