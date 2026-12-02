#import <Foundation/Foundation.h>
#include <stdio.h>
#import "PrivateNowPlayingActivation.h"

/// 注入假对象，验证签名边界与清理，不触碰真实媒体路由。
@interface FakeNowPlayingCenter : NSObject
@property(nonatomic) NSUInteger activeCalls;
@property(nonatomic) NSUInteger fallbackCalls;
@property(nonatomic) NSUInteger cleanupCalls;
@property(nonatomic) NSUInteger completionCalls;
@property(nonatomic) BOOL failActivation;
@property(nonatomic) BOOL failCleanup;
@end
@implementation FakeNowPlayingCenter
- (void)becomeActive { self.activeCalls += 1; }
- (void)_becomeActiveWithCompletion:(id)completion { self.completionCalls += 1; }
- (void)becomeActiveSystemFallback {
    self.fallbackCalls += 1;
    if (self.failActivation) [NSException raise:@"ProbeTest" format:@"模拟激活异常"];
}
- (void)resignActiveSystemFallback {
    self.cleanupCalls += 1;
    if (self.failCleanup) [NSException raise:@"ProbeTest" format:@"模拟清理异常"];
}
@end

@interface WrongReturnCenter : NSObject
@property(nonatomic) NSUInteger calls;
@end
@implementation WrongReturnCenter
- (NSInteger)becomeActive { self.calls += 1; return 1; }
@end

@interface MissingCleanupCenter : NSObject
@property(nonatomic) NSUInteger calls;
@end
@implementation MissingCleanupCenter
- (void)becomeActiveSystemFallback { self.calls += 1; }
@end

int main(void) {
    @autoreleasepool {
        NSCAssert([NSThread isMainThread], @"验证必须在主线程");
        FakeNowPlayingCenter *center = [FakeNowPlayingCenter new];
        PrivateNowPlayingActivation *probe = [[PrivateNowPlayingActivation alloc] initWithCenter:center];
        NSCAssert([[probe availabilityReport] containsString:@"_becomeActiveWithCompletion:"], @"必须报告回调方法是否存在");
        NSCAssert(center.activeCalls == 0 && center.fallbackCalls == 0 && center.completionCalls == 0, @"仅探测不得调用激活或猜测回调");
        NSCAssert([probe activateWithFallback:NO] == nil && center.activeCalls == 1 && !probe.needsCleanup, @"直接激活仅调用一次");
        NSCAssert([probe activateWithFallback:YES] == nil && center.fallbackCalls == 1 && probe.needsCleanup, @"后备激活必须标记清理");
        NSCAssert([probe activateWithFallback:YES] != nil && center.fallbackCalls == 1, @"未清理时禁止重复激活");
        NSCAssert([probe stopFallback] == nil && center.cleanupCalls == 1 && !probe.needsCleanup, @"后备清理成功应复位");
        NSCAssert([probe stopFallback] == nil && center.cleanupCalls == 1, @"重复停止不重复调用");
        center.failActivation = YES;
        NSCAssert([probe activateWithFallback:YES] != nil && probe.needsCleanup, @"激活抛异常后仍保留清理责任");
        center.failCleanup = YES;
        NSCAssert([probe stopFallback] != nil && probe.needsCleanup, @"清理失败不能清除标记");
        center.failCleanup = NO;
        NSCAssert([probe stopFallback] == nil && !probe.needsCleanup, @"可手动重试清理");
        WrongReturnCenter *wrong = [WrongReturnCenter new];
        PrivateNowPlayingActivation *bad = [[PrivateNowPlayingActivation alloc] initWithCenter:wrong];
        NSCAssert([bad activateWithFallback:NO] != nil && wrong.calls == 0, @"非 void 签名不得调用");
        MissingCleanupCenter *missing = [MissingCleanupCenter new];
        PrivateNowPlayingActivation *noCleanup = [[PrivateNowPlayingActivation alloc] initWithCenter:missing];
        NSCAssert([noCleanup activateWithFallback:YES] != nil && missing.calls == 0 && !noCleanup.needsCleanup, @"缺少清理接口时禁止激活后备");
        PrivateNowPlayingActivation *absent = [[PrivateNowPlayingActivation alloc] initWithCenter:[NSObject new]];
        NSCAssert([absent activateWithFallback:NO] != nil && [absent stopFallback] == nil, @"不存在的方法仅返回错误");
        NSCAssert(center.completionCalls == 0, @"不调用签名未确认的 completion 方法");
        puts("PASS: private activation presence/signature gates, no callback invocation, one-shot activation and retryable fallback cleanup using fake objects");
    }
    return 0;
}
