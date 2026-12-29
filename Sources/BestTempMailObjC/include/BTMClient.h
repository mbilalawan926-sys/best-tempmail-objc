#import <Foundation/Foundation.h>
#import "BTMFilters.h"

NS_ASSUME_NONNULL_BEGIN

/// The library version, sent in the User-Agent.
FOUNDATION_EXPORT NSString *const BTMVersion;

/// Every error from this library has this domain.
FOUNDATION_EXPORT NSErrorDomain const BTMErrorDomain;

typedef NS_ERROR_ENUM(BTMErrorDomain, BTMErrorCode) {
    /// The request could not be made or its answer could not be read.
    BTMErrorTransport = 1,
    /// The API answered with a non-2xx status. See the BTMError...Key entries.
    BTMErrorAPI = 2,
    /// No matching message arrived within the timeout.
    BTMErrorNoMessage = 3,
    /// A message arrived, but no code or action link could be found in it.
    BTMErrorExtraction = 4,
    /// A webhook delivery failed verification.
    BTMErrorInvalidSignature = 5,
    /// An argument was out of range.
    BTMErrorInvalidArgument = 6,
};

/// NSNumber: the HTTP status (BTMErrorAPI).
FOUNDATION_EXPORT NSString *const BTMErrorStatusKey;
/// NSString: the server's own message (BTMErrorAPI).
FOUNDATION_EXPORT NSString *const BTMErrorServerMessageKey;
/// NSString: the request id, for support (BTMErrorAPI).
FOUNDATION_EXPORT NSString *const BTMErrorRequestIDKey;
/// NSNumber: seconds, from the Retry-After header (BTMErrorAPI).
FOUNDATION_EXPORT NSString *const BTMErrorRetryAfterKey;
/// NSString: the message that was read (BTMErrorExtraction).
FOUNDATION_EXPORT NSString *const BTMErrorMessageIDKey;

/// The header that carries a webhook's signature.
FOUNDATION_EXPORT NSString *const BTMSignatureHeader;
/// The header that carries a webhook's timestamp.
FOUNDATION_EXPORT NSString *const BTMTimestampHeader;

/// Client for the best-tempmail API.
///
/// The methods ending in `error:` block the calling thread, which is what a
/// test wants; never call them on an app's main thread. The methods ending in
/// `completion:` run on a background queue and call back there; Swift sees
/// them as `async`.
@interface BTMClient : NSObject

/// The free tier: no key.
- (instancetype)init;
/// The production API with this key (nil for the free tier).
- (instancetype)initWithAPIKey:(nullable NSString *)apiKey;
/// `requestTimeout` is one HTTP request; keep it above 55 seconds, the longest a long poll holds.
- (instancetype)initWithAPIKey:(nullable NSString *)apiKey
                       baseURL:(NSString *)baseURL
                requestTimeout:(NSTimeInterval)requestTimeout NS_DESIGNATED_INITIALIZER;

@property (nonatomic, copy, readonly) NSString *baseURL;
@property (nonatomic, readonly) NSTimeInterval requestTimeout;

// ----------------------------------------------------------------- inboxes

/// Creates an inbox. `lifetimeMinutes` 0 means the plan's default.
- (nullable NSDictionary<NSString *, id> *)createInboxWithUsername:(nullable NSString *)username
                                                             domain:(nullable NSString *)domain
                                                    lifetimeMinutes:(NSInteger)lifetimeMinutes
                                                              error:(NSError **)error;
- (nullable NSDictionary<NSString *, id> *)createInbox:(NSError **)error;
- (nullable NSDictionary<NSString *, id> *)inbox:(NSString *)address error:(NSError **)error;
/// Deleting an inbox that is already gone is not an error.
- (BOOL)deleteInbox:(NSString *)address error:(NSError **)error;
- (nullable NSArray<NSString *> *)domains:(NSError **)error;

// ---------------------------------------------------------------- messages

