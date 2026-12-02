#import "MediaRemoteCommandProbe.h"
#import <dlfcn.h>

// ABI 参考 WebKit Source/WebCore/PAL/pal/spi/mac/MediaRemoteSPI.h。
typedef void (^ProbeCommandHandler)(uint32_t, CFDictionaryRef, void (^)(CFArrayRef));
typedef void *(*ProbeAddHandler)(ProbeCommandHandler);
typedef void (*ProbeRemoveHandler)(void *);
typedef CFTypeRef (*ProbeGetOrigin)(void);
typedef void (*ProbeGetSupported)(CFTypeRef, dispatch_queue_t, void (^)(CFArrayRef));
typedef void (*ProbeSetSupported)(CFArrayRef, CFTypeRef, dispatch_queue_t, void (^)(uint32_t));
typedef CFTypeRef (*ProbeCreateCommand)(CFAllocatorRef);
typedef void (*ProbeSetCommand)(CFTypeRef, uint32_t);
typedef void (*ProbeEnableCommand)(CFTypeRef, Boolean);

@implementation MediaRemoteCommandProbe {
    dispatch_queue_t _queue;
    void *_framework;
    void *_registration;
    ProbeAddHandler _addHandler;
    ProbeRemoveHandler _removeHandler;
    // 仅由主队列读写，用于丢弃停止前已经排队的回调。
    NSUInteger _generation;
    BOOL _requested;
    BOOL _stopping;
    // 下列状态仅由探测队列访问。
    NSUInteger _workGeneration;
    BOOL _awaitingSnapshot;
    BOOL _awaitingDeclaration;
    NSArray *_previousCommands;
    CFTypeRef _origin;
    ProbeSetSupported _setSupported;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("DashCast.media-remote-probe", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

/// 动态加载并注册，不激活音频、不设置 Now Playing、不发送媒体命令。
- (void)startWithSupportedCommands:(BOOL)declareCommands {
    NSAssert(NSThread.isMainThread, @"主队列启动测试");
    if (_requested || _stopping) { return; }
    _requested = YES;
    NSUInteger generation = ++_generation;
    if (self.onState) { self.onState(@"正在加载接收接口…", NO); }
    dispatch_async(_queue, ^{
        self->_workGeneration = generation;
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
        if (self->_registration && declareCommands) {
            [self declareSupportedCommands:generation];
        }
    });
}

/// 注销与注册使用同一队列，切换标签页不会自动结束测试。
- (void)stop {
    NSAssert(NSThread.isMainThread, @"主队列停止测试");
    if (_stopping) { return; }
    _requested = NO;
    _stopping = YES;
    NSUInteger generation = ++_generation;
    if (self.onState) { self.onState(@"正在停止并恢复命令声明…", YES); }
    dispatch_async(_queue, ^{
        self->_workGeneration = generation;
        self->_awaitingSnapshot = NO;
        self->_awaitingDeclaration = NO;
        if (self->_registration && self->_removeHandler) {
            self->_removeHandler(self->_registration);
            self->_registration = NULL;
        }
        if (self->_previousCommands && self->_origin && self->_setSupported) {
            self->_setSupported((__bridge CFArrayRef)self->_previousCommands, self->_origin, self->_queue, ^(uint32_t error) {
                if (self->_workGeneration != generation) { return; }
                if (!error) {
                    self->_previousCommands = nil;
                    CFRelease(self->_origin);
                    self->_origin = NULL;
                }
                [self finishStop:generation error:error ? [NSString stringWithFormat:@"恢复命令声明失败（%u），点击停止重试", error] : nil];
            });
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), self->_queue, ^{
                [self finishStop:generation error:@"恢复命令声明未收到回执，点击停止重试"];
            });
        } else {
            [self finishStop:generation error:nil];
        }
    });
}

