#import "BTMClient.h"
#import <CommonCrypto/CommonHMAC.h>

NSString *const BTMVersion = @"1.0.0";
NSErrorDomain const BTMErrorDomain = @"com.besttempmail.objc";
NSString *const BTMErrorStatusKey = @"BTMStatus";
NSString *const BTMErrorServerMessageKey = @"BTMServerMessage";
NSString *const BTMErrorRequestIDKey = @"BTMRequestID";
NSString *const BTMErrorRetryAfterKey = @"BTMRetryAfter";
NSString *const BTMErrorMessageIDKey = @"BTMMessageID";
NSString *const BTMSignatureHeader = @"X-BTM-Signature";
NSString *const BTMTimestampHeader = @"X-BTM-Timestamp";

static NSString *const BTMDefaultBaseURL = @"https://api.best-tempmail.com/v1";
static const NSInteger BTMMaxServerWait = 50;
static const NSTimeInterval BTMPollInterval = 2.0;
static const NSInteger BTMDefaultBackoff = 5;  // seconds, when a 429 inside a wait gives no Retry-After
static const NSInteger BTMMaxBackoff = 30;     // a longer Retry-After is a real limit: it is returned

static NSError *BTMMakeError(BTMErrorCode code, NSString *message, NSDictionary *extra) {
    NSMutableDictionary *info = [NSMutableDictionary dictionaryWithDictionary:extra ?: @{}];
    info[NSLocalizedDescriptionKey] = message;
    return [NSError errorWithDomain:BTMErrorDomain code:code userInfo:info];
}

static void BTMSet(NSError **out, NSError *e) {
    if (out) *out = e;
}

static NSString *BTMString(id obj, NSString *key) {
    if (![obj isKindOfClass:[NSDictionary class]]) return nil;
    id v = ((NSDictionary *)obj)[key];
    return [v isKindOfClass:[NSString class]] ? v : nil;
}

static BOOL BTMIsTrue(id v) {
    return [v isKindOfClass:[NSNumber class]] && [v boolValue];
}

static NSTimeInterval BTMNow(void) {
    return [NSProcessInfo processInfo].systemUptime;
}

@interface BTMClient ()
@property (nonatomic, copy, nullable) NSString *apiKey;
@property (nonatomic, strong) NSURLSession *session;
@end

@implementation BTMClient

- (instancetype)init {
    return [self initWithAPIKey:nil baseURL:BTMDefaultBaseURL requestTimeout:90];
}

- (instancetype)initWithAPIKey:(NSString *)apiKey {
    return [self initWithAPIKey:apiKey baseURL:BTMDefaultBaseURL requestTimeout:90];
}

- (instancetype)initWithAPIKey:(NSString *)apiKey baseURL:(NSString *)baseURL requestTimeout:(NSTimeInterval)requestTimeout {
    if ((self = [super init])) {
        _apiKey = apiKey.length > 0 ? [apiKey copy] : nil;
        NSString *b = baseURL;
        while ([b hasSuffix:@"/"]) b = [b substringToIndex:b.length - 1];
        _baseURL = [b copy];
        _requestTimeout = requestTimeout;
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        cfg.timeoutIntervalForRequest = requestTimeout;
        cfg.timeoutIntervalForResource = requestTimeout;
        // A nil delegate queue gives the session its own background queue, so the
        // blocking methods below can be called from any thread without deadlock.
        _session = [NSURLSession sessionWithConfiguration:cfg];
    }
    return self;
}

// The key never appears in any printed form: test output and CI logs are not private.
- (NSString *)description {
    return [NSString stringWithFormat:@"BTMClient(%@, key=%@)", _baseURL, _apiKey ? @"set" : @"none"];
}

- (NSString *)debugDescription {
    return [self description];
}

