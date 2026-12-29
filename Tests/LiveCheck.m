// Checks this library against the real API. Needs BTM_API_KEY. Exits 1 on any failure.
//   clang -fobjc-arc -fmodules -framework Foundation -I Sources/BestTempMailObjC/include \
//     Sources/BestTempMailObjC/*.m Tests/LiveCheck.m -o live-check && ./live-check
#import <Foundation/Foundation.h>
#import "BestTempMailObjC.h"

static int fails = 0;

static void Check(NSString *name, NSString * (^body)(NSError **error)) {
    NSError *e = nil;
    NSString *d = body(&e);
    if (e) {
        fails++;
        printf("FAIL  %s: %s\n", name.UTF8String, e.localizedDescription.UTF8String);
    } else if (d.length) {
        printf("PASS  %s  (%s)\n", name.UTF8String, d.UTF8String);
    } else {
        printf("PASS  %s\n", name.UTF8String);
    }
}

int main(void) {
    @autoreleasepool {
        NSString *key = NSProcessInfo.processInfo.environment[@"BTM_API_KEY"];
        if (key.length == 0) {
            fprintf(stderr, "BTM_API_KEY is not set; refusing to run a live check that would test nothing.\n");
            return 1;
        }
        BTMClient *c = [[BTMClient alloc] initWithAPIKey:key];
        Check(@"usage", ^NSString *(NSError **error) {
            NSDictionary *u = [c usage:error];
            return u ? [NSString stringWithFormat:@"plan %@", u[@"plan"]] : nil;
        });
        Check(@"key not printable", ^NSString *(NSError **error) {
            if ([c.description containsString:key]) {
                *error = [NSError errorWithDomain:@"live" code:1 userInfo:@{NSLocalizedDescriptionKey : @"leaked"}];
            }
            return nil;
        });
        NSError *ce = nil;
        NSString *addr = [c createInbox:&ce][@"address"];
        Check(@"create inbox", ^NSString *(NSError **error) {
            if (!addr) *error = ce;
            return addr;
        });
        if (!addr) return 1;
        Check(@"domains", ^NSString *(NSError **error) {
            NSArray *d = [c domains:error];
            if (d && d.count == 0) *error = [NSError errorWithDomain:@"live" code:1 userInfo:@{NSLocalizedDescriptionKey : @"empty"}];
            return nil;
        });
        Check(@"every filter accepted", ^NSString *(NSError **error) {
            BTMFilters *f = [BTMFilters new];
            f.from = @"a";
            f.to = @"+x";
            f.hasCode = @YES;
            [c listMessages:addr filters:f limit:@5 offset:nil order:@"oldest" error:error];
            return nil;
        });
        Check(@"filtered wait times out", ^NSString *(NSError **error) {
            BTMFilters *f = [BTMFilters new];
            f.subject = @"never";
            NSError *e = nil;
            [c waitForMessage:addr timeout:3 filters:f error:&e];
            if (e.code != BTMErrorNoMessage) *error = e ?: [NSError errorWithDomain:@"live" code:1 userInfo:@{NSLocalizedDescriptionKey : @"no timeout"}];
            return nil;
        });
        Check(@"unfiltered wait honours 60s", ^NSString *(NSError **error) {
            NSDate *t = [NSDate date];
            NSError *e = nil;
            [c waitForMessage:addr timeout:60 filters:nil error:&e];
            double s = -[t timeIntervalSinceNow];
            if (e.code != BTMErrorNoMessage) {
                *error = e ?: [NSError errorWithDomain:@"live" code:1 userInfo:@{NSLocalizedDescriptionKey : @"no timeout"}];
            } else if (s < 59) {
                *error = [NSError errorWithDomain:@"live" code:1 userInfo:@{NSLocalizedDescriptionKey : @"gave up early"}];
            }
            return [NSString stringWithFormat:@"waited %.0fs", s];
        });
        Check(@"delete", ^NSString *(NSError **error) {
            [c deleteInbox:addr error:error];
            return nil;
        });
        Check(@"delete again", ^NSString *(NSError **error) {
            [c deleteInbox:addr error:error];
            return nil;
        });
        printf(fails ? "\n%d FAILED\n" : "\nALL PASSED\n", fails);
        return fails ? 1 : 0;
    }
}
