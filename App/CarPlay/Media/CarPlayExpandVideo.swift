import CoreImage
import CryptoKit
import Foundation

/// 供主题读取独立地图的最新帧，过期后即回到等待状态。
final class CarPlayExpandFrames {
    struct Frame {
        let revision: UInt64
        let image: CIImage
    }

    private let lock = NSLock()
    private var owner: UUID?
    private var frame: Frame?
    private var revision: UInt64 = 0
    private var updatedAt: TimeInterval = 0
    private static let maximumAge: TimeInterval = 3

    func begin(_ owner: UUID) {
        lock.lock()
        defer { lock.unlock() }
        self.owner = owner
        frame = nil
    }

    func update(_ image: CIImage?, owner: UUID) {
        lock.lock()
        defer { lock.unlock() }
        guard self.owner == owner else { return }
        revision &+= 1
        frame = image.map { .init(revision: revision, image: $0) }
        updatedAt = ProcessInfo.processInfo.systemUptime
    }

    func latest() -> Frame? {
        lock.lock()
        defer { lock.unlock() }
        if ProcessInfo.processInfo.systemUptime - updatedAt >= Self.maximumAge { frame = nil }
        return frame
    }
}

/// 在 CarPlay 接收队列读 111 号流，使用独立的串行解码队列和有界输入。
final class CarPlayExpandVideo {
    private final class Input {
        let id = UUID()
        let screen: ScreenStream
        let connection: MediaTCPConnection
        var delivery = CarPlayVideoDelivery()
        var generation: UInt64 = 0
        var reportedFirstFrame = false
        var reportingDecodeError = false
        // 以下两项仅由解码队列访问。
        var builder = H264SampleBufferBuilder()
        let decoder = H264FrameDecoder()

        init(connection: MediaTCPConnection, screen: ScreenStream) {
            self.connection = connection
            self.screen = screen
        }
    }

    let connectionID: UInt64
    var port: UInt16 { listener.port }
    var connected: Bool { input != nil }
    var onLog: ((String) -> Void)?
    var onNeedsKeyframe: (() -> Void)?
    private let listener: MediaTCPListener
    private let queue: DispatchQueue
    private let decodeQueue = DispatchQueue(label: "DashCast.CarPlay.altScreen.decode", qos: .userInitiated)
    private let slots = DispatchSemaphore(value: 8)
    private let secret: SymmetricKey
    private let frames: CarPlayExpandFrames
    private var input: Input?

    init(queue: DispatchQueue, secret: SymmetricKey, peerAddress: String, connectionID: UInt64,
         frames: CarPlayExpandFrames) throws {
        self.queue = queue
        self.secret = secret
        self.connectionID = connectionID
        self.frames = frames
        listener = try MediaTCPListener(queue: queue, peerAddress: peerAddress)
        listener.onConnection = { [weak self] connection in
            guard let self else { connection.stop(); return }
            self.accept(connection)
        }
    }

    private func accept(_ connection: MediaTCPConnection) {
        guard input == nil else { connection.stop(); return }
        let screen = ScreenStream(secret: secret, connectionID: connectionID, allowsEmptyConfiguration: true)
        let input = Input(connection: connection, screen: screen)
        self.input = input
        frames.begin(input.id)
        onLog?("CarPlay 独立地图 111 TCP 已连接，等待解码首帧。")
        connection.onBytes = { [weak self, weak input] bytes in
            guard let self, let input, self.input === input else { return }
            for unit in try input.screen.append(bytes) {
                self.deliver(unit, input: input)
            }
        }
        connection.onFailure = { [weak self] reason in self?.onLog?("CarPlay 独立地图 111：\(reason)") }
        connection.onClose = { [weak self, weak input] in
            guard let self, let input, self.input === input else { return }
            self.frames.update(nil, owner: input.id)
            self.input = nil
        }
        connection.start()
    }

    private func deliver(_ unit: Data, input: Input) {
        let wasWaiting = input.delivery.waitingForIDR
        let generation = input.generation
        let result = input.delivery.offer(unit) { [self] data, resumes in
            guard slots.wait(timeout: .now()) == .success else { return false }
            decodeQueue.async { [weak self, weak input, queue, slots] in
                let decoded = Result { () throws -> CIImage? in
                    guard let input else { return nil }
                    if resumes { input.decoder.reset() }
                    do {
                        guard let sample = try input.builder.makeSample(accessUnit: data),
                              let format = input.builder.format else { return nil }
                        return try input.decoder.decode(sample.sample, format: format, keyframe: sample.keyframe)
                    } catch {
                        input.decoder.reset()
                        throw error
                    }
                }
                queue.async { [weak self, weak input] in
                    slots.signal()
                    guard let self, let input, self.input === input, input.generation == generation else { return }
                    self.publish(decoded, input: input)
                }
            }
            return true
        }
        if result == .queueFull && !wasWaiting {
            input.generation &+= 1
            frames.update(nil, owner: input.id)
        }
        if input.delivery.waitingForIDR { onNeedsKeyframe?() }
    }

    private func publish(_ result: Result<CIImage?, Error>, input: Input) {
        switch result {
        case .success(let image?):
            input.reportingDecodeError = false
            frames.update(image, owner: input.id)
            if !input.reportedFirstFrame {
                input.reportedFirstFrame = true
                onLog?("CarPlay 独立地图 111 已解码首帧：\(Int(image.extent.width)) × \(Int(image.extent.height))。")
            }
        case .success(nil):
            break
        case .failure(let error):
            frames.update(nil, owner: input.id)
            if !input.reportingDecodeError {
                input.reportingDecodeError = true
                onLog?("CarPlay 独立地图 111 解码中断：\(error)")
            }
            onNeedsKeyframe?()
        }
    }

    func stop() {
        listener.stop()
        if let input {
            frames.update(nil, owner: input.id)
            input.connection.stop()
            self.input = nil
        }
    }

    deinit { stop() }
}
