import Foundation

/// 仅使用本进程的实时会话状态，不缓存上一次运行的连接结果。
enum DashCastCarPlayState: String, CaseIterable {
    case stopped, starting, running
}

enum DashCastProjectionState: String, CaseIterable {
    case disconnected, connecting, connected
}

/// 首页与快捷指令共用同一个会话控制对象。
@MainActor
protocol DashCastAutomationTarget: AnyObject {
    var automationCarPlayState: DashCastCarPlayState { get }
    var automationProjectionState: DashCastProjectionState { get }
    func prepareForAutomation()
    func automationStartCarPlay() throws
    func automationStopCarPlay()
    func automationConnectInstrument() throws
    func automationConnectInstrumentAndWait() async throws -> DashCastProjectionState
    func automationDisconnectInstrument()
    func automationCycleSecondaryScreen() async throws -> String
}

/// 查询不创建首页或触发启动自动连接；显式操作按当前状态去重。
@MainActor
final class DashCastAutomation<Target: DashCastAutomationTarget> {
    private let makeController: () -> Target
    private var target: Target?
    private var explicitlyControlled = false

    init(makeController: @escaping () -> Target) {
        self.makeController = makeController
    }

    var carPlayState: DashCastCarPlayState { target?.automationCarPlayState ?? .stopped }
    var projectionState: DashCastProjectionState { target?.automationProjectionState ?? .disconnected }

    func controllerForDisplay() -> Target {
        if let target { return target }
        let controller = makeController()
        target = controller
        if explicitlyControlled { controller.prepareForAutomation() }
        return controller
    }

    private func controllerForCommand() -> Target {
        explicitlyControlled = true
        if let target {
            target.prepareForAutomation()
            return target
        }
        return controllerForDisplay()
    }

    @discardableResult
    func startCarPlay() throws -> DashCastCarPlayState {
        let controller = controllerForCommand()
        if carPlayState == .stopped { try controller.automationStartCarPlay() }
        return carPlayState
    }

    @discardableResult
    func stopCarPlay() -> DashCastCarPlayState {
        explicitlyControlled = true
        if let target, carPlayState != .stopped {
            target.prepareForAutomation()
            target.automationStopCarPlay()
        }
        return carPlayState
    }

    @discardableResult
    func connectInstrument() throws -> DashCastProjectionState {
        let controller = controllerForCommand()
        if projectionState == .disconnected { try controller.automationConnectInstrument() }
        return projectionState
    }

    /// 自动化连接等待视频通道就绪，不以请求已派发代替连接成功。
    func connectInstrumentAndWait() async throws -> DashCastProjectionState {
        let controller = controllerForCommand()
        return try await controller.automationConnectInstrumentAndWait()
    }

    func cycleSecondaryScreen() async throws -> String {
        return try await controllerForCommand().automationCycleSecondaryScreen()
    }

    @discardableResult
    func disconnectInstrument() -> DashCastProjectionState {
        explicitlyControlled = true
        if let target, projectionState != .disconnected {
            target.prepareForAutomation()
            target.automationDisconnectInstrument()
        }
        return projectionState
    }
}
