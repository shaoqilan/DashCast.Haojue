/// 保活服务只接收实际会话需求，不区分是哪条连接流程触发的。
struct KeepAliveContext: Equatable {
    let sessionActive: Bool
    let silentAudioRequested: Bool
    let locationEnabled: Bool

    init(settings: InstrumentSettings, instrumentActive: Bool, carPlayRunning: Bool) {
        sessionActive = instrumentActive || carPlayRunning
        silentAudioRequested = settings.silentAudioKeepAlive && sessionActive
        locationEnabled = settings.locationKeepAlive
    }

    /// 会话状态未变时跳过重复更新，前后台事件仍可以触发平台特定的恢复检查。
    func needsUpdate(after previous: KeepAliveContext?, event: KeepAliveEvent) -> Bool {
        return self != previous || event != .stateChanged
    }
}

enum KeepAliveEvent: Equatable {
    case stateChanged
    case enteredForeground
    case leavingForeground
    case locationEnabledByUser
}
