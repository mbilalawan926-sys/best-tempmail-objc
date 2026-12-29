#import "BTMFilters.h"
#import "BTMClient.h"

@implementation BTMFilters

- (id)copyWithZone:(NSZone *)zone {
    BTMFilters *f = [[BTMFilters allocWithZone:zone] init];
    f.from = self.from;
    f.subject = self.subject;
    f.query = self.query;
    f.to = self.to;
    f.body = self.body;
    f.excludeFrom = self.excludeFrom;
    f.excludeSubject = self.excludeSubject;
    f.attachmentName = self.attachmentName;
    f.attachmentType = self.attachmentType;
    f.hasAttachments = self.hasAttachments;
    f.hasCode = self.hasCode;
    f.hasLink = self.hasLink;
    f.since = self.since;
    f.until = self.until;
    return f;
}

- (nullable NSArray<NSArray<NSString *> *> *)queryItems:(NSError **)error {
    NSMutableArray<NSArray<NSString *> *> *out = [NSMutableArray array];
    NSArray<NSArray *> *texts = @[
        @[ @"from", self.from ?: @"" ],
        @[ @"subject", self.subject ?: @"" ],
        @[ @"q", self.query ?: @"" ],
        @[ @"to", self.to ?: @"" ],
        @[ @"body", self.body ?: @"" ],
        @[ @"exclude_from", self.excludeFrom ?: @"" ],
        @[ @"exclude_subject", self.excludeSubject ?: @"" ],
        @[ @"attachment_name", self.attachmentName ?: @"" ],
        @[ @"attachment_type", self.attachmentType ?: @"" ],
    ];
    for (NSArray *pair in texts) {
        NSString *v = pair[1];
        if (v.length == 0) continue;
        if (v.length > 200) {
            if (error) {
                NSString *msg = [NSString stringWithFormat:@"best-tempmail: %@ is longer than 200 characters", pair[0]];
                *error = [NSError errorWithDomain:BTMErrorDomain code:BTMErrorInvalidArgument
                                         userInfo:@{NSLocalizedDescriptionKey : msg}];
            }
            return nil;
        }
        [out addObject:@[ pair[0], v ]];
    }
    NSArray<NSArray *> *flags = @[
        @[ @"has_attachments", self.hasAttachments ?: [NSNull null] ],
        @[ @"has_code", self.hasCode ?: [NSNull null] ],
        @[ @"has_link", self.hasLink ?: [NSNull null] ],
    ];
    for (NSArray *pair in flags) {
        id v = pair[1];
        if (![v isKindOfClass:[NSNumber class]]) continue;
        [out addObject:@[ pair[0], [v boolValue] ? @"true" : @"false" ]];
    }
    NSArray<NSArray *> *times = @[
        @[ @"since", self.since ?: @"" ],
        @[ @"until", self.until ?: @"" ],
    ];
    for (NSArray *pair in times) {
        NSString *v = pair[1];
        if (v.length == 0) continue;
        if (v.length > 200) {
            if (error) {
                NSString *msg = [NSString stringWithFormat:@"best-tempmail: %@ is longer than 200 characters", pair[0]];
                *error = [NSError errorWithDomain:BTMErrorDomain code:BTMErrorInvalidArgument
                                         userInfo:@{NSLocalizedDescriptionKey : msg}];
            }
            return nil;
        }
        [out addObject:@[ pair[0], v ]];
    }
    return out;
}

@end
