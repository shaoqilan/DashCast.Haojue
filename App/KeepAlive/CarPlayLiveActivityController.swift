import Foundation

#if os(iOS) && !targetEnvironment(macCatalyst)
import ActivityKit
import UIKit

/// 由主队列管理单次投屏实时活动；异步结束仅作用于捕获的旧活动。
final class CarPlayLiveActivityController {
    var onLog: ((String) -> Void)?
    var onStateChanged: ((Bool) -> Void)?
    private(set) var isActive = false
    private var activity: Activity<CarPlayActivityAttributes>?
    private var observer: Task<Void, Never>?
    private var updateTask: Task<Void, Never>?
    private var state = CarPlayActivityAttributes.ContentState(phase: "正在连接 CarPlay", instrument: "仪表未连接", music: "播放状态未知", bluetooth: "蓝牙准备中")

    func start() {
        dispatchPrecondition(condition: .onQueue(.main))
        stop()
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { onLog?("实时活动未获允许，请在系统设置中允许仪表投屏的实时活动。"); return }
        guard UIApplication.shared.applicationState != .background else { onLog?("应用已在后台，跳过创建实时活动；请在前台手动开启 CarPlay。"); return }
        do {
            let value = try Activity.request(attributes: CarPlayActivityAttributes(sessionID: UUID(), startedAt: Date()),
                content: ActivityContent(state: state, staleDate: nil), pushType: nil)
            activity = value; isActive = true; onStateChanged?(true)
            onLog?("CarPlay 实时活动已启动；灵动岛由系统决定显示，实时活动本身不保证投屏持续运行。")
            observer = Task { @MainActor [weak self] in
                for await status in value.activityStateUpdates {
                    guard !Task.isCancelled, let self, self.activity?.id == value.id else { return }
                    let active = status == .active || status == .stale
                    guard active != self.isActive else { continue }
                    self.isActive = active; self.onStateChanged?(active)
                    self.onLog?("实时活动状态变化：\(status)；后台实验状态已同步。")
                }
            }
        } catch { onLog?("实时活动启动失败：\(error.localizedDescription)") }
    }

    func update(phase: String, instrument: String, music: String, bluetooth: String) {
        dispatchPrecondition(condition: .onQueue(.main))
        let next = CarPlayActivityAttributes.ContentState(phase: phase, instrument: instrument, music: music, bluetooth: bluetooth)
        guard next != state else { return }
        state = next
        guard isActive, let activity else { return }
        let previous = updateTask
        updateTask = Task { @MainActor [weak self] in
            await previous?.value
            guard !Task.isCancelled, let self, self.isActive, self.activity?.id == activity.id else { return }
            await activity.update(ActivityContent(state: next, staleDate: nil))
        }
    }

    func stop() {
        dispatchPrecondition(condition: .onQueue(.main))
        observer?.cancel(); observer = nil; updateTask?.cancel(); updateTask = nil
        activity = nil; isActive = false; onStateChanged?(false)
        let previous = Activity<CarPlayActivityAttributes>.activities
        guard !previous.isEmpty else { return }
        Task { @MainActor in
            for value in previous { await value.end(nil, dismissalPolicy: .immediate) }
        }
        onLog?("CarPlay 实时活动已请求立即结束。")
    }
}
#else
final class CarPlayLiveActivityController {
    var onLog: ((String) -> Void)?
    var onStateChanged: ((Bool) -> Void)?
    var isActive: Bool { false }
    func start() { onLog?("此运行环境不支持 CarPlay 实时活动。") }
    func stop() {}
    func update(phase: String, instrument: String, music: String, bluetooth: String) {}
}
#endif