+ (NSString *)escape:(NSString *)value {
    static const char hex[] = "0123456789ABCDEF";
    NSData *d = [value dataUsingEncoding:NSUTF8StringEncoding];
    const unsigned char *bytes = d.bytes;
    NSMutableString *out = [NSMutableString stringWithCapacity:d.length * 3];
    for (NSUInteger i = 0; i < d.length; i++) {
        unsigned char b = bytes[i];
        BOOL unreserved = (b >= 'A' && b <= 'Z') || (b >= 'a' && b <= 'z') || (b >= '0' && b <= '9') ||
                          b == '-' || b == '.' || b == '_' || b == '~';
        if (unreserved) {
            [out appendFormat:@"%c", b];
        } else {
            [out appendFormat:@"%%%c%c", hex[b >> 4], hex[b & 15]];
        }
    }
    return out;
}

// ---------------------------------------------------------------------- http

- (nullable NSData *)send:(NSString *)method
                     path:(NSString *)path
                    query:(nullable NSArray<NSArray<NSString *> *> *)query
                     body:(nullable NSDictionary *)body
                    error:(NSError **)error {
    NSMutableString *url = [NSMutableString stringWithString:[_baseURL stringByAppendingString:path]];
    if (query.count > 0) {
        NSMutableArray *parts = [NSMutableArray array];
        for (NSArray<NSString *> *p in query) {
            [parts addObject:[NSString stringWithFormat:@"%@=%@", [BTMClient escape:p[0]], [BTMClient escape:p[1]]]];
        }
        [url appendFormat:@"?%@", [parts componentsJoinedByString:@"&"]];
    }
    NSURL *u = [NSURL URLWithString:url];
    if (!u) {
        BTMSet(error, BTMMakeError(BTMErrorInvalidArgument, [NSString stringWithFormat:@"best-tempmail: bad URL %@", url], nil));
        return nil;
    }
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:u
                                                       cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                   timeoutInterval:_requestTimeout];
    req.HTTPMethod = method;
    [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    [req setValue:[@"best-tempmail-objc/" stringByAppendingString:BTMVersion] forHTTPHeaderField:@"User-Agent"];
    if (_apiKey) [req setValue:_apiKey forHTTPHeaderField:@"x-api-key"];
    if (body) {
        NSError *je = nil;
        NSData *payload = [NSJSONSerialization dataWithJSONObject:body options:0 error:&je];
        if (!payload) {
            BTMSet(error, BTMMakeError(BTMErrorInvalidArgument, @"best-tempmail: body is not JSON-serialisable", nil));
            return nil;
        }
        req.HTTPBody = payload;
        [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    }

    __block NSData *data = nil;
    __block NSURLResponse *response = nil;
    __block NSError *transportError = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    NSURLSessionDataTask *task = [_session dataTaskWithRequest:req
                                             completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
                                                 data = d;
                                                 response = r;
                                                 transportError = e;
                                                 dispatch_semaphore_signal(done);
                                             }];
    [task resume];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);

    if (transportError || ![response isKindOfClass:[NSHTTPURLResponse class]]) {
        NSString *why = transportError ? transportError.localizedDescription : @"no HTTP response";
        BTMSet(error, BTMMakeError(BTMErrorTransport, [NSString stringWithFormat:@"best-tempmail: %@ %@: %@", method, path, why], nil));
        return nil;
    }
    NSHTTPURLResponse *res = (NSHTTPURLResponse *)response;
    NSInteger status = res.statusCode;
    if (status < 200 || status > 299) {
        NSData *bodyData = data ?: [NSData data];
        NSString *raw = [[NSString alloc] initWithData:bodyData encoding:NSUTF8StringEncoding] ?: @"";
        id p = [NSJSONSerialization JSONObjectWithData:bodyData options:0 error:nil];
        NSString *msg = BTMString(p, @"error") ?: BTMString(p, @"message");
        if (!msg) {
            msg = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (msg.length > 200) msg = [[msg substringToIndex:200] stringByAppendingString:@"..."];
        }
        NSString *rid = BTMString(p, @"request_id");
        NSString *ra = nil;
        for (id k in res.allHeaderFields) {
            NSString *name = [[k description] lowercaseString];
            if (!rid && [name isEqualToString:@"x-request-id"]) rid = [res.allHeaderFields[k] description];
            if ([name isEqualToString:@"retry-after"]) ra = [[res.allHeaderFields[k] description]
                stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        }
        NSNumber *retry = nil;
        if (ra.length > 0 && [ra rangeOfCharacterFromSet:[[NSCharacterSet decimalDigitCharacterSet] invertedSet]].location == NSNotFound) {
            retry = @([ra integerValue]);
        }
        NSString *upgrade = BTMString(p, @"upgrade");
        NSMutableString *text = [NSMutableString stringWithFormat:@"best-tempmail: %ld", (long)status];
        if (msg.length > 0) [text appendFormat:@": %@", msg];
        if (retry) [text appendFormat:@" (retry after %@s)", retry];
        if (upgrade) [text appendFormat:@" (see %@)", upgrade];
        if (rid) [text appendFormat:@" [request %@]", rid];
        NSMutableDictionary *extra = [NSMutableDictionary dictionary];
        extra[BTMErrorStatusKey] = @(status);
        extra[BTMErrorServerMessageKey] = msg ?: @"";
        if (rid) extra[BTMErrorRequestIDKey] = rid;
        if (retry) extra[BTMErrorRetryAfterKey] = retry;
        BTMSet(error, BTMMakeError(BTMErrorAPI, text, extra));
        return nil;
    }
    return data ?: [NSData data];
}

