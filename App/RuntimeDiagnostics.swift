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
        var nonemptyReplies = 0
        var emptyReplies = 0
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

    func sample(active: Bool) -> String? {
        lock.lock(); defer { lock.unlock() }
        guard active else {
            windowStart = nil
            counts = Counts()
            return nil
        }
        let now = ProcessInfo.processInfo.systemUptime
        let previous = windowStart
        let snapshot = counts
        windowStart = now
        counts = Counts()
        guard let previous else { return nil }
        let duration = String(format: "%.1f", now - previous)
        return "视频分段统计 窗口=\(duration)s 网络访问单元=\(snapshot.received)"
            + " 主队列满丢弃=\(snapshot.mainQueueDropped) 主线程处理帧=\(snapshot.processed)"
            + " 仪表转码队列满丢弃=\(snapshot.transcodeQueueDropped) 仪表限帧跳过=\(snapshot.frameRateSkipped)"
            + " 仪表实时编码输出=\(snapshot.encoded) 仪表非空应答=\(snapshot.nonemptyReplies) 仪表空应答=\(snapshot.emptyReplies)"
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
