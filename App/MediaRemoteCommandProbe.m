#import "MediaRemoteCommandProbe.h"
#import <dlfcn.h>

// ABI 参考 WebKit Source/WebCore/PAL/pal/spi/mac/MediaRemoteSPI.h。
typedef void (^ProbeCommandHandler)(uint32_t, CFDictionaryRef, void (^)(CFArrayRef));
typedef void *(*ProbeAddHandler)(ProbeCommandHandler);
typedef void (*ProbeRemoveHandler)(void *);

@implementation MediaRemoteCommandProbe {
    dispatch_queue_t _queue;
    void *_framework;
    void *_registration;
    ProbeAddHandler _addHandler;
    ProbeRemoveHandler _removeHandler;
    // 仅由主队列读写，用于丢弃停止前已经排队的回调。
    NSUInteger _generation;
    BOOL _requested;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("DashCast.media-remote-probe", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

/// 动态加载并注册，不激活音频、不设置 Now Playing、不发送媒体命令。
- (void)start {
    NSAssert(NSThread.isMainThread, @"主队列启动测试");
    if (_requested) { return; }
    _requested = YES;
    NSUInteger generation = ++_generation;
    if (self.onState) { self.onState(@"正在加载接收接口…", NO); }
    dispatch_async(_queue, ^{
        if (!self->_framework) {
            self->_framework = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY | RTLD_LOCAL);
        }
        if (!self->_framework) {
            [self reportState:@"MediaRemote 框架加载失败" running:NO generation:generation];
            return;
        }
        self->_addHandler = (ProbeAddHandler)dlsym(self->_framework, "MRMediaRemoteAddAsyncCommandHandlerBlock");
        self->_removeHandler = (ProbeRemoveHandler)dlsym(self->_framework, "MRMediaRemoteRemoveCommandHandlerBlock");
        if (!self->_addHandler || !self->_removeHandler) {
            [self reportState:@"当前系统缺少接收或注销接口" running:NO generation:generation];
            return;
        }
        __weak MediaRemoteCommandProbe *weakSelf = self;
        self->_registration = self->_addHandler(^(uint32_t command, CFDictionaryRef options, void (^completion)(CFArrayRef)) {
            NSDate *receivedAt = NSDate.date;
            NSString *description = options ? [(__bridge NSDictionary *)options description] : @"无参数";
            if (description.length > 4096) { description = [[description substringToIndex:4096] stringByAppendingString:@"…（已截断）"]; }
            // 未执行命令，按 WebKit 定义返回 CommandFailed=2；不把记录伪装成执行成功。
            // 这不是“转发给其他播放器”的保证，也不等待主线程处理界面。
            if (completion) { completion((__bridge CFArrayRef)@[@2]); }
            dispatch_async(dispatch_get_main_queue(), ^{
                MediaRemoteCommandProbe *probe = weakSelf;
                if (!probe || !probe->_requested || probe->_generation != generation) { return; }
                if (probe.onCommand) { probe.onCommand(command, description, receivedAt); }
            });
        });
        [self reportState:self->_registration ? @"回调已注册，等待系统分发命令" : @"接收接口返回空注册标识" running:self->_registration != NULL generation:generation];
    });
}

/// 注销与注册使用同一队列，切换标签页不会自动结束测试。
- (void)stop {
    NSAssert(NSThread.isMainThread, @"主队列停止测试");
    _requested = NO;
    ++_generation;
    dispatch_async(_queue, ^{
        if (self->_registration && self->_removeHandler) {
            self->_removeHandler(self->_registration);
            self->_registration = NULL;
        }
    });
    if (self.onState) { self.onState(@"测试已停止", NO); }
}

/// 注册返回只代表完成客户端注册，不代表系统允许接收其他播放器的命令。
- (void)reportState:(NSString *)state running:(BOOL)running generation:(NSUInteger)generation {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self->_requested || self->_generation != generation) { return; }
        if (!running) { self->_requested = NO; }
        if (self.onState) { self.onState(state, running); }
    });
}

- (void)dealloc {
    // 排队的注册/注销任务会持有对象，运行到这里时不会再有队列任务访问注册标识。
    if (_registration && _removeHandler) { _removeHandler(_registration); }
    // 不卸载框架，避免系统尚未释放的回调引用已经卸载的代码。
}
@end
