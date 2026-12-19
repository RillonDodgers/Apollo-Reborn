#import "ApolloImmich.h"
#import "ApolloCommon.h"
#import "ApolloRedditMediaUpload.h"
#import <ImageIO/ImageIO.h>
#import <Security/Security.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

typedef void (^ApolloAlbumCompletion)(NSString *albumID, NSString *error);

@interface ApolloImmich () <NSURLSessionTaskDelegate>
@property (nonatomic, copy) NSString *albumID;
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

- (void)request:(NSString *)method path:(NSString *)path json:(NSDictionary *)payload
           body:(NSURL *)body boundary:(NSString *)boundary completion:(void (^)(id, NSString *))completion {
    if (!self.configured) {
        if (body) [NSFileManager.defaultManager removeItemAtURL:body error:nil];
        completion(nil, @"Enter the Immich server URL and API key first.");
        return;
    }
    NSURL *base = [NSURL URLWithString:self.server];
    if (![base.lastPathComponent isEqual:@"api"]) base = [base URLByAppendingPathComponent:@"api"];
    NSURL *url = [base URLByAppendingPathComponent:path];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.HTTPMethod = method;
    if (payload) {
        [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        request.HTTPBody = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
    }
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
        NSString *message = nil;
        if (error) message = @"Couldn’t reach Immich. Check the server URL and network.";
        else if (code == 401 || code == 403) message = @"Check the Immich API key and its permissions.";
        else if (code >= 300 && code < 400) message = @"Enter the final server URL without redirects.";
        else if (code == 413) message = @"This file exceeds the server’s upload limit.";
        else if (code != 200 && code != 201) message = [NSString stringWithFormat:@"Immich returned HTTP %ld.", (long)code];
        else if (!json) message = @"Expected an Immich API response. Check the server URL.";
        dispatch_async(dispatch_get_main_queue(), ^{ completion(json, message); });
    };
    if (body) {
        [request setValue:[@"multipart/form-data; boundary=" stringByAppendingString:boundary] forHTTPHeaderField:@"Content-Type"];
        [[session uploadTaskWithRequest:request fromFile:body completionHandler:done] resume];
    } else {
        [[session dataTaskWithRequest:request completionHandler:done] resume];
    }
    [session finishTasksAndInvalidate];
}

static NSString *ApolloAlbumID(id album) {
    NSString *value = [album isKindOfClass:NSDictionary.class] ? album[@"id"] : nil;
    return [value isKindOfClass:NSString.class] && [[NSUUID alloc] initWithUUIDString:value] ? value : nil;
}

// Test Connection is read-only. Check permissions before uploading so an
// upload-only key cannot leave files outside the requested album.
- (void)findAlbumCreatingIfNeeded:(BOOL)create completion:(ApolloAlbumCompletion)completion {
    [self request:@"GET" path:@"api-keys/me" json:nil body:nil boundary:nil completion:^(id key, NSString *error) {
        if (error) return completion(nil, error);
        NSArray *permissions = [key isKindOfClass:NSDictionary.class] ? key[@"permissions"] : nil;
        if (![permissions isKindOfClass:NSArray.class]) return completion(nil, @"Invalid Immich API key response.");
        BOOL all = [permissions containsObject:@"all"];
        for (NSString *permission in @[@"asset.upload", @"album.read", @"albumAsset.create"]) {
            if (!all && ![permissions containsObject:permission])
                return completion(nil, [NSString stringWithFormat:@"Give this API key the %@ permission in Immich.", permission]);
        }
        [self request:@"GET" path:@"albums" json:nil body:nil boundary:nil completion:^(id albums, NSString *listError) {
            if (listError) return completion(nil, listError);
            if (![albums isKindOfClass:NSArray.class]) return completion(nil, @"Couldn’t read Immich albums.");
            for (NSDictionary *album in albums) {
                if (![album isKindOfClass:NSDictionary.class] || ![album[@"albumName"] isEqual:@"Apollo"]) continue;
                // Never publish a save to someone else's album or a shared link.
                if (![album[@"shared"] isEqual:@NO] || [album[@"hasSharedLink"] isEqual:@YES]) continue;
                if (!ApolloAlbumID(album)) return completion(nil, @"Invalid Apollo album ID.");
                return completion(album[@"id"], nil);
            }
            if (!all && ![permissions containsObject:@"album.create"])
                return completion(nil, @"Create a private Apollo album or grant album.create in Immich.");
            if (!create) return completion(nil, nil);
            [self request:@"POST" path:@"albums" json:@{@"albumName": @"Apollo"} body:nil boundary:nil
                completion:^(id album, NSString *createError) {
                    NSString *albumID = ApolloAlbumID(album);
                    completion(albumID, createError ?: (albumID ? nil : @"Couldn’t create the Apollo album."));
                }];
        }];
    }];
}

