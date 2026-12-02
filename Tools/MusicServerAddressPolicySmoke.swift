import Foundation

/// 检查音乐源允许 HTTP/HTTPS 和自定义端口，同时拒绝其他协议及无主机地址。
@main
enum MusicServerAddressPolicySmoke {
    static func main() {
        for address in [
            "http://192.0.2.1:4533/music", "http://nas.local:8096/jellyfin",
            "http://[2001:db8::1]:4533/music", "https://music.example.com:8443/library",
            "HTTPS://music.example.com", "http://music.example.com/audio.mp3?token=example"
        ] {
            guard let url = URL(string: address) else { fatalError("Invalid fixture: \(address)") }
            precondition(MusicServerAddressPolicy.isSupported(url), "Supported server was rejected: \(address)")
            if address.contains(":4533/") { precondition(url.port == 4533, "Custom port was lost") }
        }
        for address in ["ftp://music.example.com", "file:///tmp/music.mp3", "localmusic://library", "/library", "https://"] {
            if let url = URL(string: address) {
                precondition(!MusicServerAddressPolicy.isSupported(url), "Unsupported server was accepted: \(address)")
            }
        }
        print("PASS: music HTTP/HTTPS server and stream addresses, ports, IPv6 and unsupported schemes")
    }
}
