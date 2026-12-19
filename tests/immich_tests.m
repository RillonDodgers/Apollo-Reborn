#import "ApolloImmich.h"
#import "ApolloRedditMediaUpload.h"

static int checks;
static void Check(BOOL condition, NSString *label) {
    checks++;
    if (!condition) { fprintf(stderr, "FAIL: %s\n", label.UTF8String); exit(1); }
}

static NSString *Run(void (^operation)(void (^)(NSString *))) {
    __block BOOL done = NO;
    __block NSString *message;
    operation(^(NSString *error) {
        Check(NSThread.isMainThread && !done, @"one completion on main");
        message = error;
        done = YES;
    });
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5];
    while (!done && deadline.timeIntervalSinceNow > 0) {
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    Check(done, @"request completed");
    return message;
}

static NSString *TestKey(NSString *key) {
    ApolloImmich *settings = ApolloImmich.settings;
    Check(![settings updateServer:settings.server key:key], @"set key");
    return Run(^(void (^finish)(NSString *)) { [ApolloImmich.settings testConnection:finish]; });
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        Check(argc == 2, @"expected local server");
        NSString *url = @(argv[1]);
        Check(!ApolloImmich.settings.configured, @"no Immich by default");
        for (NSString *invalid in @[@"invalid", @"ftp://example.org", @"https://user:pass@example.org",
                                    @"https://example.org?x", @"https://example.org/#x", @"https://bad host"]) {
            Check([ApolloImmich.settings updateServer:invalid key:@""] != nil, invalid);
        }
        Check(![ApolloImmich.settings updateServer:[url stringByAppendingString:@"/// "] key:@""], @"server URL accepted");
        Check(!ApolloImmich.settings.configured && [ApolloImmich.settings.server isEqual:url], @"partial configuration");
        Check(!TestKey(@" upload\n"), @"upload key");
        Check(!TestKey(@"all"), @"all permissions");
        Check([TestKey(@"readonly") containsString:@"asset.upload"], @"missing permission");
        Check([TestKey(@"invalid") containsString:@"API key"], @"unauthorized");
        Check(TestKey(@"html") != nil, @"reverse proxy HTML rejected");
        Check([TestKey(@"redirect") containsString:@"redirect"], @"redirect rejected");
        Check(![ApolloImmich.settings updateServer:[url stringByAppendingString:@"/api/"] key:@"redirect"], @"change server");
        Check(!ApolloImmich.settings.configured && !ApolloImmich.settings.key.length, @"new server clears old key");
        Check(!TestKey(@"upload"), @"already has /api suffix");
        NSURL *file = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:
            [NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"mp4"]]];
        NSMutableData *video = [NSMutableData dataWithLength:180000];
        memset(video.mutableBytes, 0xaa, video.length);
        Check([video writeToURL:file atomically:YES], @"fixture");
        for (NSString *key in @[@"upload", @"duplicate", @"rejected", @"redirect", @"html", @"invalid"]) {
            Check(![ApolloImmich.settings updateServer:ApolloImmich.settings.server key:key], @"change key");
            NSString *error = Run(^(void (^finish)(NSString *)) { [ApolloImmich.settings uploadFile:file completion:finish]; });
            Check((error == nil) == [@[@"upload", @"duplicate"] containsObject:key], key);
        }
        [NSFileManager.defaultManager removeItemAtURL:file error:nil];
        Check(Run(^(void (^finish)(NSString *)) { [ApolloImmich.settings uploadFile:file completion:finish]; }) != nil, @"missing file");
        Check(!TestKey(@"upload"), @"restore key");
        NSData *png = [[NSData alloc] initWithBase64EncodedString:
            @"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=" options:0];
        Check(!Run(^(void (^finish)(NSString *)) { [ApolloImmich.settings uploadImageData:png completion:finish]; }), @"PNG");
        NSURL *original = file.URLByDeletingPathExtension;
        Check([png writeToURL:original atomically:YES], @"extensionless image fixture");
        Check(!Run(^(void (^finish)(NSString *)) { [ApolloImmich.settings uploadFile:original completion:finish]; }), @"identify by content");
        [NSFileManager.defaultManager removeItemAtURL:original error:nil];
        Check(Run(^(void (^finish)(NSString *)) { [ApolloImmich.settings uploadImageData:NSData.data completion:finish]; }) != nil,
              @"reject empty image");
        Check(![ApolloImmich.settings updateServer:ApolloImmich.settings.server key:@""] && !ApolloImmich.settings.configured,
              @"clearing just the key disables Immich");
        unsigned long long length = 0;
        NSURL *body = ApolloMultipartBodyFileForFields(@{@"key": @"object"}, @"file", png, nil,
            @"image.png", @"image/png", @"boundary", &length, NULL);
        NSData *reddit = [NSData dataWithContentsOfURL:body];
        NSData *expected = [@"name=\"file\"; filename=\"image.png\"" dataUsingEncoding:NSUTF8StringEncoding];
        Check(length && length == reddit.length, @"Reddit body size");
        Check([reddit rangeOfData:expected options:0 range:NSMakeRange(0, length)].location != NSNotFound,
              @"Reddit upload keeps its original file field");
        [NSFileManager.defaultManager removeItemAtURL:body error:nil];
        printf("Immich: %d checks passed\n", checks);
    }
    return 0;
}