- (void)testConnection:(void (^)(NSString *))completion {
    [self findAlbumCreatingIfNeeded:NO completion:^(__unused NSString *albumID, NSString *error) { completion(error); }];
}

// One lookup per save job. Overlapping saves for the same account share
// the first lookup/creation, but later jobs recheck sharing and deletion.
- (void)resolveAlbum:(ApolloAlbumCompletion)completion {
    if (self.albumID) return completion(self.albumID, nil);
    static NSMutableDictionary<NSArray *, NSMutableArray<ApolloAlbumCompletion> *> *pending;
    if (!pending) pending = [NSMutableDictionary dictionary];
    NSArray *accountKey = @[self.server, self.key];
    ApolloAlbumCompletion resolved = ^(NSString *albumID, NSString *error) {
        if (!error) self.albumID = albumID;
        completion(albumID, error);
    };
    if (pending[accountKey]) {
        [pending[accountKey] addObject:resolved];
        return;
    }
    pending[accountKey] = [NSMutableArray arrayWithObject:resolved];
    [self findAlbumCreatingIfNeeded:YES completion:^(NSString *albumID, NSString *error) {
        NSArray *waiting = pending[accountKey];
        [pending removeObjectForKey:accountKey];
        for (ApolloAlbumCompletion callback in waiting) callback(albumID, error);
    }];
}

- (void)sendBody:(NSURL *)body boundary:(NSString *)boundary completion:(void (^)(NSString *))completion {
    [self resolveAlbum:^(NSString *albumID, NSString *error) {
        if (error) {
            [NSFileManager.defaultManager removeItemAtURL:body error:nil];
            return completion(error);
        }
        [self request:@"POST" path:@"assets" json:nil body:body boundary:boundary completion:^(id asset, NSString *uploadError) {
            if (uploadError) return completion(uploadError);
            NSString *assetID = [asset isKindOfClass:NSDictionary.class] ? asset[@"id"] : nil;
            if (![assetID isKindOfClass:NSString.class] || !assetID.length ||
                ![@[@"created", @"duplicate"] containsObject:asset[@"status"]])
                return completion(@"Immich didn’t confirm the upload.");
            NSString *path = [NSString stringWithFormat:@"albums/%@/assets", albumID];
            [self request:@"PUT" path:path json:@{@"ids": @[assetID]} body:nil boundary:nil
                completion:^(id results, NSString *addError) {
                    NSDictionary *item = [results isKindOfClass:NSArray.class] ? [results firstObject] : nil;
                    BOOL added = !addError && [item isKindOfClass:NSDictionary.class] && [item[@"id"] isEqual:assetID] &&
                        ([item[@"success"] isEqual:@YES] || [item[@"error"] isEqual:@"duplicate"]);
                    if (!added) self.albumID = nil;
                    completion(added ? nil : @"In Immich, but couldn’t confirm it’s in Apollo. Retry the save.");
                }];
        }];
    }];
}

- (void)uploadFile:(NSURL *)file completion:(void (^)(NSString *))completion {
    [self uploadFile:file imageData:nil completion:completion];
}

- (void)uploadImageData:(NSData *)data completion:(void (^)(NSString *))completion {
    [self uploadFile:nil imageData:data completion:completion];
}

- (void)uploadFile:(NSURL *)file imageData:(NSData *)data completion:(void (^)(NSString *))completion {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        // Native exports use MOV. Detect images by content even without a suffix.
        UTType *type = file.pathExtension.length ? [UTType typeWithFilenameExtension:file.pathExtension.lowercaseString] : nil;
        if (![type conformsToType:UTTypeMovie]) {
            type = nil;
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