/// 先保存进程原有声明，成功读取后才提交对照测试命令；不改变 Now Playing。
- (void)declareSupportedCommands:(NSUInteger)generation {
    ProbeGetOrigin getOrigin = (ProbeGetOrigin)dlsym(_framework, "MRMediaRemoteGetLocalOrigin");
    ProbeGetSupported getSupported = (ProbeGetSupported)dlsym(_framework, "MRMediaRemoteGetSupportedCommandsForOrigin");
    _setSupported = (ProbeSetSupported)dlsym(_framework, "MRMediaRemoteSetSupportedCommands");
    ProbeCreateCommand createCommand = (ProbeCreateCommand)dlsym(_framework, "MRMediaRemoteCommandInfoCreate");
    ProbeSetCommand setCommand = (ProbeSetCommand)dlsym(_framework, "MRMediaRemoteCommandInfoSetCommand");
    ProbeEnableCommand enableCommand = (ProbeEnableCommand)dlsym(_framework, "MRMediaRemoteCommandInfoSetEnabled");
    if (!getOrigin || !getSupported || !_setSupported || !createCommand || !setCommand || !enableCommand) {
        [self reportState:@"回调已注册；缺少命令声明接口，未声明命令" running:YES generation:generation];
        return;
    }
    CFTypeRef origin = getOrigin();
    if (!origin) {
        [self reportState:@"回调已注册；无法取得本地 Origin，未声明命令" running:YES generation:generation];
        return;
    }
    [self reportState:@"回调已注册；正在读取原有命令声明…" running:YES generation:generation];
    _awaitingSnapshot = YES;
    getSupported(origin, _queue, ^(CFArrayRef previous) {
        if (self->_workGeneration != generation || !self->_awaitingSnapshot) { return; }
        self->_awaitingSnapshot = NO;
        if (!previous) {
            [self reportState:@"读取原有命令声明失败；仅保留回调测试" running:YES generation:generation];
            return;
        }
        NSMutableArray *commands = [NSMutableArray array];
        for (NSNumber *number in @[@0, @1, @2, @3, @4, @5, @8, @9, @10, @11]) {
            CFTypeRef info = createCommand(kCFAllocatorDefault);
            if (!info) {
                [self reportState:@"创建命令声明失败；仅保留回调测试" running:YES generation:generation];
                return;
            }
            setCommand(info, number.unsignedIntValue);
            enableCommand(info, true);
            [commands addObject:CFBridgingRelease(info)];
        }
        self->_previousCommands = [(__bridge NSArray *)previous copy];
        self->_origin = CFRetain(origin);
        self->_awaitingDeclaration = YES;
        [self reportState:@"回调已注册；已提交命令声明，等待系统回执…" running:YES generation:generation];
        self->_setSupported((__bridge CFArrayRef)commands, origin, self->_queue, ^(uint32_t error) {
            if (self->_workGeneration != generation) { return; }
            self->_awaitingDeclaration = NO;
            NSString *state = error ? [NSString stringWithFormat:@"命令声明被系统拒绝（%u）；回调仍保留", error] : @"回调已注册，媒体命令声明已获系统回执，等待命令";
            [self reportState:state running:YES generation:generation];
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), self->_queue, ^{
            if (self->_workGeneration != generation || !self->_awaitingDeclaration) { return; }
            self->_awaitingDeclaration = NO;
            [self reportState:@"命令声明未收到系统回执；不能确认已生效" running:YES generation:generation];
        });
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), _queue, ^{
        if (self->_workGeneration != generation || !self->_awaitingSnapshot) { return; }
        self->_awaitingSnapshot = NO;
        [self reportState:@"读取原有声明超时；未声明命令，仅保留回调测试" running:YES generation:generation];
    });
}

/// 恢复成功后才允许开始下一轮；失败时保留备份供手动重试。
- (void)finishStop:(NSUInteger)generation error:(NSString *)error {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_generation != generation || !self->_stopping) { return; }
        self->_stopping = NO;
        self->_requested = error != nil;
        if (self.onState) { self.onState(error ?: @"测试已停止，原有命令声明已保留或恢复", error != nil); }
    });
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
    if (_previousCommands && _origin && _setSupported) {
        _setSupported((__bridge CFArrayRef)_previousCommands, _origin, NULL, nil);
    }
    if (_origin) { CFRelease(_origin); }
    // 不卸载框架，避免系统尚未释放的回调引用已经卸载的代码。
}
@end
