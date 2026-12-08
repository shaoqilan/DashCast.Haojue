import Foundation
import CryptoKit
import CoreFoundation

/// 事件通道使用接收端视角的密钥名称，与控制通道的方向约定不同。
enum CarPlayEventChannel {
    static func receiverCipher(secret: SymmetricKey) -> ControlCipher {
        ControlCipher(readKey: PairVerify.derive(secret, salt: "Events-Salt", info: "Events-Read-Encryption-Key"),
            writeKey: PairVerify.derive(secret, salt: "Events-Salt", info: "Events-Write-Encryption-Key"))
    }

    static func command(_ values: [String: Any], sequence: Int) throws -> Data {
        let body = try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
        let header = "POST /command RTSP/1.0\r\nContent-Type: application/x-apple-binary-plist\r\nContent-Length: \(body.count)\r\nCSeq: \(sequence)\r\n\r\n"
        return Data(header.utf8) + body
    }

    /// 仅输出已知协议字段的数值，不输出正文字符串、二进制数据或任意字典内容。
    static func responseDetails(_ response: RTSPRequest) -> String {
        let sequence: String
        if let raw = response.headers["cseq"] {
            sequence = decimalSequence(raw).map(String.init) ?? "非十进制或无效"
        } else { sequence = "缺失" }
        let code = Int(response.target).map(String.init) ?? "非数值"
        let prefix = "RTSP=\(code) CSeq=\(sequence) body=\(response.body.count)B"
        guard !response.body.isEmpty else { return prefix + " 正文=空" }
        guard let values = (try? PropertyListSerialization.propertyList(from: response.body, format: nil)) as? [String: Any] else {
            return prefix + " 正文=非字典属性列表或解析失败"
        }
        var fields: [String] = []
        func numbers(_ dictionary: [String: Any], keys: [String], prefix: String) {
            for key in keys {
                guard let number = dictionary[key] as? NSNumber,
                      CFGetTypeID(number) != CFBooleanGetTypeID() else { continue }
                fields.append("\(prefix)\(key)=\(number.stringValue)")
            }
        }
        func modes(_ dictionary: [String: Any], prefix: String) {
            for resource in (dictionary["resources"] as? [[String: Any]] ?? []).prefix(8) {
                numbers(resource, keys: ["resourceID", "entity", "permanentEntity", "transferType"], prefix: prefix + "resource.")
            }
            for state in (dictionary["appStates"] as? [[String: Any]] ?? []).prefix(8) {
                numbers(state, keys: ["appStateID", "entity", "speechMode"], prefix: prefix + "appState.")
            }
        }
        numbers(values, keys: ["status", "code", "error", "errorCode", "errCode"], prefix: "")
        if let error = values["error"] as? [String: Any] { numbers(error, keys: ["code"], prefix: "error.") }
        modes(values, prefix: "")
        if let params = values["params"] as? [String: Any] {
            numbers(params, keys: ["status", "code", "error", "errorCode", "errCode"], prefix: "params.")
            modes(params, prefix: "params.")
            if let mode = params["modes"] as? [String: Any] { modes(mode, prefix: "params.modes.") }
        }
        let known = ["status", "code", "params", "resources", "appStates", "error", "errorCode", "errCode"]
        let names = known.filter { values[$0] != nil }.joined(separator: ",")
        return prefix + " 正文字段=\(names) 总字段数=\(values.count) 数值={\(fields.joined(separator: ", "))}"
    }

    static func decimalSequence(_ value: String) -> Int? {
        guard !value.isEmpty, value.allSatisfy({ $0 >= "0" && $0 <= "9" }), let number = Int(value), number > 0 else { return nil }
        return number
    }

}
