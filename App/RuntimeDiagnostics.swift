import Foundation

/// 将显式运行状态直接写入会话日志，不接收认证或网络密码。
final class RuntimeDiagnostics {
    static let shared = RuntimeDiagnostics()
    private init() {}
    func record(_ message: String) {
        DiagnosticFileLog.shared.append("[运行] " + message)
    }
}

/// 汇总视频各环节的事件，每个采样窗口只写一条日志。
final class VideoFrameDiagnostics {
    struct Counts {
        var received = 0
        var mainQueueDropped = 0
        var processed = 0
        var transcodeQueueDropped = 0
        var frameRateSkipped = 0
        var encoded = 0
        var passthrough = 0
        var nonemptyReplies = 0
        var emptyReplies = 0
    }

    struct Sample {
        let duration: TimeInterval
        let counts: Counts

        var logMessage: String {
            let seconds = String(format: "%.1f", duration)
            return "视频分段统计 窗口=\(seconds)s 网络访问单元=\(counts.received)"
                + " 主队列满丢弃=\(counts.mainQueueDropped) 主线程处理帧=\(counts.processed)"
                + " 仪表转码队列满丢弃=\(counts.transcodeQueueDropped) 仪表限帧跳过=\(counts.frameRateSkipped)"
                + " 仪表实时编码输出=\(counts.encoded) 直通输出=\(counts.passthrough)"
                + " 仪表非空应答=\(counts.nonemptyReplies) 仪表空应答=\(counts.emptyReplies)"
        }
    }

    static let shared = VideoFrameDiagnostics()
    private let lock = NSLock()
    private var windowStart: TimeInterval?
    private var counts = Counts()

    private init() {}

    func record(_ counter: WritableKeyPath<Counts, Int>) {
        lock.lock(); defer { lock.unlock() }
        guard windowStart != nil else { return }
        counts[keyPath: counter] += 1
    }

    func setSamplingEnabled(_ enabled: Bool) {
        lock.lock(); defer { lock.unlock() }
        guard enabled != (windowStart != nil) else { return }
        windowStart = enabled ? ProcessInfo.processInfo.systemUptime : nil
        counts = Counts()
    }

    func sample() -> Sample? {
        lock.lock(); defer { lock.unlock() }
        guard let windowStart else { return nil }
        let now = ProcessInfo.processInfo.systemUptime
        guard now > windowStart else { return nil }
        let snapshot = Sample(duration: now - windowStart, counts: counts)
        self.windowStart = now
        counts = Counts()
        return snapshot
    }
}

/// 仅在开启诊断时追加 UTF-8 会话日志；已有文件保留在 Documents/Logs。
final class DiagnosticFileLog {
    static let shared = DiagnosticFileLog()
    let fileURL: URL
    private let lock = NSLock()
    private let formatter: ISO8601DateFormatter
    private var reportedFailure = false
    private static let enabledKey = "diagnosticLoggingEnabled"

    /// 默认关闭；切换与写入共用锁，关闭返回后不再追加文件。
    var isEnabled: Bool {
        get {
            lock.lock(); defer { lock.unlock() }
            return UserDefaults.standard.bool(forKey: Self.enabledKey)
        }
        set {
            lock.lock(); defer { lock.unlock() }
            UserDefaults.standard.set(newValue, forKey: Self.enabledKey)
        }
    }

    init(directory: URL? = nil) {
        formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let folder = directory ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Logs", isDirectory: true)
        let stamp = formatter.string(from: Date()).replacingOccurrences(of: ":", with: "-")
        fileURL = folder.appendingPathComponent("仪表投屏-\(stamp)-\(UUID().uuidString.prefix(8)).log")
    }

    /// 同步写入并关闭文件，减少锁屏挂起或异常退出时尚未落盘的记录。
    func append(_ message: String) {
        lock.lock(); defer { lock.unlock() }
        guard UserDefaults.standard.bool(forKey: Self.enabledKey) else { return }
        do {
            let manager = FileManager.default
            var attributes: [FileAttributeKey: Any] = [:]
            #if os(iOS)
            // 首次解锁后，后续锁屏期间仍允许本应用追加日志。
            attributes[.protectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
            #endif
            try manager.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: attributes)
            if !manager.fileExists(atPath: fileURL.path) {
                let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
                let header = Data("仪表投屏 build=\(build) pid=\(ProcessInfo.processInfo.processIdentifier)\n".utf8)
                guard manager.createFile(atPath: fileURL.path, contents: header, attributes: attributes) else {
                    throw CocoaError(.fileWriteUnknown)
                }
            }
            let file = try FileHandle(forWritingTo: fileURL)
            defer { try? file.close() }
            try file.seekToEnd()
            try file.write(contentsOf: Data("\(formatter.string(from: Date())) \(message)\n".utf8))
            reportedFailure = false
        } catch {
            if !reportedFailure { NSLog("[TDSCarKit] 日志文件写入失败：%@", error.localizedDescription) }
            reportedFailure = true
        }
    }
}
