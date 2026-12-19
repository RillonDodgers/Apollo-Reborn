#import "ApolloImmich.h"
#import "ApolloCommon.h"
#import "ApolloRedditMediaUpload.h"
#import <ImageIO/ImageIO.h>
#import <Security/Security.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@interface ApolloImmich () <NSURLSessionTaskDelegate>
@end

@implementation ApolloImmich

// Never restore a server address independently of the key that belongs to it.
static CFStringRef const service = CFSTR("com.christianselig.Apollo.immich");
static CFStringRef const account = CFSTR("connection");

+ (instancetype)settings {
    CFDictionaryRef query = ApolloCreateGenericPasswordDataQuery(service, account);
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching(query, &result);
    CFRelease(query);
    NSData *data = CFBridgingRelease(result);
    NSDictionary *values = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (status != errSecItemNotFound && (![values isKindOfClass:NSDictionary.class] ||
        ![values[@"server"] isKindOfClass:NSString.class] || ![values[@"key"] isKindOfClass:NSString.class])) return nil;
    ApolloImmich *settings = [self new];
    settings->_server = values[@"server"] ?: @"";
    settings->_key = values[@"key"] ?: @"";
    return settings;
}

- (NSString *)updateServer:(NSString *)server key:(NSString *)key {
    NSCharacterSet *spaces = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    server = [server stringByTrimmingCharactersInSet:spaces];
    key = [key stringByTrimmingCharactersInSet:spaces];
    while ([server hasSuffix:@"/"]) server = [server substringToIndex:server.length - 1];
    NSURLComponents *url = [NSURLComponents componentsWithString:server];
    if (server.length && (!url.URL.host.length || url.user || url.password || url.query || url.fragment ||
        ![@[@"http", @"https"] containsObject:url.scheme.lowercaseString] ||
        [server rangeOfCharacterFromSet:spaces].location != NSNotFound)) {
        return @"Enter the server address including https:// or http://, without credentials or a query.";
    }
    if ([key rangeOfCharacterFromSet:spaces].location != NSNotFound) return @"Check the API key for spaces.";
    if (_server.length && ![_server isEqual:server]) key = @"";
    NSData *data = [NSJSONSerialization dataWithJSONObject:@{@"server": server, @"key": key} options:0 error:nil];
    if (ApolloUpsertGenericPasswordData(service, account, data, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly) != errSecSuccess) {
        return @"Couldn’t save the Immich settings in Keychain. Try again.";
    }
    return nil;
}

- (BOOL)configured { return self.server.length && self.key.length; }

// NSURLSession can forward custom headers on redirects. Never send the key
// or the selected media to a redirect target, even during Test Connection.
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
    completionHandler:(void (^)(NSURLRequest *))completionHandler {
    completionHandler(nil);
}

- (void)testConnection:(void (^)(NSString *))completion {
    [self sendBody:nil boundary:nil completion:completion];
}

