import Foundation
import Network
import Darwin

@main
enum InstrumentDiscoverySmoke {
    static func main() throws {
        let base = "http://www.carbit.com.cn/downsdk/767/768/_sdk?modelid=66660798&sn=Test&action=9&ssid=DIRECT-go-HJ-Sync-Test&pwd=12345678&auth=WPA-PSK&name=HJ-Sync-Test"
        let noIP = try EasyConnInvitation(payload: base)
        precondition(noIP.host.isEmpty && noIP.name == "HJ-Sync-Test")
        let explicit = try EasyConnInvitation(payload: base + "&ip=192.168.49.1")
        precondition(explicit.host == "192.168.49.1")
        let legacy = try EasyConnInvitation(payload: "http://192.168.70.72/connect?action=wifi&ssid=Test&pwd=&ip=192.168.70.72")
        precondition(legacy.host == "192.168.70.72")
        let legacyDiscovery = try EasyConnInvitation(payload: "http://192.168.70.72/connect?action=wifi&ssid=Test&pwd=")
        precondition(legacyDiscovery.host.isEmpty)
        for invalid in [base + "&ip=invalid", base + "&ip=192.168.49.1&ip=192.168.49.2",
                        base.replacingOccurrences(of: "www.carbit.com.cn", with: "example.com"),
                        base.replacingOccurrences(of: "action=9", with: "action=128"),
                        "http://192.168.70.72/connect?action=wifi&ssid=Test&pwd=&ip=192.168.70.73"] {
            do { _ = try EasyConnInvitation(payload: invalid); fatalError("invalid QR accepted") } catch { }
        }
        let gateways = InstrumentDiscovery.gatewayAddresses([
            .hostPort(host: "192.168.49.1", port: 0), .hostPort(host: "192.168.49.1", port: 0),
            .hostPort(host: "::1", port: 0), .hostPort(host: "127.0.0.1", port: 0),
            .hostPort(host: "224.0.0.1", port: 0)])
        precondition(gateways == ["192.168.49.1"], "gateways must be valid unique unicast IPv4")
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); address.sin_family = sa_family_t(AF_INET)
        precondition(inet_pton(AF_INET, "192.168.49.1", &address.sin_addr) == 1)
        let data = withUnsafeBytes(of: &address) { Data($0) }
        precondition(InstrumentDiscovery.ipv4Addresses([Data([1]), data, data]) == ["192.168.49.1"])
        precondition(InstrumentDiscovery.matches(name: "EasyConn (2)", expected: "HJ-Sync-Test", txt: [:]))
        precondition(!InstrumentDiscovery.matches(name: "Other", expected: "", txt: [:]))
        precondition(!InstrumentDiscovery.matches(name: "EasyConn", expected: "HJ-Sync-Test", txt: ["huname": Data("Other".utf8)]))
        precondition(InstrumentDiscovery.matches(name: "EasyConn", expected: "HJ-Sync-Test", txt: ["ec_name": Data("EasyConn".utf8)]))
        let discovery = InstrumentDiscovery()
        var finished = 0
        discovery.start(name: "", timeout: 0, found: { _ in fatalError("unexpected endpoint") }, finished: { finished += 1 })
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        precondition(finished == 1)
        discovery.start(name: "", timeout: 0, found: { _ in fatalError("cancelled endpoint") }, finished: { fatalError("cancelled completion") })
        discovery.cancel()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        discovery.start(name: "", timeout: 0, found: { _ in }, finished: { fatalError("stale completion") })
        discovery.start(name: "", timeout: 0, found: { _ in }, finished: { finished += 1 })
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        precondition(finished == 2)
        print("PASS: official/legacy optional-IP QR, invalid candidates, mDNS selection, IPv4 decoding, timeout/cancel/replacement isolation")
    }
}
