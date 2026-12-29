# best-tempmail for Objective-C

Disposable email inboxes for automated tests. Create a throwaway address, wait for the email, and get the verification code or the link to click.

macOS 10.15, iOS 13, tvOS 13, watchOS 6. No dependencies.

## Install

Swift Package Manager: add `https://github.com/mbilalawan926-sys/best-tempmail-objc.git` and link `BestTempMailObjC` to your test target.

CocoaPods:

```ruby
target 'MyAppUITests' do
  pod 'BestTempMailObjC', '~> 1.0'
end
```

## Use

```objc
@import BestTempMailObjC;

BTMClient *client = [[BTMClient alloc] initWithAPIKey:NSProcessInfo.processInfo.environment[@"BTM_API_KEY"]];

NSError *error = nil;
NSString *address = [client createInbox:&error][@"address"];
[self signUpWithEmail:address];

BTMFilters *filters = [BTMFilters new];
filters.subject = @"verify";
NSString *code = [client waitForCode:address timeout:90 filters:filters error:&error];
XCTAssertNotNil(code, @"%@", error);

[client deleteInbox:address error:nil];
```

The methods ending in `error:` block the calling thread, which is what a UI test wants. Never call them on an app's main thread: use the `completion:` versions, which Swift also sees as `async`.

Get a key at [best-tempmail.com/api](https://best-tempmail.com/api). Without one the free tier applies.

These are real addresses on real domains that receive genuine internet mail, so a UI test can sign up to a third-party service and get through its email verification. Not an SMTP sandbox.

## Waiting for mail

```objc
NSDictionary *msg = [client waitForMessage:address timeout:90 filters:filters error:&error];
NSString *code    = [client waitForCode:address timeout:60 filters:nil error:&error];
NSString *url     = [client waitForActionURL:address timeout:60 filters:nil error:&error];

[client waitForCode:address timeout:60 filters:nil completion:^(NSString *code, NSError *error) {
    // on a background queue
}];
```

What the waits do right:

1. **They look at mail that already arrived before waiting.** The long-poll endpoint signals mail *arriving* and cannot see a message that landed before the call. The tests use a mock that refuses the long poll and fail if this check is removed.
2. **With a filter they poll the listing instead**, because the long poll cannot filter.
3. **The timeout is yours.** A 120-second timeout makes as many 50-second polls as it takes.
4. **A brief "too busy" (429 with a short Retry-After) pauses and keeps waiting.** A long Retry-After, such as a daily limit, is returned at once.

`waitForCode` fails with `BTMErrorExtraction` if the mail held no code, rather than returning an empty string.

## Searching an inbox

```objc
BTMFilters *f = [BTMFilters new];
f.from = @"github";       f.subject = @"verify";        f.query = @"confirm your email";
f.to = @"+signup";        f.body = @"click below";
f.excludeFrom = @"newsletter";  f.excludeSubject = @"welcome";
f.attachmentName = @"invoice";  f.attachmentType = @"pdf";
f.hasAttachments = @YES;  f.hasCode = @YES;  f.hasLink = @YES;
f.since = @"2026-12-27T10:00:00Z";

NSDictionary *page = [client listMessages:address filters:f limit:@50 offset:nil order:@"oldest" error:&error];
```

Filters run on the server and combine with AND. Empty values are left out.

## Everything else

```objc
[client createInboxWithUsername:nil domain:@"linsal.site" lifetimeMinutes:120 error:&error];
[client inbox:address error:&error];
[client deleteInbox:address error:&error];               // safe to call twice
[client domains:&error];
[client message:address messageID:msgID error:&error];   // text, html, attachments
[client attachment:address messageID:msgID index:0 error:&error];
[client otp:address messageID:msgID error:&error];       // code, confidence, candidates
[client links:address messageID:msgID error:&error];
[client usage:&error];
```

## Webhooks

```objc
NSDictionary *event = [BTMClient verifyWebhookWithSecret:secret
                                               timestamp:headers[BTMTimestampHeader]
                                               signature:headers[BTMSignatureHeader]
                                                    body:rawBody
                                               tolerance:300
                                                   error:&error];
```

Pass the raw body exactly as received. It fails with `BTMErrorInvalidSignature` on a bad signature or a timestamp more than five minutes off.

## Errors

Every error has domain `BTMErrorDomain`. For `BTMErrorAPI`, `userInfo` carries `BTMErrorStatusKey`, `BTMErrorServerMessageKey`, `BTMErrorRequestIDKey` and `BTMErrorRetryAfterKey`. `BTMErrorNoMessage` means nothing matched in time. Printing the client never shows your key.

## Development

```sh
python3 Tests/mock_server.py 8765 &
swift test                  # against the mock
```

MIT licensed.
