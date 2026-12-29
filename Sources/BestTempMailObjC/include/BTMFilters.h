#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Search filters, all optional. Strings match case-insensitively; empty
/// strings are left out. The flags are NSNumber booleans, nil when unset.
@interface BTMFilters : NSObject <NSCopying>

@property (nonatomic, copy, nullable) NSString *from;
@property (nonatomic, copy, nullable) NSString *subject;
/// Anywhere in the message.
@property (nonatomic, copy, nullable) NSString *query;
@property (nonatomic, copy, nullable) NSString *to;
@property (nonatomic, copy, nullable) NSString *body;
@property (nonatomic, copy, nullable) NSString *excludeFrom;
@property (nonatomic, copy, nullable) NSString *excludeSubject;
@property (nonatomic, copy, nullable) NSString *attachmentName;
@property (nonatomic, copy, nullable) NSString *attachmentType;
@property (nonatomic, copy, nullable) NSNumber *hasAttachments;
@property (nonatomic, copy, nullable) NSNumber *hasCode;
@property (nonatomic, copy, nullable) NSNumber *hasLink;
/// ISO 8601 time, or a message id: only mail newer than it.
@property (nonatomic, copy, nullable) NSString *since;
/// ISO 8601 time: only mail older than it.
@property (nonatomic, copy, nullable) NSString *until;

/// The query pairs these filters send, as two-element arrays. Nil, with
/// `error` set, when a value is longer than 200 characters.
- (nullable NSArray<NSArray<NSString *> *> *)queryItems:(NSError **)error;

@end

NS_ASSUME_NONNULL_END