- (nullable NSDictionary *)call:(NSString *)method
                           path:(NSString *)path
                          query:(nullable NSArray<NSArray<NSString *> *> *)query
                           body:(nullable NSDictionary *)body
                          error:(NSError **)error {
    NSData *data = [self send:method path:path query:query body:body error:error];
    if (!data) return nil;
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
    if ([text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].length == 0) return @{};
    id v = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![v isKindOfClass:[NSDictionary class]]) {
        BTMSet(error, BTMMakeError(BTMErrorTransport,
                                   [NSString stringWithFormat:@"best-tempmail: %@ %@ did not return a JSON object", method, path], nil));
        return nil;
    }
    return v;
}

static BOOL BTMIsStatus(NSError *e, NSInteger status) {
    return [e.domain isEqualToString:BTMErrorDomain] && e.code == BTMErrorAPI &&
           [e.userInfo[BTMErrorStatusKey] integerValue] == status;
}

// ------------------------------------------------------------------- inboxes

- (NSDictionary *)createInboxWithUsername:(NSString *)username
                                   domain:(NSString *)domain
                          lifetimeMinutes:(NSInteger)lifetimeMinutes
                                    error:(NSError **)error {
    NSMutableDictionary *body = [NSMutableDictionary dictionary];
    if (username.length > 0) body[@"username"] = username;
    if (domain.length > 0) body[@"domain"] = domain;
    if (lifetimeMinutes > 0) body[@"lifetime_minutes"] = @(lifetimeMinutes);
    NSDictionary *j = [self call:@"POST" path:@"/inboxes" query:nil body:(body.count ? body : nil) error:error];
    if (!j) return nil;
    if (BTMString(j, @"address").length == 0) {
        BTMSet(error, BTMMakeError(BTMErrorTransport, @"best-tempmail: inbox created but the response carried no address", nil));
        return nil;
    }
    return j;
}

- (NSDictionary *)createInbox:(NSError **)error {
    return [self createInboxWithUsername:nil domain:nil lifetimeMinutes:0 error:error];
}

- (NSDictionary *)inbox:(NSString *)address error:(NSError **)error {
    return [self call:@"GET" path:[@"/inboxes/" stringByAppendingString:[BTMClient escape:address]] query:nil body:nil error:error];
}

