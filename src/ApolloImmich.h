#import <Foundation/Foundation.h>

// Keep one destination for the lifetime of a save, including a mixed album.
@interface ApolloImmich : NSObject
@property (nonatomic, readonly, copy) NSString *server;
@property (nonatomic, readonly, copy) NSString *key;
@property (nonatomic, readonly) BOOL configured;
+ (instancetype)settings;
- (NSString *)updateServer:(NSString *)server key:(NSString *)key;

// Completion runs on main. A nil message means success.
- (void)testConnection:(void (^)(NSString *error))completion;
- (void)uploadFile:(NSURL *)file completion:(void (^)(NSString *error))completion;
- (void)uploadImageData:(NSData *)data completion:(void (^)(NSString *error))completion;
@end
