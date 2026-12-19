#import <UIKit/UIKit.h>
#import "ApolloSaveAllMediaItems.h"

NS_ASSUME_NONNULL_BEGIN

__BEGIN_DECLS

// Save a fully resolved, ordered snapshot of the post's original media to
// Immich if configured, otherwise Photos. Call with the visible controller
// after the invoking menu has dismissed. The array is copied before saving.
//
// For Photos the job requests add-only access before starting any downloads and saves one
// item at a time. Images retain their original bytes (including GIF/APNG
// animation); videos use the existing Gallery export/audio-mux path. Progress
// offers cancellation: active image downloads stop immediately, while a Photos
// write or video export already in progress finishes before the job stops.
// Only one batch can run at a time. Results report the actual saves.
void ApolloSaveAllMedia(NSArray<ApolloSaveAllMediaItem *> *items,
                        UIViewController *presenter);

// Standalone Save Video, Download Video and Save GIF retain their destination.
void ApolloSaveMediaToPhotos(ApolloSaveAllMediaItem *item, UIViewController *presenter);

// For viewers that already have the image. Returns NO for the normal Photos path.
BOOL ApolloSaveImageToImmich(id image);

// Image-only share sheets created by the tweak.
UIActivityViewController *ApolloImageShareSheet(NSArray *items);

__END_DECLS

NS_ASSUME_NONNULL_END