- (BOOL)deleteInbox:(NSString *)address error:(NSError **)error {
    NSError *e = nil;
    NSDictionary *j = [self call:@"DELETE" path:[@"/inboxes/" stringByAppendingString:[BTMClient escape:address]] query:nil body:nil error:&e];
    if (j || BTMIsStatus(e, 404)) return YES;
    BTMSet(error, e);
    return NO;
}

- (NSArray<NSString *> *)domains:(NSError **)error {
    NSDictionary *j = [self call:@"GET" path:@"/domains" query:nil body:nil error:error];
    if (!j) return nil;
    NSMutableArray *out = [NSMutableArray array];
    id arr = j[@"domains"];
    if ([arr isKindOfClass:[NSArray class]]) {
        for (id d in arr) {
            if ([d isKindOfClass:[NSString class]]) [out addObject:d];
        }
    }
    return out;
}

// ------------------------------------------------------------------ messages

- (NSString *)messagesPath:(NSString *)address {
    return [NSString stringWithFormat:@"/inboxes/%@/messages", [BTMClient escape:address]];
}

- (NSDictionary *)listMessages:(NSString *)address
                       filters:(BTMFilters *)filters
                         limit:(NSNumber *)limit
                        offset:(NSNumber *)offset
                         order:(NSString *)order
                         error:(NSError **)error {
    NSMutableArray *q = [NSMutableArray array];
    if (limit) {
        if (limit.integerValue < 1 || limit.integerValue > 200) {
            BTMSet(error, BTMMakeError(BTMErrorInvalidArgument, @"best-tempmail: limit must be between 1 and 200", nil));
            return nil;
        }
        [q addObject:@[ @"limit", limit.stringValue ]];
    }
    if (offset) {
        if (offset.integerValue < 0 || offset.integerValue > 5000) {
            BTMSet(error, BTMMakeError(BTMErrorInvalidArgument, @"best-tempmail: offset must be between 0 and 5000", nil));
            return nil;
        }
        [q addObject:@[ @"offset", offset.stringValue ]];
    }
    if (order.length > 0) {
        if (![order isEqualToString:@"newest"] && ![order isEqualToString:@"oldest"]) {
            BTMSet(error, BTMMakeError(BTMErrorInvalidArgument, @"best-tempmail: order must be newest or oldest", nil));
            return nil;
        }
        [q addObject:@[ @"order", order ]];
    }
    if (filters) {
        NSArray *f = [filters queryItems:error];
        if (!f) return nil;
        [q addObjectsFromArray:f];
    }
    return [self call:@"GET" path:[self messagesPath:address] query:q body:nil error:error];
}

- (NSDictionary *)message:(NSString *)address messageID:(NSString *)messageID error:(NSError **)error {
    NSString *path = [NSString stringWithFormat:@"%@/%@", [self messagesPath:address], [BTMClient escape:messageID]];
    NSDictionary *j = [self call:@"GET" path:path query:nil body:nil error:error];
    if (!j) return nil;
    id m = j[@"message"];
    return [m isKindOfClass:[NSDictionary class]] ? m : j;
}

- (NSDictionary *)otp:(NSString *)address messageID:(NSString *)messageID error:(NSError **)error {
    NSString *path = [NSString stringWithFormat:@"%@/%@/otp", [self messagesPath:address], [BTMClient escape:messageID]];
    return [self call:@"GET" path:path query:nil body:nil error:error];
}

- (NSDictionary *)links:(NSString *)address messageID:(NSString *)messageID error:(NSError **)error {
    NSString *path = [NSString stringWithFormat:@"%@/%@/links", [self messagesPath:address], [BTMClient escape:messageID]];
    return [self call:@"GET" path:path query:nil body:nil error:error];
}

- (NSData *)attachment:(NSString *)address messageID:(NSString *)messageID index:(NSInteger)index error:(NSError **)error {
    if (index < 0) {
        BTMSet(error, BTMMakeError(BTMErrorInvalidArgument, @"best-tempmail: attachment index must not be negative", nil));
        return nil;
    }
    NSString *path = [NSString stringWithFormat:@"%@/%@/attachments/%ld", [self messagesPath:address],
                                                [BTMClient escape:messageID], (long)index];
    return [self send:@"GET" path:path query:nil body:nil error:error];
}