- (void)sendBody:(NSURL *)body boundary:(NSString *)boundary completion:(void (^)(NSString *))completion {
    if (!self.configured) {
        if (body) [NSFileManager.defaultManager removeItemAtURL:body error:nil];
        completion(@"Enter the Immich server URL and API key first.");
        return;
    }
    NSURL *base = [NSURL URLWithString:self.server];
    if (![base.lastPathComponent isEqual:@"api"]) base = [base URLByAppendingPathComponent:@"api"];
    NSURL *url = [base URLByAppendingPathComponent:body ? @"assets" : @"api-keys/me"];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    [request setValue:self.key forHTTPHeaderField:@"x-api-key"];
    NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    config.URLCredentialStorage = nil;
    config.HTTPCookieStorage = nil;
    config.URLCache = nil;
    config.timeoutIntervalForResource = body ? 300 : 15;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config delegate:self delegateQueue:nil];
    void (^done)(NSData *, NSURLResponse *, NSError *) = ^(NSData *data, NSURLResponse *response, NSError *error) {
        if (body) [NSFileManager.defaultManager removeItemAtURL:body error:nil];
        NSInteger code = [response isKindOfClass:NSHTTPURLResponse.class] ? [(NSHTTPURLResponse *)response statusCode] : 0;
        id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        NSDictionary *result = [json isKindOfClass:NSDictionary.class] ? json : nil;
        NSString *message = nil;
        if (error) message = @"Couldn’t reach Immich. Check the server URL and network.";
        else if (code == 401 || code == 403) message = @"Check the Immich API key and its upload permission.";
        else if (code >= 300 && code < 400) message = @"Enter the final server URL without redirects.";
        else if (code == 413) message = @"This file exceeds the server’s upload limit.";
        else if (code != 200 && !(body && code == 201)) message = [NSString stringWithFormat:@"Immich returned HTTP %ld.", (long)code];
        else if (body) {
            if (![result[@"id"] isKindOfClass:NSString.class] || ![result[@"id"] length] ||
                ![@[@"created", @"duplicate"] containsObject:result[@"status"]]) message = @"Immich didn’t confirm the upload.";
        } else {
            NSArray *permissions = result[@"permissions"];
            if (![permissions isKindOfClass:NSArray.class]) message = @"Expected an Immich API response. Check the server URL.";
            else if (![permissions containsObject:@"all"] && ![permissions containsObject:@"asset.upload"])
                message = @"Give this API key the asset.upload permission in Immich.";
        }
        dispatch_async(dispatch_get_main_queue(), ^{ completion(message); });
    };
    if (body) {
        request.HTTPMethod = @"POST";
        [request setValue:[@"multipart/form-data; boundary=" stringByAppendingString:boundary] forHTTPHeaderField:@"Content-Type"];
        [[session uploadTaskWithRequest:request fromFile:body completionHandler:done] resume];
    } else {
        [[session dataTaskWithRequest:request completionHandler:done] resume];
    }
    [session finishTasksAndInvalidate];
}

- (void)uploadFile:(NSURL *)file completion:(void (^)(NSString *))completion {
    [self uploadFile:file imageData:nil completion:completion];
}

- (void)uploadImageData:(NSData *)data completion:(void (^)(NSString *))completion {
    [self uploadFile:nil imageData:data completion:completion];
}

- (void)uploadFile:(NSURL *)file imageData:(NSData *)data completion:(void (^)(NSString *))completion {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        // Only the video exporter supplies MP4. For images, use the actual
        // file type even when the host gave us an extensionless URL.
        UTType *type = nil;
        if ([file.pathExtension.lowercaseString isEqual:@"mp4"]) {
            type = UTTypeMPEG4Movie;
        } else {
            CGImageSourceRef source = file ? CGImageSourceCreateWithURL((__bridge CFURLRef)file, NULL)
                : (data.length ? CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL) : NULL);
            if (source && CGImageSourceGetCount(source) && CGImageSourceGetType(source))
                type = [UTType typeWithIdentifier:(__bridge NSString *)CGImageSourceGetType(source)];
            if (source) CFRelease(source);
        }
        if (!type.preferredFilenameExtension) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(@"Couldn’t read the image."); });
            return;
        }
        NSString *boundary = NSUUID.UUID.UUIDString;
        NSString *identifier = NSUUID.UUID.UUIDString;
        NSString *date = [[NSISO8601DateFormatter new] stringFromDate:NSDate.date];
        // Immich 2 also requires the two device fields.
        NSDictionary *fields = @{@"deviceAssetId": identifier, @"deviceId": @"Apollo-Reborn",
                                 @"fileCreatedAt": date, @"fileModifiedAt": date};
        NSString *filename = [NSString stringWithFormat:@"Apollo-%@.%@", identifier, type.preferredFilenameExtension];
        NSURL *body = ApolloMultipartBodyFileForFields(fields, @"assetData", data, file, filename,
            type.preferredMIMEType ?: @"application/octet-stream", boundary, NULL, NULL);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (body) [self sendBody:body boundary:boundary completion:completion];
            else completion(@"Couldn’t prepare the upload. Check available storage.");
        });
    });
}
@end
