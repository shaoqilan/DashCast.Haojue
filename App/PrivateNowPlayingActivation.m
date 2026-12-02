#import "PrivateNowPlayingActivation.h"
#import <MediaPlayer/MediaPlayer.h>
#import <string.h>

@interface PrivateNowPlayingActivation ()
@property(nonatomic, strong) NSObject *center;
@property(nonatomic, readwrite) BOOL needsCleanup;
@end

/// 无参数调用必须同时满足存在性、参数数量和 void 返回类型要求。
static NSString *ValidateVoidMethod(NSObject *target, SEL selector) {
    if (![target respondsToSelector:selector]) return @"方法不存在";
    NSMethodSignature *signature = [target methodSignatureForSelector:selector];
    if (!signature || signature.numberOfArguments != 2 || strcmp(signature.methodReturnType, @encode(void)) != 0) {
        return @"方法签名不匹配，未调用";
    }
    return nil;
}

/// NSInvocation 沿用运行时签名；Objective-C 异常仅作为诊断错误，不视为接管成功。
static NSString *InvokeVoidMethod(NSObject *target, SEL selector) {
    @try {
        NSString *error = ValidateVoidMethod(target, selector);
        if (error) return error;
        NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:[target methodSignatureForSelector:selector]];
        invocation.target = target;
        invocation.selector = selector;
        [invocation invoke];
        return nil;
    } @catch (NSException *exception) {
        return [NSString stringWithFormat:@"异常 %@：%@", exception.name, exception.reason ?: @"未提供原因"];
    }
}

@implementation PrivateNowPlayingActivation
- (instancetype)init {
    return [self initWithCenter:[MPNowPlayingInfoCenter defaultCenter]];
}
- (instancetype)initWithCenter:(NSObject *)center {
    self = [super init];
    if (self) _center = center;
    return self;
}
- (NSString *)availabilityReport {
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (NSString *name in @[@"becomeActive", @"_becomeActiveWithCompletion:", @"becomeActiveSystemFallback", @"resignActiveSystemFallback"]) {
        @try {
            SEL selector = NSSelectorFromString(name);
            if (![self.center respondsToSelector:selector]) {
                [lines addObject:[name stringByAppendingString:@"：不存在"]];
                continue;
            }
            NSMethodSignature *signature = [self.center methodSignatureForSelector:selector];
            NSString *note = [name isEqualToString:@"_becomeActiveWithCompletion:"]
                ? @"；仅探测，回调签名未确认，不调用" : @"";
            [lines addObject:[NSString stringWithFormat:@"%@：存在，参数数=%lu 返回=%s%@", name,
                (unsigned long)(signature ? signature.numberOfArguments - 2 : 0), signature ? signature.methodReturnType : "?", note]];
        } @catch (NSException *exception) {
            [lines addObject:[NSString stringWithFormat:@"%@：探测异常 %@", name, exception.name]];
        }
    }
    return [lines componentsJoinedByString:@"\n"];
}
- (NSString *)activateWithFallback:(BOOL)fallback {
    if (![NSThread isMainThread]) return @"必须在主线程调用";
    if (self.needsCleanup) return @"前一轮 fallback 尚未清理，请先停止验证";
    SEL selector = NSSelectorFromString(fallback ? @"becomeActiveSystemFallback" : @"becomeActive");
    @try {
        NSString *error = ValidateVoidMethod(self.center, selector);
        if (error) return error;
        if (fallback) {
            error = ValidateVoidMethod(self.center, NSSelectorFromString(@"resignActiveSystemFallback"));
            if (error) return [@"缺少可用的 fallback 清理方法：" stringByAppendingString:error];
            // 先标记再调用，激活中途抛出异常时仍尝试清理。
            self.needsCleanup = YES;
        }
        return InvokeVoidMethod(self.center, selector);
    } @catch (NSException *exception) {
        return [NSString stringWithFormat:@"激活探测异常 %@：%@", exception.name, exception.reason ?: @"未提供原因"];
    }
}
- (NSString *)stopFallback {
    if (!self.needsCleanup) return nil;
    if (![NSThread isMainThread]) return @"必须在主线程清理 fallback";
    NSString *error = InvokeVoidMethod(self.center, NSSelectorFromString(@"resignActiveSystemFallback"));
    if (!error) self.needsCleanup = NO;
    return error;
}
@end