/// Lists messages. Filters run on the server and combine with AND. `limit`
/// and `offset` are nil when unset; `order` is "newest" or "oldest".
- (nullable NSDictionary<NSString *, id> *)listMessages:(NSString *)address
                                                filters:(nullable BTMFilters *)filters
                                                  limit:(nullable NSNumber *)limit
                                                 offset:(nullable NSNumber *)offset
                                                  order:(nullable NSString *)order
                                                  error:(NSError **)error;
/// The full message: text, html, headers, attachments.
- (nullable NSDictionary<NSString *, id> *)message:(NSString *)address messageID:(NSString *)messageID error:(NSError **)error;
- (nullable NSDictionary<NSString *, id> *)otp:(NSString *)address messageID:(NSString *)messageID error:(NSError **)error;
- (nullable NSDictionary<NSString *, id> *)links:(NSString *)address messageID:(NSString *)messageID error:(NSError **)error;
- (nullable NSData *)attachment:(NSString *)address messageID:(NSString *)messageID index:(NSInteger)index error:(NSError **)error;

// ------------------------------------------------------------------- waits

/// Waits for a message. Looks at mail that ALREADY arrived first; with a
/// filter it polls the listing; the timeout is yours, across as many requests
/// as it takes; a brief "too busy" pauses and keeps waiting.
- (nullable NSDictionary<NSString *, id> *)waitForMessage:(NSString *)address
                                                  timeout:(NSTimeInterval)timeout
                                                  filters:(nullable BTMFilters *)filters
                                                    error:(NSError **)error;
- (nullable NSDictionary<NSString *, id> *)waitForOTP:(NSString *)address
                                              timeout:(NSTimeInterval)timeout
                                              filters:(nullable BTMFilters *)filters
                                                error:(NSError **)error;
/// Fails with BTMErrorExtraction rather than returning an empty code.
- (nullable NSString *)waitForCode:(NSString *)address
                           timeout:(NSTimeInterval)timeout
                           filters:(nullable BTMFilters *)filters
                             error:(NSError **)error;
- (nullable NSString *)waitForActionURL:(NSString *)address
                                timeout:(NSTimeInterval)timeout
                                filters:(nullable BTMFilters *)filters
                                  error:(NSError **)error;

- (nullable NSDictionary<NSString *, id> *)usage:(NSError **)error;
- (nullable NSDictionary<NSString *, id> *)health:(NSError **)error;

// ------------------------------------------------------- completion handlers

- (void)createInboxWithCompletion:(void (^)(NSDictionary<NSString *, id> *_Nullable inbox, NSError *_Nullable error))completion;
- (void)deleteInbox:(NSString *)address completion:(void (^)(NSError *_Nullable error))completion;
- (void)waitForMessage:(NSString *)address
               timeout:(NSTimeInterval)timeout
               filters:(nullable BTMFilters *)filters
            completion:(void (^)(NSDictionary<NSString *, id> *_Nullable message, NSError *_Nullable error))completion;
- (void)waitForCode:(NSString *)address
            timeout:(NSTimeInterval)timeout
            filters:(nullable BTMFilters *)filters
         completion:(void (^)(NSString *_Nullable code, NSError *_Nullable error))completion;
- (void)waitForActionURL:(NSString *)address
                 timeout:(NSTimeInterval)timeout
                 filters:(nullable BTMFilters *)filters
              completion:(void (^)(NSString *_Nullable url, NSError *_Nullable error))completion;

// ---------------------------------------------------------------- webhooks

/// Verifies a webhook delivery and returns the decoded event. `body` MUST be
/// the raw body exactly as received. `tolerance` 0 skips the replay check
/// (tests only); production code should pass 300.
+ (nullable NSDictionary<NSString *, id> *)verifyWebhookWithSecret:(NSString *)secret
                                                         timestamp:(nullable NSString *)timestamp
                                                         signature:(nullable NSString *)signature
                                                              body:(NSData *)body
                                                         tolerance:(NSTimeInterval)tolerance
                                                             error:(NSError **)error;

/// Percent-encodes all but unreserved characters, so @ and + survive a path.
+ (NSString *)escape:(NSString *)value;

@end

NS_ASSUME_NONNULL_END
