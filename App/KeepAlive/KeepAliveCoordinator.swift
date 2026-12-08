import UIKit

/// 保活方式共用的生命周期与实际运行状态接口。
protocol KeepAliveMethod: AnyObject {
    var isRunning: Bool { get }
    var diagnosticSummary: String { get }
    var onRunningChanged: ((Bool) -> Void)? { get set }

    func update(_ context: KeepAliveContext, event: KeepAliveEvent, reason: String)
}

/// 汇总仪表和 CarPlay 的会话需求，统一更新保活服务和首页提示。
final class KeepAliveCoordinator {
    private let audio: SilentAudioKeepAlive
    private let experiment = CarPlayBackgroundExperiment()
    private let methods: [any KeepAliveMethod]
    private var context: KeepAliveContext?
    private var experimentRunning: Bool?
    private var reportedRunning = false
    private var reportedAudioRunning = false
    private var carPlayWasRunning = false
    private var updatingMethods = false

    var onRunningChanged: ((Bool) -> Void)?
    var onAudioBecameAvailable: (() -> Void)?

    init() {
        let audio = SilentAudioKeepAlive()
        self.audio = audio
        methods = [audio, LocationKeepAlive()]
        for method in methods {
            method.onRunningChanged = { [weak self] _ in self?.publishRunningState() }
        }
        audio.onLog = { RuntimeDiagnostics.shared.record("[静音保活] " + $0) }
        experiment.onLog = { RuntimeDiagnostics.shared.record("[后台实验] " + $0) }
    }

    var diagnosticSummary: String {
        return ([experiment.diagnosticSummary] + methods.map(\.diagnosticSummary)).joined(separator: " ")
    }

    func recoverAudioAfterListenerInterruption() {
        audio.recoverAfterListenerInterruption()
    }

    /// 连接仪表和启动 CarPlay 共用一个会话需求，需求未变时无需再次发起启动。
    func update(settings: InstrumentSettings, instrumentActive: Bool, carPlayRunning: Bool,
                event: KeepAliveEvent = .stateChanged, reason: String) {
        dispatchPrecondition(condition: .onQueue(.main))
        let next = KeepAliveContext(settings: settings, instrumentActive: instrumentActive, carPlayRunning: carPlayRunning)
        let configurationChanged = context != next
        if next.needsUpdate(after: context, event: event) {
            context = next
            updatingMethods = true
            for method in methods {
                method.update(next, event: event, reason: reason)
            }
            updatingMethods = false
            publishRunningState()
        }

        let shouldRunExperiment = carPlayRunning && settings.liveActivityKeepAlive
        // 首次同步时，结束上次进程可能遗留的实时活动。
        if shouldRunExperiment != experimentRunning {
            experimentRunning = shouldRunExperiment
            if shouldRunExperiment { experiment.start() }
            else { experiment.stop() }
        }
        if carPlayRunning && (!carPlayWasRunning || (configurationChanged && event == .stateChanged)) {
            RuntimeDiagnostics.shared.record("后台配置：实时活动BLE=\(settings.liveActivityKeepAlive) 静音音频=\(settings.silentAudioKeepAlive) 定位保活=\(settings.locationKeepAlive)")
        }
        carPlayWasRunning = carPlayRunning
    }

    func updateExperimentPresentation(phase: String, instrument: String, music: String) {
        experiment.update(phase: phase, instrument: instrument, music: music)
    }

    private func publishRunningState() {
        guard !updatingMethods else { return }
        let audioRunning = audio.isRunning
        if reportedAudioRunning != audioRunning {
            reportedAudioRunning = audioRunning
            if audioRunning { onAudioBecameAvailable?() }
        }
        let running = methods.contains(where: \.isRunning)
        guard running != reportedRunning else { return }
        reportedRunning = running
        onRunningChanged?(running)
    }
}
