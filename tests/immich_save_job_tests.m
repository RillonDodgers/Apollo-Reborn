// Exercise the production save loop, replacing network, Photos and UIKit.
#import <Foundation/Foundation.h>
#import "ApolloSaveAllMediaItems.h"
#import "ApolloGalleryVideoExport.h"

typedef NSInteger PHAuthorizationStatus;
enum { PHAuthorizationStatusNotDetermined, PHAccessLevelAddOnly };
static int photosChecks, photosWrites, exported, cleaned;
static NSMutableArray *uploads;
@interface PHPhotoLibrary : NSObject
@end
@implementation PHPhotoLibrary
+ (PHAuthorizationStatus)authorizationStatusForAccessLevel:(NSInteger)level {
    assert(level == PHAccessLevelAddOnly);
    photosChecks++;
    return 1;
}
+ (void)requestAuthorizationForAccessLevel:(NSInteger)level handler:(void (^)(PHAuthorizationStatus))handler {
    abort();
}
@end

@interface ApolloImmich : NSObject
@property (nonatomic) BOOL configured;
@end
static ApolloImmich *destination;
@implementation ApolloImmich
+ (instancetype)settings { return destination; }
- (void)uploadFile:(NSURL *)url completion:(void (^)(NSString *))completion {
    [uploads addObject:url.lastPathComponent];
    completion([url.lastPathComponent hasPrefix:@"fail"] ? @"Rejected" : nil);
}
@end

static void ApolloSaveAllMediaRemoveFile(NSURL *file) { cleaned++; }
static void ApolloSaveAllMediaOnMain(dispatch_block_t block) { block(); }
void ApolloGallerySaveVideoStrict(NSURL *url, ApolloGalleryVideoWriter writer, void (^status)(NSString *),
                                  void (^completion)(BOOL, NSString *)) {
    exported++;
    if (writer) writer([url URLByAppendingPathExtension:@"mp4"], completion);
    else { photosWrites++; completion(YES, @"Saved"); }
}
@interface ApolloSaveAllMediaProgressController : NSObject
- (void)updateCompleted:(NSUInteger)count;
@end
@class UIViewController;
#define ApolloShowToastWithStyle(...) abort()
#import "Job.inc"

static ApolloSaveAllMediaItem *Item(NSString *name, BOOL video) {
    return [[ApolloSaveAllMediaItem alloc] initWithURL:[NSURL fileURLWithPath:name] isVideo:video];
}

static ApolloSaveAllMediaJob *WaitForJob(void) {
    ApolloSaveAllMediaJob *job = sApolloSaveAllMediaJob;
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:2];
    while (!job.finished && deadline.timeIntervalSinceNow > 0)
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    assert(job.finished);
    return job;
}

int main(void) {
    @autoreleasepool {
        uploads = [NSMutableArray array];
        destination = [ApolloImmich new];
        ApolloSaveAllMediaItem *image = Item(@"image.jpg", NO);
        ApolloSaveAllMediaItem *video = Item(@"muxed", YES);
        ApolloSaveAllMedia(@[image], nil);
        assert(WaitForJob().savedCount == 1 && photosChecks == 1 && photosWrites == 1);
        ApolloSaveAllMedia(@[video], nil);
        assert(WaitForJob().savedCount == 1 && photosChecks == 2 && photosWrites == 2);
        destination.configured = YES;
        ApolloSaveAllMedia(@[video], nil);
        assert(WaitForJob().savedCount == 1 && [uploads.lastObject isEqual:@"muxed.mp4"]);
        ApolloSaveAllMedia(@[Item(@"single.gif", NO)], nil);
        assert(WaitForJob().savedCount == 1 && [uploads.lastObject isEqual:@"single.gif"]);
        [uploads removeAllObjects];
        ApolloSaveAllMedia(@[image, video, Item(@"fail.png", NO), Item(@"last.gif", NO)], nil);
        destination = [ApolloImmich new];  // Later changes must not reroute the batch.
        ApolloSaveAllMediaJob *job = WaitForJob();
        assert(job.savedCount == 3 && job.failedCount == 1 && [job.uploadError isEqual:@"Rejected"]);
        assert(([uploads isEqual:@[@"image.jpg", @"muxed.mp4", @"fail.png", @"last.gif"]]));
        assert(photosChecks == 2 && photosWrites == 2 && exported == 3 && cleaned == 4);
        destination.configured = YES;
        ApolloSaveAllMedia(@[image, video], nil);
        sApolloSaveAllMediaJob.cancelled = YES;
        assert(WaitForJob().savedCount == 1 && exported == 3 && cleaned == 5);
        puts("Immich save job: routing, partial failure, snapshot and cancellation passed");
    }
}
