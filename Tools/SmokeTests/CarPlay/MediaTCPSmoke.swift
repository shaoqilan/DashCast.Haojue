import Foundation
import Darwin

/// 验证对端未发送数据时，持续读取不会阻止同通道写出及完成回调。
@main
enum MediaTCPSmoke {
    static func main() throws {
        let queue = DispatchQueue(label: "MediaTCPSmoke")
        let listener = try MediaTCPListener(queue: queue, peerAddress: "127.0.0.1")
        let received = DispatchSemaphore(value: 0)
        let written = DispatchSemaphore(value: 0)
        let closed = DispatchSemaphore(value: 0)
        let payload = Data((0..<70000).map { UInt8(truncatingIfNeeded: $0) })
        let reply = Data("fragmented reply".utf8)
        var connection: MediaTCPConnection?
        var response = Data()
        var closeCount = 0
        listener.onConnection = { socket in
            connection = socket
            socket.onBytes = { data in
                response += data
                if response.count == reply.count { received.signal() }
            }
            socket.onClose = { closeCount += 1; closed.signal() }
            socket.start()
            do {
                try socket.send(payload) { error in
                    precondition(error == 0)
                    written.signal()
                }
            } catch { fatalError("Send failed: \(error)") }
        }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        precondition(fd >= 0)
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        precondition(setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0)
        var remote = sockaddr_in()
        remote.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        remote.sin_family = sa_family_t(AF_INET)
        remote.sin_port = listener.port.bigEndian
        precondition(inet_pton(AF_INET, "127.0.0.1", &remote.sin_addr) == 1)
        let result = withUnsafePointer(to: &remote) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        precondition(result == 0)
        var buffer = [UInt8](repeating: 0, count: 8192)
        var actual = Data()
        while actual.count < payload.count {
            let count = recv(fd, &buffer, buffer.count, 0)
            precondition(count > 0, "Full-duplex write stalled while read was active")
            actual.append(contentsOf: buffer.prefix(count))
        }
        precondition(actual == payload)
        precondition(written.wait(timeout: .now() + 5) == .success)
        for byte in reply {
            var value = byte
            precondition(Darwin.write(fd, &value, 1) == 1)
        }
        precondition(received.wait(timeout: .now() + 5) == .success)
        queue.sync {
            precondition(response == reply)
            precondition(connection?.diagnosticSummary.contains("完成=1") == true)
            precondition(connection?.diagnosticSummary.contains("待写=0B") == true)
        }
        close(fd)
        precondition(closed.wait(timeout: .now() + 5) == .success)
        queue.sync { precondition(closeCount == 1); connection?.stop(); connection = nil; listener.stop() }
        print("PASS: full-duplex TCP writes finish during continuous reads, fragmented replies arrive, EOF closes once")
    }
}
