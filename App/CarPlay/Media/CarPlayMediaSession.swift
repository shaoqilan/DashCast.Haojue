// SPDX-License-Identifier: GPL-3.0-or-later
// Native event/video session adapted from PlayPort's AirPlaySession and media engine.
import Foundation
import CryptoKit

final class CarPlayMediaSession {
    enum ExpandCommandStatus: String {
        case notReady, busy, queued, sent, response, noResponse, disconnected, failed
    }

    private struct PendingExpandCommand {
        let command: CarPlayExpandCommand
        let report: (ExpandCommandStatus) -> Void
        var sent = false
    }

    private let queue: DispatchQueue
    private let secret: SymmetricKey
    private let peerAddress: String
    private var eventListener: MediaTCPListener?
    private var videoListener: MediaTCPListener?
    private var event: MediaTCPConnection?
    private var video: MediaTCPConnection?
    private var timing: MediaTiming?
    private var audio: [Int: CarPlayAudio] = [:]
    private let audioEnabled: Bool
    private let squareCarPlay: Bool
    private let expandFrames: CarPlayExpandFrames?
    private var expandVideo: CarPlayExpandVideo?
    private var expandSceneURL: String?
    private var expandSceneRequested = false
    private var lastExpandKeyframeRequest = -Double.infinity
    private var pendingExpandCommands: [Int: PendingExpandCommand] = [:]
    private var recorded = false
    private var stopped = false
    private var eventReceivedBytes = 0
    private var eventPlaintextBytes = 0
    private var eventMessages = 0
    private var eventResponses = 0
    private var lastEventDiagnostic = -Double.infinity
    private var eventCipher: ControlCipher?
    private var eventParser = RTSPParser(allowResponses: true)
    private var screen: ScreenStream?
    private var videoStreamID = UUID()
    private var localVideoDelivery = CarPlayVideoDelivery()
    private var instrumentVideoDelivery = CarPlayVideoDelivery()
    private var videoRecoveryTimer: DispatchSourceTimer?
    private var videoRecoveryStarted: TimeInterval?
    private var cseq = 0
    private var videoPackets = 0
    private var lastKeyframeRequest = -Double.infinity
    var onLog: ((String) -> Void)?
    var onVideo: ((Data, Bool) -> Bool)?
    var onInstrumentVideo: ((Data, Bool, UUID) -> Bool)?
    var onInstrumentVideoEnded: ((UUID) -> Void)?
    var onShortcutAvailabilityChanged: (() -> Void)?

    /// 视频通道存在时，即使画面静止也仍可复用该会话。
    var hasVideoConnection: Bool { return !stopped && video != nil }
    var canControlExpand: Bool { shortcutsAvailable && expandVideo?.connected == true }

