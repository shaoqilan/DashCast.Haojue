import Foundation

/// 区分车辆原生界面请求与带 URL 的其他界面请求，不按视频坐标猜测车辆图标。
public enum CarPlayUIRequest {
    public static func requestsVehicleUI(_ command: [String: Any]) -> Bool {
        guard command["type"] as? String == "requestUI" else { return false }
        if let params = command["params"], !(params is [String: Any]) { return false }
        let params = command["params"] as? [String: Any] ?? [:]
        for container in [command, params] {
            if let url = container["url"] {
                guard let text = url as? String, text.isEmpty else { return false }
            }
        }
        return true
    }
}
