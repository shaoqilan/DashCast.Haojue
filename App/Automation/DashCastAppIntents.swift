import AppIntents

extension DashCastCarPlayState: AppEnum {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "CarPlay 状态"
    static var caseDisplayRepresentations: [DashCastCarPlayState: DisplayRepresentation] = [
        .stopped: "未启动", .starting: "启动中", .running: "已启动"
    ]
}

extension DashCastProjectionState: AppEnum {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "投屏状态"
    static var caseDisplayRepresentations: [DashCastProjectionState: DisplayRepresentation] = [
        .disconnected: "未连接", .connecting: "连接中", .connected: "已连接"
    ]
}

/// 快捷指令可用此状态区分排队中的请求和已启动的监听。
enum DashCastButtonListeningState: String, AppEnum {
    case stopped, waiting, running, inactiveDevice

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "媒体按键状态"
    static var caseDisplayRepresentations: [DashCastButtonListeningState: DisplayRepresentation] = [
        .stopped: "未开启", .waiting: "等待音频恢复", .running: "已开启", .inactiveDevice: "当前设备不适用"
    ]
}

extension CarPlayShortcut: AppEnum {
    public static var typeDisplayRepresentation: TypeDisplayRepresentation { "CarPlay 快捷操作" }
    public static var caseDisplayRepresentations: [CarPlayShortcut: DisplayRepresentation] {
        [
            .home: "主屏幕", .maps: "地图", .media: "媒体",
            .previousItem: "上一项", .select: "确认", .nextItem: "下一项",
            .previous: "上一曲", .playPause: "播放/暂停", .next: "下一曲"
        ]
    }
}

/// 每个自动化请求及其同步错误均写入现有文件日志，不记录网络密码或认证材料。
@MainActor
private func runDashCastAutomation<Value>(_ title: String, operation: () throws -> Value) throws -> Value {
    RuntimeDiagnostics.shared.record("[快捷指令] 开始：" + title)
    do {
        let value = try operation()
        if title == "连接仪表", let state = value as? DashCastProjectionState, state == .connecting {
            RuntimeDiagnostics.shared.record("[快捷指令] 连接请求已派发，状态=connecting；本操作已返回，尚未完成网络等待或仪表握手。")
        } else {
            RuntimeDiagnostics.shared.record("[快捷指令] 完成：\(title)，状态=\(value)")
        }
        return value
    } catch {
        RuntimeDiagnostics.shared.record("[快捷指令] 失败：\(title)，\(error.localizedDescription)")
        throw error
    }
}

struct GetDashCastCarPlayStateIntent: AppIntent {
    static var title: LocalizedStringResource = "获取当前 CarPlay 状态"
    static var description = IntentDescription("返回本进程实时状态；不会启动 CarPlay 或自动连接仪表。")
    static var openAppWhenRun: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<DashCastCarPlayState> {
        let state = try runDashCastAutomation("获取当前 CarPlay 状态") { DashCastAutomationAccess.session.carPlayState }
        return .result(value: state)
    }
}

/// 向系统声明启动 CarPlay 时的音频播放意图，静音保活仍由用户设置决定。
struct StartDashCastCarPlayIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "启动 CarPlay"
    static var description = IntentDescription("使用已保存配置启动；已启动或启动中时不重复执行。返回启动请求后的实时状态，不代表握手已经完成。")
    static var openAppWhenRun: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<DashCastCarPlayState> {
        let state = try runDashCastAutomation("启动 CarPlay") { try DashCastAutomationAccess.session.startCarPlay() }
        return .result(value: state)
    }
}

struct StopDashCastCarPlayIntent: AppIntent {
    static var title: LocalizedStringResource = "停止 CarPlay"
    static var description = IntentDescription("停止 CarPlay，保留仪表连接并发送未开启画面；已停止时不重复操作。")
    static var openAppWhenRun: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<DashCastCarPlayState> {
        let state = try runDashCastAutomation("停止 CarPlay") { DashCastAutomationAccess.session.stopCarPlay() }
        return .result(value: state)
    }
}

