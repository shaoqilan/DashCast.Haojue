#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN

/// 私有媒体激活验证桥接；只调用运行时确认的无参数 void 方法，不承诺接管成功。
@interface PrivateNowPlayingActivation : NSObject
@property(nonatomic, readonly) BOOL needsCleanup;
- (instancetype)init;
/// 注入对象用于无音频、无私有系统调用的签名和清理测试。
- (instancetype)initWithCenter:(NSObject *)center NS_DESIGNATED_INITIALIZER;
- (NSString *)availabilityReport;
/// 返回 nil 仅表示调用已返回；错误字符串不包含可用性结论之外的推断。
- (nullable NSString *)activateWithFallback:(BOOL)fallback NS_SWIFT_NAME(activate(fallback:));
/// 仅撤销本轮可能设置的 fallback；失败后保留清理标记以允许手动重试。
- (nullable NSString *)stopFallback;
@end
NS_ASSUME_NONNULL_END