    /// 会话已 RECORD 且加密事件通道可写时才允许发送快捷操作。
    var shortcutsAvailable: Bool {
        return !stopped && recorded && event != nil && eventCipher != nil
    }
    var onVehicleUIRequested: (() -> Void)?
    init(queue: DispatchQueue, secret: SymmetricKey, peerAddress: String, audioEnabled: Bool, squareCarPlay: Bool = false,
         expandFrames: CarPlayExpandFrames? = nil) {
        self.queue = queue; self.secret = secret; self.peerAddress = peerAddress; self.audioEnabled = audioEnabled
        self.squareCarPlay = squareCarPlay
        self.expandFrames = expandFrames
    }
    func setup(_ data: Data) throws -> Data {
        guard let values = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw ProtocolError.malformed("SETUP property list")
        }
        onLog?("SETUP fields: \(values.keys.sorted().joined(separator: ", "))")
        var response: [String: Any] = [:]
        if let streams = values["streams"] as? [[String: Any]] {
            var replies: [[String: Any]] = []
            for stream in streams {
                guard let type = stream["type"] as? NSNumber else { throw ProtocolError.malformed("stream type") }
                onLog?("Requested media stream \(type), audio format \((stream["audioFormat"] as? NSNumber)?.stringValue ?? "none")")
                if [100, 101, 102].contains(type.intValue), audioEnabled {
                    let began = ProcessInfo.processInfo.systemUptime
                    let safeFields = ["audioType", "sampleRate", "framesPerPacket", "spf", "ct", "audioLatencyMs", "dataPort", "controlPort", "isMedia", "usingScreen", "supportsDynamicStreamID"]
                    let details = safeFields.compactMap { key -> String? in
                        guard let value = stream[key] else { return nil }
                        if let number = value as? NSNumber { return "\(key)=\(number)" }
                        if key == "audioType", let text = value as? String, text.utf8.count <= 64 { return "audioType=\(text)" }
                        return nil
                    }
                    onLog?("Audio SETUP keys: \(stream.keys.sorted().joined(separator: ",")); \(details.joined(separator: ", "))")
                    guard eventListener != nil, let connectionID = stream["streamConnectionID"] as? NSNumber,
                          let bits = stream["audioFormat"] as? NSNumber else { throw ProtocolError.malformed("audio setup fields") }
                    let format = try ReceiverAudioFormat(bits: bits.uint64Value)
                    let audioType = (stream["audioType"] as? String ?? "").lowercased()
                    let requestsMicrophone = type.intValue == 100 && ["telephony", "speechrecognition", "default"].contains(audioType)
                        && ((stream["input"] as? Bool) == true || (stream["dataPort"] as? NSNumber)?.intValue ?? 0 > 0)
                    let microphonePort = requestsMicrophone ? (stream["dataPort"] as? NSNumber).flatMap { UInt16(exactly: $0.intValue) }.flatMap { $0 > 0 ? $0 : nil } : nil
                    audio.removeValue(forKey: type.intValue)?.stop()
                    let output = try CarPlayAudio(queue: queue, secret: secret, peerAddress: peerAddress,
                        connectionID: connectionID.uint64Value, format: format, microphonePort: microphonePort,
                        onLog: { [weak self] in self?.onLog?($0) })
                    audio[type.intValue] = output
                    replies.append(["type": type, "dataPort": output.dataPort, "controlPort": output.controlPort,
                                    "streamConnectionID": connectionID])
                    onLog?("Audio stream \(type) ready: \(format.name) \(format.sampleRate) Hz / \(format.channels) channels")
                    onLog?(String(format: "Audio SETUP ports: data=%d control=%d; response preparation %.0f ms", output.dataPort, output.controlPort,
                        (ProcessInfo.processInfo.systemUptime - began) * 1000))
                    continue
                }
                if type.intValue == 111, let expandFrames {
                    do {
                        guard eventListener != nil, let connectionID = stream["streamConnectionID"] as? NSNumber else {
                            throw ProtocolError.malformed("altScreen SETUP fields")
                        }
                        let video = try setupExpandVideo(connectionID: connectionID.uint64Value, frames: expandFrames)
                        replies.append(["type": 111, "dataPort": video.port])
                    } catch {
                        onLog?("CarPlay 独立地图 111 SETUP 失败：\(error)")
                    }
                    continue
                }
                guard type.intValue == 110, let connectionID = stream["streamConnectionID"] as? NSNumber else {
                    throw ProtocolError.malformed("unsupported media stream type \(type)")
                }
                guard eventListener != nil else { throw ProtocolError.malformed("screen before initial SETUP") }
                endVideoDelivery()
                video?.stop(); video = nil; videoListener?.stop()
                screen = ScreenStream(secret: secret, connectionID: connectionID.uint64Value)
                videoPackets = 0
                let listener = try MediaTCPListener(queue: queue, peerAddress: peerAddress); videoListener = listener
                listener.onConnection = { [weak self] connection in
                    guard let self, self.video == nil else { connection.stop(); return }
                    self.video = connection; self.onLog?("Video TCP channel connected")
                    connection.onBytes = { [weak self, weak connection] bytes in
                        guard let self, let connection, self.video === connection, let screen = self.screen else { return }
                        do {
                            let diagnosticStart = VideoFrameDiagnostics.shared.beginVideoRead()
                            let units = try screen.append(bytes)
                            if let diagnosticStart {
                                VideoFrameDiagnostics.shared.finishVideoRead(startedAt: diagnosticStart,
                                    bytes: bytes.count, accessUnits: units.count, bufferedBytes: screen.bufferedByteCount)
                            }
                            for unit in units {
                                self.videoPackets += 1
                                if self.videoPackets <= 2 { self.onLog?("Decoded video access unit \(self.videoPackets) (\(unit.count) bytes)") }
                                self.deliverVideo(unit)
                            }
                        } catch { self.onLog?("Video rejected: \(error)"); throw error }
                    }
                    connection.onClose = { [weak self, weak connection] in
                        guard let self, let connection, self.video === connection else { return }
                        self.endVideoDelivery()
                        self.video = nil
                        self.onLog?("Video channel closed")
                    }
                    connection.start()
                }
                replies.append(["type": 110, "dataPort": listener.port])
                onLog?("Video listener ready on port \(listener.port)")
            }
            response["streams"] = replies
        } else {
            guard eventListener == nil else { throw ProtocolError.malformed("duplicate initial SETUP") }
            let timingPort = (values["timingPort"] as? NSNumber)?.intValue ?? 0
            guard (0...65535).contains(timingPort) else { throw ProtocolError.malformed("timing port") }
            timing = try MediaTiming(queue: queue, peerAddress: peerAddress, peerPort: UInt16(timingPort))
            let listener = try MediaTCPListener(queue: queue, peerAddress: peerAddress); eventListener = listener
            listener.onConnection = { [weak self] connection in self?.acceptEvent(connection) }
            var enabledFeatures = squareCarPlay ? ["viewAreas", "cornerMasks"] : ["viewAreas"]
            if expandFrames != nil { enabledFeatures.append("altScreen") }
            response = ["eventPort": listener.port, "timingPort": timing!.port, "enabledFeatures": enabledFeatures]
            onLog?("Event/timing listeners ready: \(listener.port)/\(timing!.port)")
        }
        return try PropertyListSerialization.data(fromPropertyList: response, format: .binary, options: 0)
    }

    private func setupExpandVideo(connectionID: UInt64, frames: CarPlayExpandFrames) throws -> CarPlayExpandVideo {
        if let expandVideo, expandVideo.connectionID == connectionID { return expandVideo }
        let video = try CarPlayExpandVideo(queue: queue, secret: secret, peerAddress: peerAddress,
                                          connectionID: connectionID, frames: frames)
        stopExpandVideo()
        expandVideo = video
        video.onLog = { [weak self] in self?.onLog?($0) }
        video.onNeedsKeyframe = { [weak self] in self?.requestExpandKeyframe() }
        onLog?("CarPlay 独立地图 111 监听端口已就绪：\(video.port)。")
        requestExpandScene()
        return video
    }

    /// 选择手机报告的地图场景，可在 111 通道就绪后指定仪表显示目标。
    func setExpandSceneURLs(_ urls: [String]) {
        let url = urls.first { $0 == CarPlayInfo.expandMapURL } ?? urls.first {
            $0.utf8.count <= 256 && $0.hasSuffix("/instrumentcluster/map")
        }
        guard expandSceneURL != url else { return }
        expandSceneURL = url
        expandSceneRequested = false
        requestExpandScene()
    }

    private func requestExpandScene() {
        guard shortcutsAvailable, expandVideo != nil, let expandSceneURL, !expandSceneRequested else { return }
        expandSceneRequested = sendExpandCommand("showUI", params: ["url": expandSceneURL])
    }

    private func requestExpandKeyframe() {
        guard shortcutsAvailable, expandVideo != nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastExpandKeyframeRequest >= 2 else { return }
        lastExpandKeyframeRequest = now
        _ = sendExpandCommand("forceKeyFrame")
    }

    private func sendExpandCommand(_ type: String, params: [String: Any] = [:]) -> Bool {
        var target = params
        target["uuid"] = CarPlayInfo.expandDisplayID
        do {
            try sendEventCommand(["type": type, "params": target])
            return true
        } catch {
            onLog?("CarPlay 独立地图 \(type) 命令失败：\(error)")
            closeEventChannel()
            return false
        }
    }

    private func stopExpandVideo() {
        finishPendingExpandCommands()
        expandVideo?.stop()
        expandVideo = nil
        expandSceneRequested = false
        lastExpandKeyframeRequest = -Double.infinity
    }

    /// 在独立视频和事件通道均可用时，向该会话的 111 显示器发送白名单操作。
    func performExpandCommand(_ command: CarPlayExpandCommand, report: @escaping (ExpandCommandStatus) -> Void) {
        guard canControlExpand, let values = command.event(displayID: CarPlayInfo.expandDisplayID, mapURL: expandSceneURL) else {
            report(.notReady)
            return
        }
        guard pendingExpandCommands.count < 8 else { report(.busy); return }
        do {
            let sequence = try sendEventCommand(values) { [weak self] sequence, error in
                guard let self else { return }
                if error == 0 { self.markExpandCommandSent(sequence) }
                else { self.finishExpandCommand(sequence, status: .failed, details: "errno=\(error)") }
            }
            pendingExpandCommands[sequence] = PendingExpandCommand(command: command, report: report)
            onLog?("AltScreen \(command.rawValue) CSeq=\(sequence) 已排队。")
            report(.queued)
            queue.asyncAfter(deadline: .now() + 5) { [weak self] in
                self?.finishExpandCommand(sequence, status: .noResponse)
            }
        } catch {
            onLog?("AltScreen \(command.rawValue) 未发出：\(error)")
            report(.failed)
            closeEventChannel()
        }
    }

    private func markExpandCommandSent(_ sequence: Int) {
        guard let request = pendingExpandCommands[sequence], !request.sent else { return }
        pendingExpandCommands[sequence]?.sent = true
        onLog?("AltScreen \(request.command.rawValue) CSeq=\(sequence) 已发出；等待手机应答。")
        request.report(.sent)
    }

    private func finishExpandCommand(_ sequence: Int, status: ExpandCommandStatus, details: String = "") {
        guard let request = pendingExpandCommands.removeValue(forKey: sequence) else { return }
        onLog?("AltScreen \(request.command.rawValue) CSeq=\(sequence) \(status.rawValue) \(details)")
        request.report(status)
    }

    private func finishPendingExpandCommands() {
        for sequence in Array(pendingExpandCommands.keys) {
            finishExpandCommand(sequence, status: .disconnected)
        }
    }

    private func closeEventChannel() {
        event?.stop()
        event = nil
        eventCipher = nil
        eventParser = RTSPParser(allowResponses: true)
        finishPendingExpandCommands()
        onShortcutAvailabilityChanged?()
    }

    private func acceptEvent(_ connection: MediaTCPConnection) {
        guard event == nil else { connection.stop(); return }
        event = connection
        eventCipher = CarPlayEventChannel.receiverCipher(secret: secret)
        onLog?("Encrypted event channel connected；接收端读取 Events-Read、写入 Events-Write，独立计数器从零开始。")
        connection.onBytes = { [weak self, weak connection] bytes in
            guard let self, let connection, let cipher = self.eventCipher else { return }
            self.eventReceivedBytes += bytes.count
            let plaintext: Data
            do { plaintext = try cipher.receive(bytes) }
            catch {
                self.onLog?("事件解密失败：\(error)；\(self.eventDiagnosticSummary)")
                throw error
            }
            self.eventPlaintextBytes += plaintext.count
            let messages: [RTSPRequest]
            do { messages = try self.eventParser.append(plaintext) }
            catch {
                self.onLog?("事件协议解析失败：\(error)；\(self.eventDiagnosticSummary)")
                throw error
            }
            self.logEventDiagnostics(reason: "收包", force: self.eventReceivedBytes == bytes.count)
            for request in messages {
                self.eventMessages += 1
                if request.method.hasPrefix("RTSP/") || request.method.hasPrefix("HTTP/") {
                    self.observeEventResponse(request)
                    continue
                }
                try connection.send(cipher.encrypt(RTSPResponse().encoded(for: request)))
                if request.method == "POST", request.target.components(separatedBy: "?")[0] == "/command",
                   let command = (try? PropertyListSerialization.propertyList(from: request.body, format: nil)) as? [String: Any] {
                    self.observeCommand(command, channel: "事件")
                    if CarPlayUIRequest.requestsVehicleUI(command) {
                        self.onLog?("收到事件通道车辆界面返回请求，保留 CarPlay 会话。")
                        self.onVehicleUIRequested?()
                    }
                }
            }
        }
        connection.onFailure = { [weak self] reason in
            self?.logEventDiagnostics(reason: reason, force: true)
        }
        connection.onClose = { [weak self, weak connection] in
            guard let self, let connection, self.event === connection else { return }
            self.logEventDiagnostics(reason: "Event channel closed", force: true)
            self.closeEventChannel()
        }
        connection.start()
        onShortcutAvailabilityChanged?()
        requestExpandScene()
    }
    /// RECORD 应答排入发送队列后，记录媒体会话就绪状态。
    func recordAccepted() {
        guard !stopped, !recorded else { return }
        recorded = true
        onShortcutAvailabilityChanged?()
        requestExpandScene()
        onLog?("CarPlay 媒体会话已就绪，等待真实视频和手机音频请求。")
    }

    /// 记录控制和事件通道的资源字段，不输出身份或认证内容。
    func observeCommand(_ command: [String: Any], channel: String) {
        let type = command["type"] as? String ?? "unknown"
        onLog?("CarPlay \(channel)通道命令：\(type.prefix(80))")
        if type == "modesChanged" {
            if let params = command["params"] as? [String: Any] {
                for resource in params["resources"] as? [[String: Any]] ?? [] {
                    let fields = ["resourceID", "entity", "permanentEntity"].compactMap { key -> String? in
                        guard let value = resource[key] as? NSNumber else { return nil }
                        return "\(key)=\(value)"
                    }
                    onLog?("CarPlay resource [\(channel)]: \(fields.joined(separator: ", "))")
                }
                for state in params["appStates"] as? [[String: Any]] ?? [] {
                    let fields = ["appStateID", "entity", "speechMode", "state"].compactMap { key -> String? in
                        guard let value = state[key] as? NSNumber else { return nil }
                        return "\(key)=\(value)"
                    }
                    onLog?("CarPlay appState [\(channel)]: \(fields.joined(separator: ", "))")
                }
            }
        }
    }

    private var eventDiagnosticSummary: String {
        "事件密文接收=\(eventReceivedBytes)B 明文=\(eventPlaintextBytes)B 消息=\(eventMessages) 应答=\(eventResponses)；\(event?.diagnosticSummary ?? "TCP 不可用")"
    }

    private func logEventDiagnostics(reason: String, force: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        guard force || now - lastEventDiagnostic >= 15 else { return }
        lastEventDiagnostic = now
        onLog?("事件通道诊断 [\(reason)]：\(eventDiagnosticSummary)")
    }

    /// 所有事件请求共享同一个发送计数器和序号；不因超时重置加密状态。
    @discardableResult
    private func sendEventCommand(_ command: [String: Any], written: ((Int, Int32) -> Void)? = nil) throws -> Int {
        guard let event, let eventCipher else { throw ProtocolError.malformed("event channel unavailable") }
        let sequence = cseq + 1
        let plaintext = try CarPlayEventChannel.command(command, sequence: sequence)
        let wire = try eventCipher.encrypt(plaintext)
        cseq = sequence
        let began = ProcessInfo.processInfo.systemUptime
        let verbose = sequence <= 3
        if verbose {
            onLog?("事件命令准备 CSeq=\(sequence) 明文=\(plaintext.count)B 密文=\(wire.count)B；不记录载荷。")
        }
        try event.send(wire) { [weak self, weak event] error in
            guard let self, let event, self.event === event else { return }
            written?(sequence, error)
            if verbose || error != 0 {
                self.onLog?("事件 TCP 写入完成 CSeq=\(sequence) errno=\(error) 耗时=\(String(format: "%.0f", (ProcessInfo.processInfo.systemUptime - began) * 1000))ms；本机写入完成不代表手机已处理。")
                self.logEventDiagnostics(reason: "写入回调", force: true)
            }
        }
        return sequence
    }

    private func observeEventResponse(_ response: RTSPRequest) {
        eventResponses += 1
        let code = Int(response.target) ?? 0
        if (200...599).contains(code), let sequence = response.headers["cseq"].flatMap(CarPlayEventChannel.decimalSequence),
           pendingExpandCommands[sequence] != nil {
            markExpandCommandSent(sequence)
            finishExpandCommand(sequence, status: .response,
                                details: CarPlayEventChannel.responseDetails(response) + "；画面变化以实测为准。")
            return
        }
        if eventResponses <= 5 || !response.body.isEmpty || !(200...299).contains(code) {
            onLog?("事件命令应答：\(CarPlayEventChannel.responseDetails(response))")
        }
    }

    /// 在现有加密事件队列中顺序发送快捷操作，不通过手机 App 跳转或视频坐标模拟。
    func performCarPlayEvents(_ commands: [[String: Any]], title: String) {
        guard shortcutsAvailable else { return }
        do {
            for command in commands {
                try sendEventCommand(command)
            }
            onLog?("CarPlay 快捷操作已排队：\(title)；实际执行结果以手机界面为准。")
        } catch {
            onLog?("CarPlay 快捷操作发送失败：\(title)，\(error)")
            closeEventChannel()
        }
    }

    func touch(x: UInt16, y: UInt16, down: Bool) {
        guard event != nil, eventCipher != nil else { return }
        do {
            let report = Data([0, down ? 1 : 0, UInt8(truncatingIfNeeded: x), UInt8(truncatingIfNeeded: x >> 8),
                UInt8(truncatingIfNeeded: y), UInt8(truncatingIfNeeded: y >> 8), 1, 0, 0, 0, 0, 0])
            try sendEventCommand(["type": "hidSendReport", "uuid": "2a2a2a2a", "hidReport": report])
        } catch { onLog?("Touch write failed: \(error)"); closeEventChannel() }
    }
    private func deliverVideo(_ unit: Data) {
        VideoFrameDiagnostics.shared.record(\.received)
        if let onInstrumentVideo {
            let streamID = videoStreamID
            let wasWaiting = instrumentVideoDelivery.waitingForIDR
            let result = instrumentVideoDelivery.offer(unit) { data, resumed in
                return onInstrumentVideo(data, resumed, streamID)
            }
            reportDelivery(result, wasWaiting: wasWaiting, instrument: true)
        }
        if let onVideo {
            let wasWaiting = localVideoDelivery.waitingForIDR
            let result = localVideoDelivery.offer(unit, enqueue: onVideo)
            reportDelivery(result, wasWaiting: wasWaiting, instrument: false)
        }
        if localVideoDelivery.waitingForIDR || instrumentVideoDelivery.waitingForIDR {
            scheduleVideoRecovery()
        } else {
            stopVideoRecoveryTimer()
        }
    }

    private func reportDelivery(_ result: CarPlayVideoDelivery.Result, wasWaiting: Bool, instrument: Bool) {
        let output = instrument ? "仪表" : "手机预览"
        switch result {
        case .forwarded:
            break
        case .queueFull:
            VideoFrameDiagnostics.shared.record(instrument ? \.transcodeQueueDropped : \.mainQueueDropped)
            if !wasWaiting { onLog?("CarPlay \(output)队列满，暂停该路视频交付，等待有效 IDR。") }
        case .waitingForIDR:
            VideoFrameDiagnostics.shared.record(instrument ? \.instrumentRecoverySkipped : \.recoverySkipped)
        case .resumed:
            if let started = videoRecoveryStarted {
                let milliseconds = (ProcessInfo.processInfo.systemUptime - started) * 1000
                onLog?(String(format: "CarPlay %@恢复用 IDR 已入队，本轮已等待 %.0f ms。", output, milliseconds))
            }
        }
    }

    private func scheduleVideoRecovery() {
        guard videoRecoveryTimer == nil else { return }
        videoRecoveryStarted = ProcessInfo.processInfo.systemUptime
        requestKeyframe()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [weak self] in
            guard let self, self.localVideoDelivery.waitingForIDR || self.instrumentVideoDelivery.waitingForIDR else { return }
            self.requestKeyframe()
        }
        videoRecoveryTimer = timer
        timer.resume()
    }

    private func stopVideoRecoveryTimer() {
        videoRecoveryTimer?.cancel()
        videoRecoveryTimer = nil
        videoRecoveryStarted = nil
    }

    private func endVideoDelivery() {
        if video != nil { onInstrumentVideoEnded?(videoStreamID) }
        videoStreamID = UUID()
        stopVideoRecoveryTimer()
        localVideoDelivery = CarPlayVideoDelivery()
        instrumentVideoDelivery = CarPlayVideoDelivery()
    }

    /// 经现有加密事件通道请求新的 IDR，限制频率以免反复重启发送端编码器。
    func requestKeyframe() {
        guard videoPackets > 0, event != nil, eventCipher != nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastKeyframeRequest >= 2 else { return }
        do {
            try sendEventCommand(["type": "forceKeyFrame"])
            lastKeyframeRequest = now
            onLog?("视频关键帧请求已加入事件通道写入队列。")
        } catch { onLog?("视频关键帧请求失败：\(error)"); closeEventChannel() }
    }
    func stop() {
        if !stopped { logEventDiagnostics(reason: "停止会话", force: true) }
        stopped = true
        endVideoDelivery()
        stopExpandVideo()
        onShortcutAvailabilityChanged?()
        recorded = false
        audio.values.forEach { $0.stop() }; audio.removeAll()
        eventListener?.stop(); videoListener?.stop(); event?.stop(); video?.stop(); timing?.stop()
        eventListener = nil; videoListener = nil; event = nil; video = nil; timing = nil; screen = nil; eventCipher = nil
    }
    func feedback() throws -> Data? {
        guard !audio.isEmpty, let timing else { return nil }
        let streams = audio.map { $0.value.feedback(type: $0.key, ntp: timing.timestamp()) }
        return try PropertyListSerialization.data(fromPropertyList: ["streams": streams], format: .binary, options: 0)
    }
    /// A stream-specific teardown must not terminate the other live streams.
    func teardown(_ body: Data) throws -> Bool {
        guard !body.isEmpty, let values = try PropertyListSerialization.propertyList(from: body, format: nil) as? [String: Any],
              let streams = values["streams"] as? [[String: Any]], !streams.isEmpty else {
            onLog?("完整 TEARDOWN：音频流=\(audio.keys.sorted())")
            stop(); return true
        }
        for stream in streams {
            guard let type = stream["type"] as? NSNumber else { continue }
            onLog?("Stream-specific TEARDOWN: type=\(type)")
            if type.intValue == 110 {
                endVideoDelivery()
                video?.stop(); video = nil; videoListener?.stop(); videoListener = nil; screen = nil
            }
            if type.intValue == 111 { stopExpandVideo() }
            audio.removeValue(forKey: type.intValue)?.stop()
        }
        return false
    }
    deinit { stop() }
}