struct GetDashCastProjectionStateIntent: AppIntent {
    static var title: LocalizedStringResource = "获取当前投屏状态"
    static var description = IntentDescription("返回仪表视频通道的连接状态；已连接可显示 CarPlay 或未开启占位画面，不代表画面持续更新。")
    static var openAppWhenRun: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<DashCastProjectionState> {
        let state = try runDashCastAutomation("获取当前投屏状态") { DashCastAutomationAccess.session.projectionState }
        return .result(value: state)
    }
}

/// 连接成功后可能按设置启动 CarPlay 和静音保活，因此声明音频播放意图。
struct ConnectDashCastInstrumentIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "连接仪表"
    static var description = IntentDescription("使用保存的网络配置限时等待并重试连接；成功返回已连接，失败或超时抛出错误。重复触发共享当前连接，不重复建链。")
    static var openAppWhenRun: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<DashCastProjectionState> {
        RuntimeDiagnostics.shared.record("[快捷指令] 开始：连接仪表，等待实际连接结果；总期限 90 秒，后台期限以系统分配为准。")
        do {
            let state = try await DashCastAutomationAccess.session.connectInstrumentAndWait()
            RuntimeDiagnostics.shared.record("[快捷指令] 完成：连接仪表，状态=\(state)")
            return .result(value: state)
        } catch {
            RuntimeDiagnostics.shared.record("[快捷指令] 失败或取消：连接仪表，\(error.localizedDescription)")
            throw error
        }
    }
}

struct DisconnectDashCastInstrumentIntent: AppIntent {
    static var title: LocalizedStringResource = "断开仪表"
    static var description = IntentDescription("取消网络等待、发现和仪表连接；保留 CarPlay。已断开时不重复操作。")
    static var openAppWhenRun: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<DashCastProjectionState> {
        let state = try runDashCastAutomation("断开仪表") { DashCastAutomationAccess.session.disconnectInstrument() }
        return .result(value: state)
    }
}

struct CycleDashCastSecondaryScreenIntent: AppIntent {
    static var title: LocalizedStringResource = "切换副屏"
    static var description = IntentDescription("按副屏编排切换到下一个视频源，包含 CarPlay，并返回切换后的名称。")
    static var openAppWhenRun: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        do {
            let source = try await DashCastAutomationAccess.session.cycleSecondaryScreen()
            RuntimeDiagnostics.shared.record("[快捷指令] 完成：切换副屏")
            return .result(value: source)
        } catch {
            RuntimeDiagnostics.shared.record("[快捷指令] 切换副屏失败：\(error.localizedDescription)")
            throw error
        }
    }
}

/// 向当前 CarPlay 会话提交首页快捷操作。
struct PerformDashCastCarPlayShortcutIntent: AppIntent {
    static var title: LocalizedStringResource = "执行 CarPlay 快捷操作"
    static var description = IntentDescription("选择首页的九种快捷操作之一，需要 CarPlay 画面和按键通道已就绪。")
    static var openAppWhenRun: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Parameter(title: "操作")
    var shortcut: CarPlayShortcut

    static var parameterSummary: some ParameterSummary {
        Summary("执行 CarPlay 快捷操作 \(\.$shortcut)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        _ = try runDashCastAutomation("执行 CarPlay 快捷操作：\(shortcut.title)") {
            guard DashCastAutomationAccess.requestCarPlayShortcut(shortcut) else {
                throw ConfigurationError("CarPlay 快捷操作未就绪，请先开启 CarPlay 并等待画面出现。")
            }
            return "已提交"
        }
        return .result()
    }
}

/// 启动设置中的媒体按键；保留原 Intent 标识以兼容已有快捷指令。
/// 保留音频播放意图，以支持后台开启媒体按键。
struct StartDashCastMediaButtonTestIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "开启媒体按键"
    static var description = IntentDescription("映射设备为媒体按键时开启监听，可能需要等待音频恢复。")
    static var openAppWhenRun: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let status = try runDashCastAutomation("开启媒体按键") {
            return try DashCastAutomationAccess.buttonListener.enableMediaListeningFromAutomation().rawValue
        }
        return .result(value: status)
    }
}

