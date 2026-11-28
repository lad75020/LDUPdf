#pragma once
#import <Foundation/Foundation.h>

@class LDUPdfSDKLinkIDs;
@class LDUPdfSDKReviewObservation;
@class LDUPdfSDKReviewMetadata;
@class LDUPdfSDKInkObservation;
BOOL LDUPdfVerifyReviewFont(NSData *subset, NSArray<NSData *> *tables, NSArray<NSNumber *> *pairs,
    BOOL (^checkpoint)(void), NSInteger& code);
BOOL LDUPdfVerifyPracticalReview(NSData *bytes, NSInteger page, NSInteger index, NSString *identity,
    LDUPdfSDKReviewMetadata *metadata, BOOL (^checkpoint)(void), NSInteger& code);
BOOL LDUPdfVerifyOrdinaryReview(NSData *bytes, NSInteger page, NSInteger index, NSString *identity,
    LDUPdfSDKReviewMetadata *metadata, BOOL (^checkpoint)(void), NSInteger& code);
LDUPdfSDKInkObservation * _Nullable LDUPdfObserveSDKInkErase(NSData *source, NSData *candidate,
    NSInteger page, NSArray<NSNumber *> *indices, NSArray<NSArray<NSNumber *> *> *path, double radius,
    BOOL (^checkpoint)(void), NSInteger& code);
LDUPdfSDKReviewObservation * _Nullable LDUPdfObserveSDKReview(NSData *source, NSData *candidate,
    NSInteger page, NSString *annotationID, NSString *subtype, NSArray<NSNumber *> *bounds, LDUPdfSDKReviewMetadata * _Nullable metadata,
    BOOL (^checkpoint)(void), NSInteger& code);
// Independently reads IDs from the actual source/SDK memory using Core Graphics.
LDUPdfSDKLinkIDs * _Nullable LDUPdfObserveSDKLinkIDs(NSData *source, NSData *candidate,
    BOOL (^checkpoint)(void), NSInteger& code);

// Private, closed task payload. Constructed ONLY by the explicit NativeStage
// forwarding methods, never decoded from an arbitrary dictionary on the wire.
// Executes synchronously under RunStage's existing Process/Library/Document.
NSData * _Nullable LDUPdfAuthorSelectedContent(NSData *source, NSDictionary *intent,
    BOOL (^checkpoint)(void), NSInteger& code);
