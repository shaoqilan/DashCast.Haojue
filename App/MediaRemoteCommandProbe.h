#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 手动注册私有媒体命令回调；界面回调统一异步返回主队列。
@interface MediaRemoteCommandProbe : NSObject
@property(nonatomic, copy, nullable) void (^onState)(NSString *state, BOOL running);
@property(nonatomic, copy, nullable) void (^onCommand)(uint32_t command, NSString *options, NSDate *receivedAt);
- (void)startWithSupportedCommands:(BOOL)declareCommands;
- (void)stop;
@end

NS_ASSUME_NONNULL_END