/// 关闭设置中的媒体按键并释放媒体音频会话。
struct StopDashCastButtonListeningIntent: AppIntent {
    static var title: LocalizedStringResource = "关闭媒体按键"
    static var description = IntentDescription("映射设备为媒体按键时停止监听并释放音频会话，按设置尝试恢复播放。")
    static var openAppWhenRun: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @MainActor
    func perform() async throws -> some IntentResult {
        _ = try runDashCastAutomation("关闭媒体按键") {
            guard ButtonMappingDevice.current == .media else { return "当前映射设备为蓝牙外设，已跳过" }
            try DashCastAutomationAccess.buttonListener.disableMediaListening()
            return "媒体按键已关闭"
        }
        return .result()
    }
}

/// 查询本进程的媒体按键状态，不申请音频或启动监听。
struct GetDashCastButtonListeningStateIntent: AppIntent {
    static var title: LocalizedStringResource = "获取媒体按键状态"
    static var description = IntentDescription("返回媒体监听状态；映射设备为蓝牙外设时返回当前设备不适用。")
    static var openAppWhenRun: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<DashCastButtonListeningState> {
        let state = try runDashCastAutomation("获取媒体按键状态") {
            guard ButtonMappingDevice.current == .media else { return DashCastButtonListeningState.inactiveDevice }
            let listener = DashCastAutomationAccess.buttonListener
            if listener.isStartPending { return DashCastButtonListeningState.waiting }
            if listener.isMediaListening { return DashCastButtonListeningState.running }
            return DashCastButtonListeningState.stopped
        }
        return .result(value: state)
    }
}

/// 将常用操作及首页九种快捷操作提供给快捷指令和 Siri。
struct DashCastAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: GetDashCastCarPlayStateIntent(), phrases: ["查询 \(.applicationName) 的 CarPlay 状态"],
                    shortTitle: "CarPlay 状态", systemImageName: "car")
        AppShortcut(intent: StartDashCastCarPlayIntent(), phrases: ["启动 \(.applicationName) 的 CarPlay"],
                    shortTitle: "启动 CarPlay", systemImageName: "play.circle")
        AppShortcut(intent: StopDashCastCarPlayIntent(), phrases: ["停止 \(.applicationName) 的 CarPlay"],
                    shortTitle: "停止 CarPlay", systemImageName: "stop.circle")
        AppShortcut(intent: GetDashCastProjectionStateIntent(), phrases: ["查询 \(.applicationName) 的投屏状态"],
                    shortTitle: "投屏状态", systemImageName: "display")
        AppShortcut(intent: ConnectDashCastInstrumentIntent(), phrases: ["连接 \(.applicationName) 的仪表"],
                    shortTitle: "连接仪表", systemImageName: "link")
        AppShortcut(intent: DisconnectDashCastInstrumentIntent(), phrases: ["断开 \(.applicationName) 的仪表"],
                    shortTitle: "断开仪表", systemImageName: "xmark.circle")
        AppShortcut(intent: PerformDashCastCarPlayShortcutIntent(),
                    phrases: ["执行 \(.applicationName) 的 \(\.$shortcut)"],
                    shortTitle: "CarPlay 快捷操作", systemImageName: "car")
        AppShortcut(intent: StartDashCastMediaButtonTestIntent(),
                    phrases: ["开启 \(.applicationName) 的媒体按键"],
                    shortTitle: "开启媒体按键", systemImageName: "waveform")
        AppShortcut(intent: StopDashCastButtonListeningIntent(),
                    phrases: ["关闭 \(.applicationName) 的媒体按键"],
                    shortTitle: "关闭媒体按键", systemImageName: "stop.circle")
        AppShortcut(intent: GetDashCastButtonListeningStateIntent(),
                    phrases: ["查询 \(.applicationName) 的媒体按键状态"],
                    shortTitle: "获取媒体按键状态", systemImageName: "waveform")
    }
}
