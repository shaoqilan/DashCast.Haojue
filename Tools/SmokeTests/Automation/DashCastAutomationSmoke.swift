import Foundation

@MainActor
private final class AutomationTarget: DashCastAutomationTarget {
    var automationCarPlayState = DashCastCarPlayState.stopped
    var automationProjectionState = DashCastProjectionState.disconnected
    var prepared = false
    var starts = 0, stops = 0, connects = 0, disconnects = 0
    var rejectStart = false, rejectConnect = false
    var connectionResponsive = true
    enum Failure: Error { case invalidConfiguration }

    func prepareForAutomation() { prepared = true }
    func automationStartCarPlay() throws {
        if rejectStart { throw Failure.invalidConfiguration }
        starts += 1; automationCarPlayState = .starting
    }
    func automationStopCarPlay() {
        stops += 1; automationCarPlayState = .stopped
    }
    func automationConnectInstrument() throws {
        if rejectConnect { throw Failure.invalidConfiguration }
        connects += 1; automationProjectionState = .connecting
    }
    func automationConnectInstrumentAndWait() async throws -> DashCastProjectionState {
        if automationProjectionState == .connected && !connectionResponsive {
            automationProjectionState = .disconnected
        }
        if automationProjectionState == .connected { return .connected }
        if automationProjectionState == .disconnected { try automationConnectInstrument() }
        await Task.yield()
        try Task.checkCancellation()
        connectionResponsive = true
        automationProjectionState = .connected
        return .connected
    }
    func automationDisconnectInstrument() {
        disconnects += 1; automationProjectionState = .disconnected
    }
    func automationCycleSecondaryScreen() async throws -> String {
        return "CarPlay"
    }
}

@main
private enum DashCastAutomationSmoke {
    @MainActor
    static func main() async throws {
        var creations = 0
        let target = AutomationTarget()
        let session = DashCastAutomation {
            creations += 1
            return target
        }
        // 查询与已停止的停止操作不能创建会话、触发连接或加载首页。
        precondition(session.carPlayState == .stopped)
        precondition(session.projectionState == .disconnected)
        session.stopCarPlay(); session.disconnectInstrument()
        precondition(creations == 0 && target.starts == 0 && target.connects == 0)
        precondition(session.controllerForDisplay() === target)
        precondition(target.prepared && creations == 1)

        try session.startCarPlay(); try session.startCarPlay()
        precondition(session.carPlayState == .starting && target.starts == 1)
        target.automationCarPlayState = .running
        try session.startCarPlay()
        precondition(session.carPlayState == .running && target.starts == 1)
        try session.connectInstrument(); try session.connectInstrument()
        precondition(session.projectionState == .connecting && target.connects == 1)
        target.automationProjectionState = .connected
        try session.connectInstrument()
        precondition(session.projectionState == .connected && target.connects == 1)

        // 停止 CarPlay 保留仪表；断开仪表保留 CarPlay；重复停止不产生副作用。
        session.stopCarPlay(); session.stopCarPlay()
        precondition(target.stops == 1 && session.projectionState == .connected)
        try session.startCarPlay()
        session.disconnectInstrument(); session.disconnectInstrument()
        precondition(target.disconnects == 1 && session.carPlayState == .starting)
        precondition(session.controllerForDisplay() === target && creations == 1)

        // 配置失败向调用方抛出，不能伪报启动或连接成功。
        session.stopCarPlay(); target.rejectStart = true
        do {
            try session.startCarPlay()
            preconditionFailure("启动失败必须抛出错误")
        } catch AutomationTarget.Failure.invalidConfiguration {}
        precondition(session.carPlayState == .stopped)
        target.rejectConnect = true
        do {
            try session.connectInstrument()
            preconditionFailure("连接失败必须抛出错误")
        } catch AutomationTarget.Failure.invalidConfiguration {}
        precondition(session.projectionState == .disconnected)

        let normalTarget = AutomationTarget()
        let normalLaunch = DashCastAutomation { normalTarget }
        _ = normalLaunch.controllerForDisplay()
        precondition(!normalTarget.prepared, "普通打开 App 仍应保留原启动自动连接逻辑")
        target.rejectConnect = false
        let connected = try await session.connectInstrumentAndWait()
        precondition(connected == .connected && session.projectionState == .connected)
        let count = target.connects
        _ = try await session.connectInstrumentAndWait()
        precondition(target.connects == count)

        target.connectionResponsive = false
        precondition(session.projectionState == .connected, "Reproduce the pending disconnect callback")
        let reconnected = try await session.connectInstrumentAndWait()
        precondition(reconnected == .connected && target.connects == count + 1 && target.connectionResponsive)
        print("PASS: async automation rechecks cached connected status, reuses live connections and replaces stale ones")
        print("PASS: automation cold queries, session reuse, idempotent commands, state transitions and errors")
    }
}
