import Foundation

/// 音乐服务器及播放链接支持 HTTP、HTTPS，并要求提供有效主机名。
enum MusicServerAddressPolicy {
    /// 校验用户配置的网络音乐源地址，保留原始协议及端口。
    /// - Parameter url: 待校验的服务器或播放地址。
    /// - Returns: 地址使用 HTTP 或 HTTPS 且主机名非空时返回 true。
    static func isSupported(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased()
        return (scheme == "http" || scheme == "https") && url.host?.isEmpty == false
    }
}
