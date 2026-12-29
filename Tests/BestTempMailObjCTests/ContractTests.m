// Contract tests against Tests/mock_server.py (start it first):
//   python3 Tests/mock_server.py 8765 &
//   swift test
@import XCTest;
@import BestTempMailObjC;

static NSString *Mock(void) {
    NSString *m = NSProcessInfo.processInfo.environment[@"BTM_MOCK_URL"];
    return m.length ? m : @"http://127.0.0.1:8765";
}
static NSString *const Addr = @"nepu+signup@linsal.site";
static NSString *const Key = @"test-key-0000";

static NSData *HTTP(NSString *method, NSString *url, NSData *body) {
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
    req.HTTPMethod = method;
    if (body) {
        req.HTTPBody = body;
        [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    }
    __block NSData *out = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        out = d;
        dispatch_semaphore_signal(done);
    }] resume];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    return out ?: [NSData data];
}

static NSDictionary *Resp(NSInteger status, id json, NSString *text, NSDictionary *headers) {
    NSMutableDictionary *m = [NSMutableDictionary dictionaryWithObject:@(status) forKey:@"status"];
    if (json) m[@"json"] = json;
    if (text) m[@"text"] = text;
    if (headers) m[@"headers"] = headers;
    return m;
}

static NSDictionary *Route(NSString *method, NSString *suffix, NSArray *responses) {
    return @{@"method" : method, @"path_suffix" : suffix, @"responses" : responses};
}

static void Reset(NSArray *routes) {
    NSData *b = [NSJSONSerialization dataWithJSONObject:@{@"routes" : routes} options:0 error:nil];
    HTTP(@"POST", [Mock() stringByAppendingString:@"/__mock/reset"], b);
}

static NSArray<NSDictionary *> *Requests(void) {
    NSData *d = HTTP(@"GET", [Mock() stringByAppendingString:@"/__mock/requests"], nil);
    id j = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
    return [j isKindOfClass:[NSArray class]] ? j : @[];
}

static NSUInteger Waits(void) {
    NSUInteger n = 0;
    for (NSDictionary *r in Requests()) {
        if ([r[@"path"] hasSuffix:@"/wait"]) n++;
    }
    return n;
}

static NSDictionary *Summary(void) {
    return @{@"id" : @"m1", @"from" : @"Shop <no@shop.com>", @"subject" : @"Your code",
             @"date" : @"2026-12-27T10:00:00.000Z", @"has_attachments" : @NO, @"to" : Addr};
}

static NSDictionary *Listing(NSArray *msgs) {
    return Resp(200, @{@"messages" : msgs, @"has_more" : @NO, @"scanned" : @(msgs.count), @"scan_limit_reached" : @NO}, nil, nil);
}

static void Refuse(NSArray *msgs) {
    Reset(@[
        Route(@"GET", @"/wait", @[ Resp(500, nil, @"this mock refuses the long poll", nil) ]),
        Route(@"GET", @"/otp", @[ Resp(200, @{@"message_id" : @"m1", @"code" : @"482913", @"confidence" : @"high"}, nil, nil) ]),
        Route(@"GET", @"/messages", @[ Listing(msgs) ]),
    ]);
}

static NSTimeInterval Now(void) { return NSProcessInfo.processInfo.systemUptime; }

@interface ContractTests : XCTestCase
@property (nonatomic, strong) BTMClient *c;
@end

@implementation ContractTests

- (void)setUp {
    [super setUp];
    self.c = [[BTMClient alloc] initWithAPIKey:Key baseURL:[Mock() stringByAppendingString:@"/v1"] requestTimeout:90];
}

