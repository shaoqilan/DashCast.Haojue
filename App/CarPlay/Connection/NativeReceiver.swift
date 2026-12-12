import Foundation
import Network

/// All listener/session state is confined to queue. UI callbacks are always main-thread.
final class NativeReceiver {
    private let queue = DispatchQueue(label: "TDSCarKit.receiver")
    private var listener: NWListener?
    private var connections: [UUID: NWConnection] = [:]
    private var sessions: [UUID: SessionState] = [:]
    private let videoSlots = DispatchSemaphore(value: 12)
    private var instrumentVideoSink: ((Data, Bool, UUID) -> Bool)?
    private var instrumentVideoEnded: ((UUID) -> Void)?
    private var expandFrames: CarPlayExpandFrames?
    private var generation = UUID()
    private var lastFeedbackLogTime = TimeInterval(0)
    private var airPlayIdentity: AirPlayCredentials?
    // NetService must be published/stopped on a thread with a run loop (main).
    private var discoveryService: NetService?
    var onLog: ((String) -> Void)?
    var onListening: ((UInt16) -> Void)?
    var onControlConnected: (() -> Void)?
    var onVideo: ((Data, Bool) -> Void)?
    var onFailure: ((String) -> Void)?
    var onVehicleUIRequested: (() -> Void)?
    var onShortcutAvailabilityChanged: ((Bool) -> Void)?

