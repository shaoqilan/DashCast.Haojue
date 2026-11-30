import Foundation

@main
@MainActor
private enum InstrumentConnectionOperationSmoke {
    static func main() async throws {
        // 两个调用方共用一次启动；只有真实成功才恢复 continuation。
        let shared = InstrumentConnectionOperation(timeout: .seconds(2))
        var starts = 0
        let first = Task { try await shared.waitForConnection { starts += 1; shared.start(automationOwned: true) } }
        let second = Task { try await shared.waitForConnection { starts += 1; shared.start(automationOwned: true) } }
        for _ in 0..<10 { await Task.yield() }
        precondition(starts == 1 && shared.isActive)
        first.cancel()
        do { try await first.value; fatalError("Cancelled caller succeeded") } catch is CancellationError {}
        precondition(shared.isActive, "Other caller must retain the shared attempt")
        shared.finish(.success(()))
        try await second.value
        precondition(!shared.isActive)
        shared.finish(.failure(InstrumentConnectionOperation.Failure.timeout))

        let owned = InstrumentConnectionOperation()
        let owner = Task { try await owned.waitForConnection { owned.start(automationOwned: true) } }
        for _ in 0..<10 { await Task.yield() }
        owner.cancel()
        do { try await owner.value; fatalError("Last cancelled caller succeeded") } catch is CancellationError {}
        for _ in 0..<10 { await Task.yield() }
        precondition(!owned.isActive, "Cancelling last automation owner must stop the pending connection")

        let manual = InstrumentConnectionOperation()
        manual.start()
        let attached = Task { try await manual.waitForConnection { fatalError("Duplicated manual connection") } }
        for _ in 0..<10 { await Task.yield() }
        attached.cancel()
        do { try await attached.value; fatalError("Cancelled attached caller succeeded") } catch is CancellationError {}
        precondition(manual.isActive, "Caller cancellation must not cancel a manually started connection")
        manual.finish(.failure(InstrumentConnectionOperation.Failure.stopped("manual cancelled")))

        let retries = InstrumentConnectionOperation(timeout: .seconds(2), maximumAttempts: 3, retryDelay: .zero)
        var rounds: [Int] = []
        retries.onAttempt = { round, _ in
            rounds.append(round)
            retries.retry(after: InstrumentConnectionOperation.Failure.stopped("network unavailable"))
            retries.retry(after: InstrumentConnectionOperation.Failure.stopped("duplicate failure"))
        }
        do {
            try await retries.waitForConnection { retries.start(automationOwned: true) }
            fatalError("Retry exhaustion succeeded")
        } catch {}
        precondition(rounds == [1,2,3] && !retries.isActive)

        let limited = InstrumentConnectionOperation(timeout: .milliseconds(30))
        do {
            try await limited.waitForConnection { limited.start(automationOwned: true) }
            fatalError("Timeout succeeded")
        } catch InstrumentConnectionOperation.Failure.timeout {}
        precondition(!limited.isActive)

        let expired = InstrumentConnectionOperation(timeout: .seconds(2))
        expired.onAttempt = { _, _ in expired.finish(.failure(InstrumentConnectionOperation.Failure.backgroundExpired)) }
        do {
            try await expired.waitForConnection { expired.start(automationOwned: true) }
            fatalError("Background expiry succeeded")
        } catch InstrumentConnectionOperation.Failure.backgroundExpired {}

        let invalid = InstrumentConnectionOperation()
        do {
            try await invalid.waitForConnection { throw InstrumentConnectionOperation.Failure.stopped("invalid configuration") }
            fatalError("Invalid configuration succeeded")
        } catch {}
        precondition(!invalid.isActive)
        print("PASS: shared actual-result wait, duplicate suppression, isolated cancellation, manual ownership, three bounded retries, total timeout, background expiry and configuration failure")
    }
}
