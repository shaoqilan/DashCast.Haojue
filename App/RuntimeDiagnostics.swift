import Foundation

/// 将显式运行状态直接写入会话日志，不接收认证或网络密码。
final class RuntimeDiagnostics {
    static let shared = RuntimeDiagnostics()
    private init() {}
    func record(_ message: String) {
        DiagnosticFileLog.shared.append("[运行] " + message)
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