- (void)test01CreateInboxSendsNoBodyWhenNothingIsSet {
    Reset(@[ Route(@"POST", @"/inboxes", @[ Resp(201, @{@"address" : @"a@b.site"}, nil, nil) ]) ]);
    NSError *e = nil;
    XCTAssertEqualObjects([self.c createInbox:&e][@"address"], @"a@b.site");
    XCTAssertNotNil([self.c createInboxWithUsername:nil domain:@"linsal.site" lifetimeMinutes:60 error:&e]);
    NSArray *r = Requests();
    XCTAssertEqualObjects(r[0][@"body"], @"");
    NSDictionary *sent = [NSJSONSerialization JSONObjectWithData:[r[1][@"body"] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    XCTAssertEqualObjects(sent, (@{@"domain" : @"linsal.site", @"lifetime_minutes" : @60}));
}

- (void)test02PlusAddressedAddressSurvivesThePath {
    Reset(@[ Route(@"GET", @"", @[ Resp(200, @{@"address" : Addr}, nil, nil) ]) ]);
    NSError *e = nil;
    XCTAssertNotNil([self.c inbox:Addr error:&e]);
    XCTAssertEqualObjects(Requests()[0][@"raw_path"], @"/v1/inboxes/nepu%2Bsignup%40linsal.site");
}

- (void)test03Delete404IsSuccess500IsNot {
    Reset(@[ Route(@"DELETE", @"", @[ Resp(404, @{@"error" : @"gone"}, nil, nil) ]) ]);
    NSError *e = nil;
    XCTAssertTrue([self.c deleteInbox:Addr error:&e]);
    Reset(@[ Route(@"DELETE", @"", @[ Resp(500, @{@"error" : @"boom"}, nil, nil) ]) ]);
    XCTAssertFalse([self.c deleteInbox:Addr error:&e]);
    XCTAssertEqual(e.code, BTMErrorAPI);
    XCTAssertEqualObjects(e.userInfo[BTMErrorStatusKey], @500);
}

- (void)test04ListSendsEveryFilterAndNothingElse {
    Reset(@[ Route(@"GET", @"/messages", @[ Listing(@[]) ]) ]);
    BTMFilters *f = [BTMFilters new];
    f.from = @"github";
    f.subject = @"verify";
    f.query = @"confirm";
    f.to = @"+signup";
    f.body = @"click";
    f.excludeFrom = @"news";
    f.excludeSubject = @"welcome";
    f.attachmentName = @"invoice";
    f.attachmentType = @"pdf";
    f.hasAttachments = @NO;
    f.hasCode = @YES;
    f.hasLink = @NO;
    f.since = @"2026-12-27T10:00:00Z";
    f.until = @"2026-12-28T00:00:00Z";
    NSError *e = nil;
    XCTAssertNotNil([self.c listMessages:Addr filters:f limit:@20 offset:@40 order:@"oldest" error:&e]);
    NSDictionary *want = @{
        @"limit" : @"20", @"offset" : @"40", @"order" : @"oldest", @"from" : @"github", @"subject" : @"verify",
        @"q" : @"confirm", @"to" : @"+signup", @"body" : @"click", @"exclude_from" : @"news",
        @"exclude_subject" : @"welcome", @"attachment_name" : @"invoice", @"attachment_type" : @"pdf",
        @"has_attachments" : @"false", @"has_code" : @"true", @"has_link" : @"false",
        @"since" : @"2026-12-27T10:00:00Z", @"until" : @"2026-12-28T00:00:00Z",
    };
    XCTAssertEqualObjects(Requests()[0][@"query"], want);
    XCTAssertNil([self.c listMessages:Addr filters:nil limit:@0 offset:nil order:nil error:&e]);
    XCTAssertEqual(e.code, BTMErrorInvalidArgument);
    BTMFilters *empty = [BTMFilters new];
    empty.subject = @"";
    Reset(@[ Route(@"GET", @"/messages", @[ Listing(@[]) ]) ]);
    XCTAssertNotNil([self.c listMessages:Addr filters:empty limit:nil offset:nil order:nil error:&e]);
    XCTAssertEqual([Requests()[0][@"query"] count], (NSUInteger)0);
}

- (void)test05MessageReadsTheNestedMessage {
    NSDictionary *att = @{@"index" : @0, @"filename" : @"a.pdf", @"mime" : @"application/pdf",
                          @"size" : @1234, @"downloadable" : @NO, @"requires_plan" : @"pro"};
    Reset(@[ Route(@"GET", @"/m1", @[ Resp(200, @{@"success" : @YES, @"message" : @{@"id" : @"m1", @"text" : @"hi", @"attachments" : @[ att ]}}, nil, nil) ]) ]);
    NSError *e = nil;
    NSDictionary *m = [self.c message:Addr messageID:@"m1" error:&e];
    XCTAssertEqualObjects(m[@"text"], @"hi");
    XCTAssertEqualObjects(m[@"attachments"][0][@"mime"], @"application/pdf");
}

- (void)test06GuardTheMockReallyRefusesTheLongPoll {
    Refuse(@[]);
    NSError *e = nil;
    XCTAssertNil([self.c waitForMessage:Addr timeout:1 filters:nil error:&e]);
    XCTAssertEqual(e.code, BTMErrorAPI);
}

- (void)test07RegressionWaitForMessageFindsMailThatHadAlreadyArrived {
    Refuse(@[ Summary() ]);
    NSError *e = nil;
    XCTAssertEqualObjects([self.c waitForMessage:Addr timeout:5 filters:nil error:&e][@"id"], @"m1");
    XCTAssertEqual(Waits(), (NSUInteger)0);
}

- (void)test08RegressionWaitForCodeFindsMailThatHadAlreadyArrived {
    Refuse(@[ Summary() ]);
    NSError *e = nil;
    XCTAssertEqualObjects([self.c waitForCode:Addr timeout:5 filters:nil error:&e], @"482913");
    XCTAssertEqual(Waits(), (NSUInteger)0);
}

- (void)test09UnfilteredWaitLongPollsWhenTheInboxIsEmpty {
    Reset(@[ Route(@"GET", @"/wait", @[ Resp(200, @{@"message" : Summary()}, nil, nil) ]), Route(@"GET", @"/messages", @[ Listing(@[]) ]) ]);
    NSError *e = nil;
    XCTAssertEqualObjects([self.c waitForMessage:Addr timeout:5 filters:nil error:&e][@"id"], @"m1");
    NSMutableArray *w = [NSMutableArray array];
    for (NSDictionary *r in Requests()) {
        if ([r[@"path"] hasSuffix:@"/wait"]) [w addObject:r];
    }
    XCTAssertEqual(w.count, (NSUInteger)1);
    XCTAssertEqualObjects(w[0][@"query"][@"timeout"], @"5");
}

- (void)test10FilteredWaitNeverLongPolls {
    Reset(@[ Route(@"GET", @"/wait", @[ Resp(500, nil, @"no", nil) ]), Route(@"GET", @"/messages", @[ Listing(@[]), Listing(@[ Summary() ]) ]) ]);
    BTMFilters *f = [BTMFilters new];
    f.subject = @"code";
    f.hasCode = @YES;
    NSError *e = nil;
    XCTAssertEqualObjects([self.c waitForMessage:Addr timeout:10 filters:f error:&e][@"id"], @"m1");
    NSDictionary *last = [Requests() lastObject][@"query"];
    XCTAssertEqualObjects(last[@"subject"], @"code");
    XCTAssertEqualObjects(last[@"has_code"], @"true");
    XCTAssertEqualObjects(last[@"limit"], @"1");
    XCTAssertEqual(Waits(), (NSUInteger)0);
}

- (void)test11HonoursTheTimeoutAcrossSeveralLongPolls {
    Reset(@[ Route(@"GET", @"/wait", @[ Resp(200, @{@"message" : [NSNull null], @"timed_out" : @YES}, nil, nil) ]), Route(@"GET", @"/messages", @[ Listing(@[]) ]) ]);
    NSTimeInterval t = Now();
    NSError *e = nil;
    XCTAssertNil([self.c waitForMessage:Addr timeout:2.5 filters:nil error:&e]);
    XCTAssertEqual(e.code, BTMErrorNoMessage);
    XCTAssertGreaterThanOrEqual(Now() - t, 2.4);
    XCTAssertGreaterThan(Waits(), (NSUInteger)1);
}

- (void)test12WaitForCodeFailsWhenNoCodeCouldBeExtracted {
    Reset(@[ Route(@"GET", @"/otp", @[ Resp(200, @{@"message_id" : @"m1", @"code" : [NSNull null], @"confidence" : @"none"}, nil, nil) ]),
             Route(@"GET", @"/messages", @[ Listing(@[ Summary() ]) ]) ]);
    NSError *e = nil;
    XCTAssertNil([self.c waitForCode:Addr timeout:2 filters:nil error:&e]);
    XCTAssertEqual(e.code, BTMErrorExtraction);
    XCTAssertEqualObjects(e.userInfo[BTMErrorMessageIDKey], @"m1");
}

- (void)test13APIErrorCarriesStatusMessageRequestIDAndRetryAfter {
    Reset(@[ Route(@"GET", @"/usage", @[ Resp(429, @{@"error" : @"Slow down.", @"request_id" : @"req_1"}, nil, @{@"Retry-After" : @"30"}) ]) ]);
    NSError *e = nil;
    XCTAssertNil([self.c usage:&e]);
    XCTAssertEqualObjects(e.userInfo[BTMErrorStatusKey], @429);
    XCTAssertEqualObjects(e.userInfo[BTMErrorRetryAfterKey], @30);
    XCTAssertEqualObjects(e.userInfo[BTMErrorRequestIDKey], @"req_1");
    XCTAssertTrue([e.localizedDescription containsString:@"429: Slow down."]);
    Reset(@[ Route(@"GET", @"/health", @[ Resp(502, nil, @"<html>Bad Gateway</html>", @{@"X-Request-ID" : @"edge-9"}) ]) ]);
    XCTAssertNil([self.c health:&e]);
    XCTAssertTrue([e.localizedDescription containsString:@"Bad Gateway"]);
    XCTAssertEqualObjects(e.userInfo[BTMErrorRequestIDKey], @"edge-9");
}

- (void)test14SendsTheKeyKeylessSendsNoneKeyNeverPrintable {
    Reset(@[ Route(@"GET", @"/usage", @[ Resp(200, @{@"plan" : @"free"}, nil, nil) ]) ]);
    NSError *e = nil;
    XCTAssertNotNil([self.c usage:&e]);
    BTMClient *keyless = [[BTMClient alloc] initWithAPIKey:nil baseURL:[Mock() stringByAppendingString:@"/v1"] requestTimeout:90];
    XCTAssertNotNil([keyless usage:&e]);
    NSArray *r = Requests();
    XCTAssertEqualObjects(r[0][@"headers"][@"x-api-key"], Key);
    XCTAssertNil(r[1][@"headers"][@"x-api-key"]);
    XCTAssertTrue([r[0][@"headers"][@"user-agent"] hasPrefix:@"best-tempmail-objc/"]);
    XCTAssertFalse([self.c.description containsString:Key]);
    XCTAssertFalse([[self.c debugDescription] containsString:Key]);
}

- (void)test15VerifiesWebhookSignatures {
    NSData *body = [@"{\"event\":\"message.received\",\"timestamp\":1766829600,\"address\":\"a@b.site\",\"message\":{\"id\":\"m1\",\"subject\":\"Hi\"}}"
        dataUsingEncoding:NSUTF8StringEncoding];
    NSString *sig = @"v1,EQb7/NtzC0YwoxYyuSJqowVb4/YJYDvErWCVykNThJM=";
    NSError *e = nil;
    NSDictionary *ev = [BTMClient verifyWebhookWithSecret:@"whsec_test" timestamp:@"1766829600" signature:sig body:body tolerance:0 error:&e];
    XCTAssertEqualObjects(ev[@"message"][@"subject"], @"Hi");
    XCTAssertNotNil([BTMClient verifyWebhookWithSecret:@"whsec_test" timestamp:@"1766829600" signature:[sig substringFromIndex:3] body:body tolerance:0 error:&e]);
    NSString *tampered = [[[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding] stringByReplacingOccurrencesOfString:@"Hi" withString:@"Ho"];
    XCTAssertNil([BTMClient verifyWebhookWithSecret:@"whsec_test" timestamp:@"1766829600" signature:sig
                                               body:[tampered dataUsingEncoding:NSUTF8StringEncoding] tolerance:0 error:&e]);
    XCTAssertEqual(e.code, BTMErrorInvalidSignature);
    e = nil;
    XCTAssertNil([BTMClient verifyWebhookWithSecret:@"whsec_test" timestamp:@"1766829600" signature:sig body:body tolerance:300 error:&e]);
    XCTAssertEqual(e.code, BTMErrorInvalidSignature);
    e = nil;
    XCTAssertNil([BTMClient verifyWebhookWithSecret:@"other" timestamp:@"1766829600" signature:sig body:body tolerance:0 error:&e]);
    XCTAssertEqual(e.code, BTMErrorInvalidSignature);
}

- (void)test16AShort429DuringAWaitPausesALongOneFails {
    Reset(@[
        Route(@"GET", @"/wait", @[
            Resp(429, @{@"error" : @"Too many concurrent wait requests."}, nil, @{@"Retry-After" : @"1"}),
            Resp(200, @{@"message" : Summary()}, nil, nil),
        ]),
        Route(@"GET", @"/messages", @[ Listing(@[]) ]),
    ]);
    NSTimeInterval t = Now();
    NSError *e = nil;
    XCTAssertEqualObjects([self.c waitForMessage:Addr timeout:10 filters:nil error:&e][@"id"], @"m1");
    XCTAssertGreaterThanOrEqual(Now() - t, 0.9);
    XCTAssertEqual(Waits(), (NSUInteger)2);
    Reset(@[ Route(@"GET", @"/wait", @[ Resp(429, @{@"error" : @"Daily limit reached."}, nil, @{@"Retry-After" : @"3600"}) ]),
             Route(@"GET", @"/messages", @[ Listing(@[]) ]) ]);
    t = Now();
    XCTAssertNil([self.c waitForMessage:Addr timeout:10 filters:nil error:&e]);
    XCTAssertEqualObjects(e.userInfo[BTMErrorStatusKey], @429);
    XCTAssertLessThan(Now() - t, 2.0);
}

- (void)test17CompletionHandlerVersion {
    Refuse(@[ Summary() ]);
    XCTestExpectation *done = [self expectationWithDescription:@"code"];
    [self.c waitForCode:Addr timeout:5 filters:nil completion:^(NSString *code, NSError *error) {
        XCTAssertEqualObjects(code, @"482913");
        XCTAssertNil(error);
        [done fulfill];
    }];
    [self waitForExpectations:@[ done ] timeout:10];
}

@end
