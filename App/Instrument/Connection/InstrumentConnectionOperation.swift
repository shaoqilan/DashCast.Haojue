import Foundation

/// 主线程管理一次有限连接操作；多次自动化共享结果，取消一个调用方不影响其他等待者。
@MainActor
final class InstrumentConnectionOperation {
    enum Failure: Error, LocalizedError {
        case timeout, backgroundExpired, stopped(String)
        var errorDescription: String? {
            switch self {
            case .timeout: return "连接仪表超时，请确认手机已接入仪表 Wi-Fi 后重试。"
            case .backgroundExpired: return "系统分配的后台连接时间已用尽；本次连接已停止，请解锁或接入仪表 Wi-Fi 后重试。"
            case .stopped(let reason): return reason
            }
        }
    }
    private let timeout: Duration
    private let retryDelay: Duration
    private let maximumAttempts: Int
    private let clock = ContinuousClock()
    private var deadline: ContinuousClock.Instant?
    private var run = UUID()
    private var deadlineTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]
    private var automationOwned = false
    private(set) var isActive = false
    private(set) var attempts = 0
    var onAttempt: ((Int, TimeInterval) -> Void)?
    var onFinished: ((Result<Void, Error>) -> Void)?
    var onLog: ((String) -> Void)?

    init(timeout: Duration = .seconds(90), maximumAttempts: Int = 3, retryDelay: Duration = .seconds(2)) {
        precondition(maximumAttempts > 0)
        self.timeout = timeout; self.maximumAttempts = maximumAttempts; self.retryDelay = retryDelay
    }
    func start(automationOwned: Bool = false) {
        guard !isActive else { return }
        isActive = true; attempts = 0; self.automationOwned = automationOwned
        run = UUID(); let token = run
        let deadline = clock.now.advanced(by: timeout); self.deadline = deadline
        deadlineTask = Task { [weak self, clock] in
            do { try await clock.sleep(until: deadline) } catch { return }
            guard let self, self.run == token, self.isActive else { return }
            self.finish(.failure(Failure.timeout))
        }
        beginAttempt()
    }
    var remaining: TimeInterval {
        guard let deadline else { return 0 }
        let duration = clock.now.duration(to: deadline).components
        return max(0, Double(duration.seconds) + Double(duration.attoseconds) / 1e18)
    }
    private func beginAttempt() {
        guard isActive else { return }
        guard remaining > 0 else { finish(.failure(Failure.timeout)); return }
        attempts += 1
        onLog?("连接轮次 \(attempts)/\(maximumAttempts)，总剩余 \(Int(remaining.rounded(.up))) 秒。")
        onAttempt?(attempts, remaining)
    }
    /// 重试沿用同一总期限，不追加后台额度；连续错误只安排一个重试。
    func retry(after error: Error) {
        guard isActive, retryTask == nil else { return }
        guard attempts < maximumAttempts else { finish(.failure(error)); return }
        guard remaining > 0 else { finish(.failure(Failure.timeout)); return }
        onLog?("本轮未连接：\(error.localizedDescription)；稍后重新检查网络和仪表。")
        let token = run
        retryTask = Task { [weak self, clock, retryDelay] in
            do { try await clock.sleep(for: retryDelay) } catch { return }
            guard let self, self.run == token, self.isActive else { return }
            self.retryTask = nil; self.beginAttempt()
        }
    }
    func finish(_ result: Result<Void, Error>) {
        guard isActive else { return }
        isActive = false; run = UUID(); deadline = nil
        deadlineTask?.cancel(); deadlineTask = nil
        retryTask?.cancel(); retryTask = nil
        automationOwned = false
        let pending = Array(waiters.values); waiters.removeAll()
        onFinished?(result)
        for waiter in pending { waiter.resume(with: result) }
    }
    /// 等待真实结果；start 抛错不会挂起调用方，也不会创建额外连接。
    func waitForConnection(start: () throws -> Void) async throws {
        let waiter = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled { continuation.resume(throwing: CancellationError()); return }
                waiters[waiter] = continuation
                do {
                    if !isActive { try start() }
                    if !isActive, let pending = waiters.removeValue(forKey: waiter) {
                        pending.resume(throwing: Failure.stopped("连接未能启动。"))
                    }
                } catch {
                    waiters.removeValue(forKey: waiter)?.resume(throwing: error)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancelWaiter(waiter) }
        }
    }
    private func cancelWaiter(_ id: UUID) {
        guard let waiter = waiters.removeValue(forKey: id) else { return }
        waiter.resume(throwing: CancellationError())
        if isActive && automationOwned && waiters.isEmpty { finish(.failure(CancellationError())) }
    }
}