// --------------------------------------------------------------------- waits

// A short 429 inside a wait (for example too many waits open on one key) means
// "try again in a moment", not "give up". Longer limits are returned as errors.
// Sets *busy and returns nil after pausing when the server said it was busy.
- (nullable NSDictionary *)attempt:(NSString *)path
                             query:(NSArray *)query
                          deadline:(NSTimeInterval)deadline
                              busy:(BOOL *)busy
                             error:(NSError **)error {
    *busy = NO;
    NSError *e = nil;
    NSDictionary *j = [self call:@"GET" path:path query:query body:nil error:&e];
    if (j) return j;
    if (BTMIsStatus(e, 429)) {
        NSNumber *ra = e.userInfo[BTMErrorRetryAfterKey];
        NSInteger pause = ra ? ra.integerValue : BTMDefaultBackoff;
        if (pause <= BTMMaxBackoff) {
            NSTimeInterval left = deadline - BTMNow();
            if (left > 0) [NSThread sleepForTimeInterval:MIN(left, (NSTimeInterval)pause)];
            *busy = YES;
            return nil;
        }
    }
    BTMSet(error, e);
    return nil;
}

static NSDictionary *BTMFirstMessage(NSDictionary *page) {
    id arr = page[@"messages"];
    if (![arr isKindOfClass:[NSArray class]] || [arr count] == 0) return nil;
    id m = [arr firstObject];
    return ([m isKindOfClass:[NSDictionary class]] && BTMString(m, @"id")) ? m : nil;
}

- (NSDictionary *)waitForMessage:(NSString *)address
                         timeout:(NSTimeInterval)timeout
                         filters:(BTMFilters *)filters
                           error:(NSError **)error {
    NSMutableArray *q = [NSMutableArray array];
    if (filters) {
        NSArray *f = [filters queryItems:error];
        if (!f) return nil;
        [q addObjectsFromArray:f];
    }
    BOOL filtered = q.count > 0;
    [q addObject:@[ @"limit", @"1" ]];
    NSString *list = [self messagesPath:address];
    NSString *wait = [NSString stringWithFormat:@"/inboxes/%@/wait", [BTMClient escape:address]];
    NSTimeInterval start = BTMNow();
    NSTimeInterval deadline = start + timeout;
    BOOL busy = NO;

    NSDictionary *first = [self attempt:list query:q deadline:deadline busy:&busy error:error];
    if (!first && !busy) return nil;
    NSDictionary *m = BTMFirstMessage(first);
    if (m) return m;

    while (BTMNow() < deadline) {
        NSTimeInterval left = deadline - BTMNow();
        if (filtered) {
            [NSThread sleepForTimeInterval:MIN(MAX(left, 0), BTMPollInterval)];
            NSDictionary *page = [self attempt:list query:q deadline:deadline busy:&busy error:error];
            if (!page && !busy) return nil;
            m = BTMFirstMessage(page);
            if (m) return m;
        } else {
            NSInteger secs = (NSInteger)ceil(left);
            if (secs > BTMMaxServerWait) secs = BTMMaxServerWait;
            if (secs < 1) secs = 1;
            NSArray *wq = @[ @[ @"timeout", [NSString stringWithFormat:@"%ld", (long)secs] ] ];
            NSDictionary *w = [self attempt:wait query:wq deadline:deadline busy:&busy error:error];
            if (!w) {
                if (busy) continue;
                return nil;
            }
            if (BTMIsTrue(w[@"timed_out"])) continue;
            id msg = w[@"message"];
            if ([msg isKindOfClass:[NSDictionary class]] && BTMString(msg, @"id")) return msg;
        }
    }
    NSString *text = [NSString stringWithFormat:@"best-tempmail: no matching message arrived at %@ within %.1fs",
                                                address, BTMNow() - start];
    BTMSet(error, BTMMakeError(BTMErrorNoMessage, text, nil));
    return nil;
}

