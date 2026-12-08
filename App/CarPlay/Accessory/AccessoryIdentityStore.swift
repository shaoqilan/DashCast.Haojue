import Foundation

/// 优先使用安装包认证文件；包内没有任何认证文件时才读取应用文档目录。
enum AccessoryIdentityStore {
    static let fileNames = ["certificate.p7b", "leaf.cer", "private.x963"]

    static func directory(bundled: URL?, documents: URL) throws -> URL {
        let manager = FileManager.default
        let folder: URL
        if let bundled, fileNames.contains(where: { manager.fileExists(atPath: bundled.appendingPathComponent($0).path) }) {
            // 包内部分缺失同样视为配置错误，禁止混用两套身份文件。
            folder = bundled
        } else {
            folder = documents.appendingPathComponent("Identity", isDirectory: true)
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let missing = fileNames.filter { !manager.fileExists(atPath: folder.appendingPathComponent($0).path) }
        guard missing.isEmpty else {
            let advice = folder == bundled ? "请补齐安装包内的整套认证文件。"
                : "请将三份文件一起放入应用文件夹的 Identity 目录，与 Logs 同级。"
            throw NSError(domain: "AccessoryIdentityStore", code: 1, userInfo: [NSLocalizedDescriptionKey:
                "认证文件不完整（\(folder.lastPathComponent)）：缺少 \(missing.joined(separator: "、"))。\(advice)"])
        }
        return folder
    }

    static func load(from folder: URL) throws -> AccessoryIdentity {
        return try AccessoryIdentity(certificateChain: Data(contentsOf: folder.appendingPathComponent("certificate.p7b")),
            leafCertificate: Data(contentsOf: folder.appendingPathComponent("leaf.cer")),
            privateKeyX963: Data(contentsOf: folder.appendingPathComponent("private.x963")))
    }
}