    func start(configuration: ReceiverConfiguration, identity: AccessoryIdentity, advertise: Bool = true,
               expandFrames: CarPlayExpandFrames? = nil,
               instrumentVideoEnded: ((UUID) -> Void)? = nil,
               instrumentVideo: ((Data, Bool, UUID) -> Bool)? = nil) {
        queue.async { [weak self] in
            guard let self else { return }
            self.stopOnQueue()
            self.instrumentVideoSink = instrumentVideo
            self.instrumentVideoEnded = instrumentVideoEnded
            self.expandFrames = configuration.carPlayExpandEnabled ? expandFrames : nil
            do { self.airPlayIdentity = advertise ? try AirPlayCredentials() : nil }
            catch { self.fail("AirPlay identity failed: \(error.localizedDescription)"); return }
            if configuration.audioEnabled {
                do {
                    for bits: UInt64 in [0x10000000, 0x20000000, 0x40000000] {
                        let format = try ReceiverAudioFormat(bits: bits)
                        _ = try NativeAudioDecoder(format: format)
                        _ = try NativeOpusEncoder(rate: format.sampleRate)
                    }
                    self.log("Native Opus voice encoder/decoder available (16/24/48 kHz)")
                } catch { self.fail("Wireless audio codec unavailable: \(error.localizedDescription)"); return }
            }
            self.log("Receiver display \(configuration.width)×\(configuration.height); audio \(configuration.audioEnabled ? "enabled (PCM/AAC/Opus)" : "off")")
            self.listen(configuration: configuration, identity: identity, port: configuration.port)
        }
    }
    private func listen(configuration: ReceiverConfiguration, identity: AccessoryIdentity, port: UInt16?) {
        let generation = self.generation
        do {
            let candidate = try NWListener(using: .tcp, on: port.flatMap(NWEndpoint.Port.init(rawValue:)) ?? .any)
            if let airPlayIdentity {
                let features = CarPlayInfo.features(audio: configuration.audioEnabled)
                let txt: [String: String] = ["deviceid": configuration.deviceID,
                    "features": String(format: "0x%x,0x%x", UInt32(truncatingIfNeeded: features), UInt32(truncatingIfNeeded: features >> 32)),
                    "flags": "0x4", "model": "TDSCarKit1,1", "srcvers": "509.11", "protovers": "1.1",
                    "pi": airPlayIdentity.identifier, "pk": airPlayIdentity.signingKey.publicKey.rawRepresentation.map { String(format: "%02x", $0) }.joined()]
                candidate.service = NWListener.Service(name: configuration.name, type: "_airplay._tcp", txtRecord: NWTXTRecord(txt))
                candidate.serviceRegistrationUpdateHandler = { [weak self] change in self?.log("Bonjour registration: \(change)") }
            }
            listener = candidate
            candidate.stateUpdateHandler = { [weak self, weak candidate] state in
                guard let self, let candidate, self.generation == generation, self.listener === candidate else { return }
                switch state {
                case .ready:
                    guard let actualPort = candidate.port?.rawValue else { self.fail("Listener did not receive a port"); return }
                    self.log("Native RTSP listener ready on port \(actualPort)")
                    let advertiseDiscovery = self.airPlayIdentity != nil
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        if advertiseDiscovery {
                            let service = NetService(domain: "local.", type: ReceiverConfiguration.discoveryType,
                                name: configuration.name, port: Int32(actualPort))
                            service.setTXTRecord(NetService.data(fromTXTRecord: [
                                "app": Data("TDSCarKit".utf8), "deviceid": Data(configuration.deviceID.utf8)]))
                            self.discoveryService?.stop(); self.discoveryService = service; service.publish()
                            self.onLog?("Publishing \(configuration.name) on \(ReceiverConfiguration.discoveryType)")
                        }
                        self.onListening?(actualPort)
                    }
                case .failed(let error):
                    if port != nil, case .posix(.EADDRINUSE) = error {
                        self.log("Port \(port!) is occupied; requesting a free port")
                        candidate.cancel(); self.listener = nil
                        self.listen(configuration: configuration, identity: identity, port: nil)
                    } else { self.fail("Listener failed: \(error.localizedDescription)") }
                default: break
                }
            }
            candidate.newConnectionHandler = { [weak self, weak candidate] connection in
                guard let self, self.generation == generation, self.listener === candidate,
                      self.connections.count < 8 else { connection.cancel(); return }
                let id = UUID(); self.connections[id] = connection
                let state = SessionState(credentials: self.airPlayIdentity)
                self.sessions[id] = state
                if case .hostPort(let host, _) = connection.endpoint { state.peerAddress = "\(host)" }
                connection.stateUpdateHandler = { [weak self, weak connection] update in
                    guard let self, let connection else { return }
                    switch update {
                    case .ready:
                        self.log("Incoming control connection")
                        DispatchQueue.main.async { [weak self] in self?.onControlConnected?() }
                        self.receive(connection, id: id, state: state, configuration: configuration, identity: identity)
                    case .failed, .cancelled:
                        state.media?.stop(); self.sessions.removeValue(forKey: id); self.connections.removeValue(forKey: id)
                        self.publishShortcutAvailability()
                    default: break
                    }
                }
                connection.start(queue: self.queue)
            }
            candidate.start(queue: queue)
        } catch let error as NWError {
            if port != nil, case .posix(.EADDRINUSE) = error {
                log("Port \(port!) is occupied; requesting a free port")
                listen(configuration: configuration, identity: identity, port: nil)
            } else { fail("Could not create listener: \(error.localizedDescription)") }
        } catch { fail("Could not create listener: \(error)") }
    }
    private func fail(_ message: String) {
        #if os(iOS)
        RuntimeDiagnostics.shared.record("CarPlay 源通道失败 uptime=\(ProcessInfo.processInfo.systemUptime)：\(message)")
        #endif
        log(message); stopOnQueue()
        let failedGeneration = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.queue.sync(execute: { self.generation == failedGeneration }) else { return }
            self.onFailure?(message)
        }
    }
    func stop() { queue.async { [weak self] in self?.stopOnQueue() } }
    /// 直接读取接收队列上的视频通道状态，避免使用尚未更新的界面状态。
    func hasVideoConnection() -> Bool {
        queue.sync { sessions.values.contains { $0.media?.hasVideoConnection == true } }
    }
    func touch(x: UInt16, y: UInt16, down: Bool) {
        queue.async { [weak self] in self?.sessions.values.first(where: { $0.media != nil })?.media?.touch(x: x, y: y, down: down) }
    }
    /// 在接收端串行队列上再次检查就绪状态，拒绝停止或断线后的滞留点击。
    func performCarPlayEvents(_ commands: [[String: Any]], title: String) {
        queue.async { [weak self] in
            guard let self, let media = self.sessions.values.compactMap({ $0.media }).first(where: { $0.shortcutsAvailable }) else { return }
            media.performCarPlayEvents(commands, title: title)
        }
    }

    /// 命令只能发给唯一已接通 111 视频和事件通道的会话。
    func performExpandCommand(_ command: CarPlayExpandCommand,
                              report: @escaping (CarPlayMediaSession.ExpandCommandStatus) -> Void) {
        queue.async { [weak self] in
            let candidates = self?.sessions.values.compactMap(\.media).filter(\.canControlExpand) ?? []
            guard candidates.count == 1, let media = candidates.first else {
                DispatchQueue.main.async { report(.notReady) }
                return
            }
            media.performExpandCommand(command) { status in
                DispatchQueue.main.async { report(status) }
            }
        }
    }

    /// 聚合仍存活的媒体会话，主线程收到状态后刷新快捷按钮。
    private func publishShortcutAvailability() {
        let available = sessions.values.contains { $0.media?.shortcutsAvailable == true }
        DispatchQueue.main.async { [weak self] in
            self?.onShortcutAvailabilityChanged?(available)
        }
    }

    func requestKeyframe() {
        queue.async { [weak self] in
            self?.sessions.values.first(where: { $0.media != nil })?.media?.requestKeyframe()
        }
    }
    private func stopOnQueue() {
        instrumentVideoSink = nil
        instrumentVideoEnded = nil
        expandFrames = nil
        lastFeedbackLogTime = 0
        DispatchQueue.main.async { [weak self] in self?.discoveryService?.stop(); self?.discoveryService = nil }
        generation = UUID(); listener?.cancel(); listener = nil
        for connection in connections.values { connection.cancel() }
        connections.removeAll()
        sessions.values.forEach { $0.media?.stop() }; sessions.removeAll()
        publishShortcutAvailability()
    }
    private final class SessionState {
        var parser = RTSPParser()
        var authenticated = false
        var setup: PairSetup?
        var verify: PairVerify?
        var cipher: ControlCipher?
        var media: CarPlayMediaSession?
        var peerAddress = ""
        init(credentials: AirPlayCredentials?) {
            if let credentials {
                setup = PairSetup(identifier: credentials.identifier, signingKey: credentials.signingKey) {
                    try credentials.saveController($0, key: $1)
                }
                verify = PairVerify(identifier: credentials.identifier, signingKey: credentials.signingKey) {
                    try? credentials.controller($0)
                }
            }
        }
    }
    private func receive(_ connection: NWConnection, id: UUID, state: SessionState,
                         configuration: ReceiverConfiguration, identity: AccessoryIdentity) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 32768) { [weak self] data, _, complete, error in
            guard let self, self.connections[id] != nil else { return }
            do {
                if let data, !data.isEmpty {
                    var input = data
                    while true {
                        let plaintext = try state.cipher?.receive(input) ?? input
                        guard let request = try state.parser.append(plaintext, maximumRequests: 1).first else { break }
                        let feedback = request.target.components(separatedBy: "?")[0] == "/feedback"
                        let now = ProcessInfo.processInfo.systemUptime
                        if !feedback || now - self.lastFeedbackLogTime >= 30 {
                            self.log("\(request.method) \(request.target.prefix(100)) [\(request.body.count) bytes]")
                            if feedback { self.lastFeedbackLogTime = now }
                        }
                        let response = try self.respond(request, state: state, configuration: configuration, identity: identity)
                        let encoded = response.encoded(for: request)
                        let wire = try state.cipher?.encrypt(encoded) ?? encoded
                        connection.send(content: wire, completion: .contentProcessed { [weak self] error in
                            if let error { self?.log("Control write failed: \(error.localizedDescription)"); connection.cancel() }
                        })
                        input = Data()
                        if state.cipher == nil, let keys = state.verify?.keys {
                            // M4 is plaintext. Only subsequent bytes use the negotiated record keys.
                            state.cipher = ControlCipher(readKey: keys.read, writeKey: keys.write)
                            input = state.parser.takeBufferedData()
                            self.log("Pair-verify accepted; encrypted control enabled")
                        }
                    }
                }
                if complete || error != nil { connection.cancel(); self.connections.removeValue(forKey: id) }
                else { self.receive(connection, id: id, state: state, configuration: configuration, identity: identity) }
            } catch {
                self.log("Control connection rejected: \(error)"); connection.cancel(); self.connections.removeValue(forKey: id)
            }
        }
    }
    private func respond(_ request: RTSPRequest, state: SessionState, configuration: ReceiverConfiguration,
                         identity: AccessoryIdentity) throws -> RTSPResponse {
        switch (request.method, request.target.components(separatedBy: "?")[0]) {
        case ("OPTIONS", _): return RTSPResponse()
        case ("SETUP", _):
            guard state.cipher != nil, state.authenticated, let secret = state.verify?.mediaSecret else {
                throw ProtocolError.malformed("SETUP before verified accessory session")
            }
            if state.media == nil {
                let media = CarPlayMediaSession(queue: queue, secret: secret, peerAddress: state.peerAddress,
                    audioEnabled: configuration.audioEnabled, squareCarPlay: configuration.squareCarPlay,
                    expandFrames: expandFrames)
                media.onLog = { [weak self] in self?.log($0) }
                media.onShortcutAvailabilityChanged = { [weak self] in self?.publishShortcutAvailability() }
                media.onVehicleUIRequested = { [weak self] in
                    DispatchQueue.main.async { [weak self] in self?.onVehicleUIRequested?() }
                }
                media.onInstrumentVideo = instrumentVideoSink
                media.onInstrumentVideoEnded = instrumentVideoEnded
                media.onVideo = { [weak self] data, resumesAfterLoss in
                    guard let self, self.videoSlots.wait(timeout: .now()) == .success else { return false }
                    DispatchQueue.main.async { [weak self, videoSlots = self.videoSlots] in
                        defer { videoSlots.signal() }
                        self?.onVideo?(data, resumesAfterLoss)
                    }
                    return true
                }
                state.media = media
            }
            return RTSPResponse(body: try state.media!.setup(request.body), contentType: "application/x-apple-binary-plist")
        case ("RECORD", _):
            guard state.media != nil else { throw ProtocolError.malformed("RECORD before SETUP") }
            log("CarPlay RECORD accepted; waiting for video")
            let media = state.media
            queue.async { media?.recordAccepted() }
            return RTSPResponse()
        case ("POST", "/pair-setup"):
            guard state.cipher == nil, let setup = state.setup else { throw ProtocolError.malformed("pair-setup unavailable") }
            let fields = try TLV8.decode(request.body)
            log("Pair-setup state \(fields[6]?.first ?? 0), method \(fields[0]?.first.map(String.init) ?? "absent")")
            let body = try setup.handle(request.body)
            if setup.complete { log("Pair-setup complete; verified controller saved") }
            return RTSPResponse(body: body, contentType: "application/pairing+tlv8")
        case ("POST", "/pair-verify"):
            guard state.cipher == nil, let verify = state.verify else { throw ProtocolError.malformed("pair-verify unavailable") }
            return RTSPResponse(body: try verify.handle(request.body), contentType: "application/pairing+tlv8")
        case ("GET", "/info"), ("POST", "/info"):
            if configuration.carPlayExpandEnabled, !request.body.isEmpty,
               let values = (try? PropertyListSerialization.propertyList(from: request.body, format: nil)) as? [String: Any],
               let urls = values["altScreenURLs"] as? [String] {
                state.media?.setExpandSceneURLs(urls)
            }
            let info = CarPlayInfo.build(configuration)
            return RTSPResponse(body: try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0),
                                contentType: "application/x-apple-binary-plist")
        case ("POST", "/auth-setup"):
            let body = try MFiSAP.respond(to: request.body, identity: identity)
            state.authenticated = true
            log("MFiSAP response generated; awaiting phone acceptance")
            return RTSPResponse(body: body)
        case ("POST", "/feedback"):
            if let feedback = try state.media?.feedback() {
                return RTSPResponse(body: feedback, contentType: "application/x-apple-binary-plist")
            }
            return RTSPResponse()
        case ("POST", "/command"):
            guard state.cipher != nil else { throw ProtocolError.malformed("command before verification") }
            if let command = try PropertyListSerialization.propertyList(from: request.body, format: nil) as? [String: Any] {
                let type = command["type"] as? String ?? "unknown"
                log("CarPlay command: \(type); fields: \(command.keys.sorted().joined(separator: ", "))")
                if CarPlayUIRequest.requestsVehicleUI(command) {
                    log("收到车辆界面返回请求，退出本机全屏，保留 CarPlay 会话。")
                    DispatchQueue.main.async { [weak self] in self?.onVehicleUIRequested?() }
                }
                state.media?.observeCommand(command, channel: "控制")

            }
            return RTSPResponse()
        case ("TEARDOWN", _):
            if try state.media?.teardown(request.body) == true { state.media = nil }
            return RTSPResponse()
        default:
            log("Not implemented yet: \(request.method) \(request.target.prefix(80)); no session claimed")
            return RTSPResponse(status: 501, reason: "Not Implemented")
        }
    }
    private func log(_ message: String) {
        let event = "[源事件 uptime=\(ProcessInfo.processInfo.systemUptime)] " + message
        DispatchQueue.main.async { [weak self] in self?.onLog?(event) }
    }
}