- (NSDictionary *)waitForOTP:(NSString *)address timeout:(NSTimeInterval)timeout filters:(BTMFilters *)filters error:(NSError **)error {
    NSDictionary *m = [self waitForMessage:address timeout:timeout filters:filters error:error];
    if (!m) return nil;
    return [self otp:address messageID:BTMString(m, @"id") error:error];
}

- (NSString *)waitForCode:(NSString *)address timeout:(NSTimeInterval)timeout filters:(BTMFilters *)filters error:(NSError **)error {
    NSDictionary *r = [self waitForOTP:address timeout:timeout filters:filters error:error];
    if (!r) return nil;
    NSString *code = BTMString(r, @"code");
    if (code.length > 0) return code;
    NSString *mid = BTMString(r, @"message_id");
    NSString *text = [NSString stringWithFormat:@"best-tempmail: message %@ arrived but no verification code could be extracted from it", mid ?: @"?"];
    BTMSet(error, BTMMakeError(BTMErrorExtraction, text, mid ? @{BTMErrorMessageIDKey : mid} : nil));
    return nil;
}

- (NSString *)waitForActionURL:(NSString *)address timeout:(NSTimeInterval)timeout filters:(BTMFilters *)filters error:(NSError **)error {
    NSDictionary *m = [self waitForMessage:address timeout:timeout filters:filters error:error];
    if (!m) return nil;
    NSDictionary *l = [self links:address messageID:BTMString(m, @"id") error:error];
    if (!l) return nil;
    NSString *url = BTMString(l, @"action_url");
    if (url.length > 0) return url;
    NSString *mid = BTMString(l, @"message_id");
    NSString *text = [NSString stringWithFormat:@"best-tempmail: message %@ arrived but no clear call-to-action link was found in it", mid ?: @"?"];
    BTMSet(error, BTMMakeError(BTMErrorExtraction, text, mid ? @{BTMErrorMessageIDKey : mid} : nil));
    return nil;
}

- (NSDictionary *)usage:(NSError **)error {
    return [self call:@"GET" path:@"/usage" query:nil body:nil error:error];
}

- (NSDictionary *)health:(NSError **)error {
    return [self call:@"GET" path:@"/health" query:nil body:nil error:error];
}

// -------------------------------------------------------- completion handlers

static dispatch_queue_t BTMQueue(void) {
    return dispatch_get_global_queue(QOS_CLASS_UTILITY, 0);
}

- (void)createInboxWithCompletion:(void (^)(NSDictionary<NSString *, id> *_Nullable, NSError *_Nullable))completion {
    dispatch_async(BTMQueue(), ^{
        NSError *e = nil;
        NSDictionary *r = [self createInbox:&e];
        completion(r, r ? nil : e);
    });
}

- (void)deleteInbox:(NSString *)address completion:(void (^)(NSError *_Nullable))completion {
    dispatch_async(BTMQueue(), ^{
        NSError *e = nil;
        BOOL ok = [self deleteInbox:address error:&e];
        completion(ok ? nil : e);
    });
}

- (void)waitForMessage:(NSString *)address timeout:(NSTimeInterval)timeout filters:(BTMFilters *)filters
            completion:(void (^)(NSDictionary<NSString *, id> *_Nullable, NSError *_Nullable))completion {
    BTMFilters *f = [filters copy];
    dispatch_async(BTMQueue(), ^{
        NSError *e = nil;
        NSDictionary *r = [self waitForMessage:address timeout:timeout filters:f error:&e];
        completion(r, r ? nil : e);
    });
}

