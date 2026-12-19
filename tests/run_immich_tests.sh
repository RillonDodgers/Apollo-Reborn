#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
build=$(mktemp -d "${TMPDIR:-/tmp}/apollo-immich.XXXXXX")
trap 'rm -rf -- "$build"' EXIT HUP INT TERM

# Substitute an in-memory Keychain for the host run. Neither the Mac's nor
# the app's credentials are accessed. Compile the production client unchanged.
cp "$root/src/ApolloImmich.m" "$build/"
cat > "$build/ApolloCommon.h" <<'STUB'
#import <Security/Security.h>
static NSData *stored;
static CFDictionaryRef ApolloCreateGenericPasswordDataQuery(__unused CFStringRef service, __unused CFStringRef account) {
    return CFBridgingRetain(@{});
}
static OSStatus ReadItem(__unused CFDictionaryRef query, CFTypeRef *result) {
    if (!stored) return errSecItemNotFound;
    *result = CFBridgingRetain(stored);
    return errSecSuccess;
}
#define SecItemCopyMatching ReadItem
static OSStatus ApolloUpsertGenericPasswordData(__unused CFStringRef service, __unused CFStringRef account,
                                               NSData *data, CFStringRef protection) {
    assert(CFEqual(protection, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly));
    stored = data;
    return errSecSuccess;
}
STUB
# Compile the shared multipart writer without the Reddit transport and UIKit.
python3 - "$root/src/ApolloRedditMediaUpload.m" "$build/Multipart.m" <<'EXTRACT'
import pathlib, sys
s = pathlib.Path(sys.argv[1]).read_text()
pathlib.Path(sys.argv[2]).write_text(
    '#import "ApolloRedditMediaUpload.h"\n' +
    s[s.index('static NSString *const ApolloRedditUploadErrorDomain'):s.index('static char kApolloReddit')] +
    s[s.index('static NSError *ApolloRedditUploadError('):s.index('// Diagnostics for a lease')] +
    s[s.index('static BOOL ApolloOutputStreamWriteData'):s.index('static NSString *ApolloBoundary(')])
EXTRACT
xcrun --sdk macosx clang -fobjc-arc -fblocks -Wall -Wextra -Werror -I "$root/src" \
    "$build/ApolloImmich.m" "$build/Multipart.m" "$root/tests/immich_tests.m" -framework Foundation -framework Security \
    -framework ImageIO -framework UniformTypeIdentifiers -o "$build/test"
python3 "$root/tests/immich_server.py" "$build/test"

# As in the gallery tests, extract only the production methods under test.
python3 - "$root/src" "$build/Job.inc" <<'PY'
import pathlib, sys
src = pathlib.Path(sys.argv[1])
job = (src / "ApolloSaveAllMedia.xm").read_text()
model = (src / "ApolloSaveAllMediaItems.m").read_text()
def part(start, end):
    i = job.index(start)
    return job[i:job.index(end, i)]
pathlib.Path(sys.argv[2]).write_text(
    model[model.index("@implementation ApolloSaveAllMediaItem"):model.index("static NSString *ApolloAllString")] +
    part("@interface ApolloSaveAllMediaJob", "static void ApolloSaveAllMediaOnMain") +
    part("@implementation ApolloSaveAllMediaJob", "- (void)startWithAuthorization:") +
    """
    - (void)startWithAuthorization:(NSInteger)status { [self beginSaving]; }
    - (void)beginSaving { [self saveNextItem]; }
    - (void)updateProgress:(NSString *)text {}
    - (void)finish { self.finished = YES; sApolloSaveAllMediaJob = nil; }
    - (void)downloadImage:(ApolloSaveAllMediaItem *)item { [self saveImageFile:item.URL typeIdentifier:nil]; }
    """ +
    part("- (void)saveNextItem {", "- (void)downloadImage:") +
    part("- (void)saveImageFile:", '[self updateProgress:@"Adding image to Photos') +
    "photosWrites++; [self completedItem:YES]; }\n" +
    part("- (void)completedItem:", "- (void)finish {") + "@end\n" +
    part("static void ApolloStartMediaSave(", "BOOL ApolloSaveImageToImmich("))
PY
xcrun --sdk macosx clang -fobjc-arc -fblocks -Wall -Werror -I "$root/src" -I "$build" \
    "$root/tests/immich_save_job_tests.m" -framework Foundation -o "$build/job"
"$build/job"