- (void)waitForCode:(NSString *)address timeout:(NSTimeInterval)timeout filters:(BTMFilters *)filters
         completion:(void (^)(NSString *_Nullable, NSError *_Nullable))completion {
    BTMFilters *f = [filters copy];
    dispatch_async(BTMQueue(), ^{
        NSError *e = nil;
        NSString *r = [self waitForCode:address timeout:timeout filters:f error:&e];
        completion(r, r ? nil : e);
    });
}

- (void)waitForActionURL:(NSString *)address timeout:(NSTimeInterval)timeout filters:(BTMFilters *)filters
              completion:(void (^)(NSString *_Nullable, NSError *_Nullable))completion {
    BTMFilters *f = [filters copy];
    dispatch_async(BTMQueue(), ^{
        NSError *e = nil;
        NSString *r = [self waitForActionURL:address timeout:timeout filters:f error:&e];
        completion(r, r ? nil : e);
    });
}

// ------------------------------------------------------------------ webhooks

+ (NSDictionary *)verifyWebhookWithSecret:(NSString *)secret
                                timestamp:(NSString *)timestamp
                                signature:(NSString *)signature
                                     body:(NSData *)body
                                tolerance:(NSTimeInterval)tolerance
                                    error:(NSError **)error {
    if (secret.length == 0) {
        BTMSet(error, BTMMakeError(BTMErrorInvalidArgument, @"best-tempmail: a signing secret is required", nil));
        return nil;
    }
    if (timestamp.length == 0 || signature.length == 0) {
        BTMSet(error, BTMMakeError(BTMErrorInvalidSignature, @"best-tempmail: missing timestamp or signature", nil));
        return nil;
    }
    NSMutableData *signed_ = [[[timestamp stringByAppendingString:@"."] dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    [signed_ appendData:body ?: [NSData data]];
    NSData *keyData = [secret dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char mac[CC_SHA256_DIGEST_LENGTH];
    CCHmac(kCCHmacAlgSHA256, keyData.bytes, keyData.length, signed_.bytes, signed_.length, mac);
    NSString *expected = [[NSData dataWithBytes:mac length:CC_SHA256_DIGEST_LENGTH] base64EncodedStringWithOptions:0];
    NSRange comma = [signature rangeOfString:@","];
    NSString *provided = comma.location == NSNotFound ? signature : [signature substringFromIndex:comma.location + 1];
    provided = [provided stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    NSData *a = [expected dataUsingEncoding:NSUTF8StringEncoding];
    NSData *b = [provided dataUsingEncoding:NSUTF8StringEncoding];
    // Constant time once the lengths match.
    unsigned char diff = a.length == b.length ? 0 : 1;
    if (diff == 0) {
        const unsigned char *pa = a.bytes, *pb = b.bytes;
        for (NSUInteger i = 0; i < a.length; i++) diff |= pa[i] ^ pb[i];
    }
    if (diff != 0) {
        BTMSet(error, BTMMakeError(BTMErrorInvalidSignature, @"best-tempmail: webhook signature does not match", nil));
        return nil;
    }
    if (tolerance > 0) {
        NSString *ts = [timestamp stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (ts.length == 0 || [ts rangeOfCharacterFromSet:[[NSCharacterSet decimalDigitCharacterSet] invertedSet]].location != NSNotFound) {
            BTMSet(error, BTMMakeError(BTMErrorInvalidSignature, @"best-tempmail: timestamp is not a unix time", nil));
            return nil;
        }
        if (fabs([[NSDate date] timeIntervalSince1970] - ts.doubleValue) > tolerance) {
            BTMSet(error, BTMMakeError(BTMErrorInvalidSignature, @"best-tempmail: timestamp outside the tolerance", nil));
            return nil;
        }
    }
    id ev = [NSJSONSerialization JSONObjectWithData:body options:0 error:nil];
    if (![ev isKindOfClass:[NSDictionary class]]) {
        BTMSet(error, BTMMakeError(BTMErrorInvalidSignature, @"best-tempmail: body is not a JSON object", nil));
        return nil;
    }
    return ev;
}

@end
