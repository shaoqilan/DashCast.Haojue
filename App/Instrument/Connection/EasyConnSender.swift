import Foundation
import Network
import AVFoundation
import CoreImage

/// 亿连明文投屏：仪表反向连接后按需拉取当前来源的 H.264 视频。
final class EasyConnSender {
    enum ConnectionState { case disconnected, connecting, connected }
    private var connectionState = ConnectionState.disconnected
    var onConnectionState: ((ConnectionState) -> Void)?
    var onConnectedResolution: ((InstrumentVideoProfile.Size) -> Void)?
    private final class Channel {
        let connection: NWConnection
        let port: UInt16
        var buffer = Data()
        var phase = 0
        var pending = 0
        var receivedPackets = 0
        var lastCommand: UInt32?
        var lastBodyLength = 0
        init(_ connection: NWConnection, port: UInt16) { self.connection = connection; self.port = port }
    }
    private let queue = DispatchQueue(label: "TDSCarKit.easyConn", qos: .userInitiated)
    private var listeners: [UInt16: NWListener] = [:]
    private var channels: [UUID: Channel] = [:]
    private var invitation: NWConnection?
    private var invitationBuffer = Data()
    private var generation = UUID()
    private var configurationID = UUID()
    private var host = ""
    private var invitationPort: UInt16 = 10930
    private var ready = Set<UInt16>()
    private var accepted = false
    private var started = false
    private var lastVideoChannelActivity: TimeInterval = 0
    private var capture: EasyConnWire.Capture?
    private var h264: [Data] = []
    private var h264Bytes = 0
    // 独立于仪表连接保存当前完整 GOP，静止画面也可供后来加入的解码器起播。
    private var startupGOP: [Data] = []
    private var startupBytes = 0
    private var awaitingKeyframe = true
    private var dimensions = CMVideoDimensions(width: 0, height: 0)
    private var configuredDimensions = CMVideoDimensions(width: Int32(InstrumentVideoProfile.width), height: Int32(InstrumentVideoProfile.height))
    private var transcoder = InstrumentVideoTranscoder()
    private var secondaryScreenID: UUID?
    private var secondaryScreenFrame: CIImage?
    private let secondaryScreenSlot = DispatchSemaphore(value: 1)
    private var secondaryScreenCarPlay: SecondaryScreenCarPlay?
    private var secondaryScreenCarPlayDecoder: InstrumentVideoTranscoder?
    private var lastThemeKeyframeRequest: TimeInterval?
    private var carPlayQuality = InstrumentVideoProfile.Quality()
    private var lastCarPlayFrameTime: TimeInterval?
    private var secondaryScreenRestoration: UUID?
    private var carPlayInputRun: UUID?
    private var carPlayInputStream: UUID?
    private var sourceSampleBuilder = H264SampleBufferBuilder()
    private var inputFormatForLog: CMFormatDescription?
    private var diagnosticFrameCount = 0
    private var diagnosticSawB = false
    private var diagnosticUnknownSlice = false
    private var inputDiagnosticsEnabled = false
    private var encodedFrames = 0
    private var encodedBytes = 0
    private var encodingStarted = ProcessInfo.processInfo.systemUptime
    private var sourceFormat: CMFormatDescription?
    private var usingPlaceholder = false
    private var lastInputKeyframe: CMSampleBuffer?
    private var received = 0
    private var sent = 0
    private var sentBytes = 0
    private var lastStatus = TimeInterval(0)
    private var lastStatisticsLog = TimeInterval(0)
    private var heartbeat: DispatchSourceTimer?
    private var statusText = "等待开始 H.264 投屏"
    private let slots = DispatchSemaphore(value: 6)
    var onLog: ((String) -> Void)?
    struct OutputPreview {
        let secondaryScreenID: UUID?
        let frames: [Data]
    }

    /// 仪表队列发布最新解码帧，主题队列按需读取，避免积压待绘制的画面。
    final class SecondaryScreenCarPlay {
        struct Frame {
            let revision: UInt64
            let image: CIImage?
        }

        private let lock = NSLock()
        private var frame = Frame(revision: 0, image: nil)

        func latest() -> Frame {
            lock.lock()
            defer { lock.unlock() }
            return frame
        }

        func update(_ image: CIImage?) {
            lock.lock()
            defer { lock.unlock() }
            if image != nil || frame.image != nil {
                frame = Frame(revision: frame.revision &+ 1, image: image)
            }
        }
    }

    /// 在主队列交付已送入仪表发送通道的 Annex B 帧；nil 表示清空预览。
    var onOutputPreview: ((OutputPreview?) -> Void)?
    private var outputPreviewEnabled = false
    private var outputPreviewPending = 0
    private let outputPreviewEpochLock = NSLock()
    private var outputPreviewEpoch = UUID()
    private var outputPreviewAwaitingKeyframe = true
    private var sentPreviewGOP: [Data] = []
    private var sentPreviewBytes = 0
    var onStatus: ((String, Bool) -> Void)?
    var onNeedsKeyframe: (() -> Void)?

    /// 手动发送固定歌名与状态；完成仅表示本机 TCP 写入，实际显示需由用户核对。
    func sendMusicTest(status: Int, completion: @escaping (Result<Void, Error>) -> Void) {
        queue.async { [weak self] in
            guard let self else {
                DispatchQueue.main.async { completion(.failure(EasyConnWire.Failure.invalid("仪表连接已释放"))) }
                return
            }
            do {
                let body = try EasyConnWire.musicTestInformation(status: status)
                guard self.connectionState == .connected,
                      let target = self.channels.first(where: { $0.value.port == 10922 && $0.value.phase == 2 })?.key else {
                    throw EasyConnWire.Failure.invalid("请先连接仪表，再发送音乐测试信息。")
                }
                self.log("[亿连音乐测试] 提交 0x000202B0 status=\(status) page=14；固定测试歌名，不发送音频、不执行按键。")
                self.send(EasyConnWire.business(0x202B0, body), id: target) { [weak self] error in
                    if let error {
                        self?.log("[亿连音乐测试] 写入失败：\(error.localizedDescription)")
                        DispatchQueue.main.async { completion(.failure(error)) }
                    } else {
                        self?.log("[亿连音乐测试] 本机 TCP 写入完成；等待仪表 0x000202B1 应答，协议应答不代表页面已显示。")
                        DispatchQueue.main.async { completion(.success(())) }
                    }
                }
            } catch {
                self.log("[亿连音乐测试] 未发送：\(error.localizedDescription)")
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    func start(host: String, invitationPort: UInt16, sourceSize: InstrumentVideoProfile.Size,
               quality: InstrumentVideoProfile.Quality, placeholder: CMSampleBuffer? = nil) {
        queue.async { [weak self] in
            guard let self else { return }
            self.stopOnQueue()
            do {
                self.host = try EasyConnInvitation.ipv4(host)
                self.carPlayQuality = quality
                try self.configureOutput(sourceSize, quality: self.secondaryScreenID == nil ? quality : nil)
                if let placeholder, self.secondaryScreenID == nil {
                    do { try self.storePlaceholder(placeholder) }
                    catch { self.log("占位帧准备失败：\(error.localizedDescription)") }
                }
                self.log("仪表视频模式：解码并重新编码为 H.264 Baseline。")
                let outputQuality = self.transcoder.quality
                self.log("仪表初始视频输出（连接后按仪表尺寸协商）：\(sourceSize.width)×\(sourceSize.height)，按需拉帧，编码上限 \(outputQuality.frameRate.rawValue) fps，目标码率 \(outputQuality.bitrate.bitsPerSecond) bit/s，H.264 Baseline。")
                guard invitationPort > 0 else { throw EasyConnWire.Failure.invalid("仪表邀请端口无效") }
                self.invitationPort = invitationPort
                self.log("连接诊断：仪表目标=\(self.host):\(invitationPort)，手机监听=10922/10921/10920，进程=\(ProcessInfo.processInfo.processIdentifier)，会话=\(self.generation.uuidString.prefix(8))")
                self.setConnectionState(.connecting)
                let run = self.generation
                self.status("正在准备手机投屏端口…", running: true)
                for port: UInt16 in [10922, 10921, 10920] {
                    let listener = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: port)!)
                    self.listeners[port] = listener
                    listener.stateUpdateHandler = { [weak self] state in
                        guard let self, self.generation == run else { return }
                        if case .ready = state {
                            self.ready.insert(port)
                            if self.ready.count == 3 { self.invite(run: run) }
                        } else if case .failed(let error) = state { self.fail("手机端口 \(port) 无法监听：\(error.localizedDescription)") }
                    }
                    listener.newConnectionHandler = { [weak self] in self?.accept($0, port: port, run: run) }
                    listener.start(queue: self.queue)
                }
                self.queue.asyncAfter(deadline: .now() + 25) { [weak self] in
                    guard let self, self.generation == run, self.connectionState != .connected else { return }
                    self.fail("协商超时：请确认仪表正在等待连接、两端同网且防火墙允许访问。")
                }
            } catch { self.fail(error.localizedDescription) }
        }
    }
    func stop() { queue.async { [weak self] in self?.stopOnQueue(); self?.status("仪表已断开", running: false) } }
    private func stopOnQueue() {
        resetOutputPreviewStream()
        if !listeners.isEmpty || !channels.isEmpty {
            log("发起连接清理：监听端口=\(listeners.keys.sorted())，反向通道=\(channels.count)，邀请连接=\(invitation != nil)")
        }
        generation = UUID(); configurationID = UUID()
        setConnectionState(.disconnected)
        heartbeat?.cancel(); heartbeat = nil
        invitation?.cancel(); invitation = nil; invitationBuffer = Data()
        listeners.values.forEach { $0.cancel() }; listeners = [:]; ready = []
        channels.values.forEach { $0.connection.cancel() }; channels = [:]
        capture = nil
        lastVideoChannelActivity = 0
        h264 = []; h264Bytes = 0; awaitingKeyframe = true; accepted = false; started = false
        if secondaryScreenID != nil {
            secondaryScreenID = nil
            secondaryScreenFrame = nil
            setSecondaryScreenCarPlay(nil)
            startupGOP = []; startupBytes = 0
        }
        secondaryScreenRestoration = nil
        received = 0; sent = 0; sentBytes = 0; lastStatus = 0; lastStatisticsLog = 0
        transcoder.reset(); inputFormatForLog = nil; inputDiagnosticsEnabled = false
        encodedFrames = 0; encodedBytes = 0; encodingStarted = ProcessInfo.processInfo.systemUptime
    }
    private func status(_ message: String, running: Bool = true, summary: String? = nil) {
        statusText = message
        // 首页只展示连接结果；完整协商信息和帧数仍保留在诊断快照及日志中。
        let display = summary ?? (running ? (connectionState == .connected ? "连接正常" : "连接中") : "未连接")
        DispatchQueue.main.async { [weak self] in self?.onStatus?(display, running) }
    }
    private func setConnectionState(_ state: ConnectionState) {
        guard state != connectionState else { return }
        connectionState = state
        let run = generation
        let size = InstrumentVideoProfile.Size(width: Int(configuredDimensions.width), height: Int(configuredDimensions.height))
        DispatchQueue.main.async { [weak self] in
            guard let self, self.queue.sync(execute: { self.generation == run && self.connectionState == state }) else { return }
            if state == .connected, let size { self.onConnectedResolution?(size) }
            self.onConnectionState?(state)
        }
        if state == .connected { status(statusText) }
    }
    func connectionSnapshot() -> ConnectionState { queue.sync { connectionState } }
    /// 以仪表拉帧请求判断连接是否仍有响应。静止画面也会持续拉取，即使返回的是空包。
    func hasResponsiveConnection() -> Bool {
        queue.sync {
            connectionState == .connected && ProcessInfo.processInfo.systemUptime - lastVideoChannelActivity <= 8
        }
    }
    func snapshot() -> (String, Bool) { queue.sync { (statusText, !listeners.isEmpty) } }
    private func log(_ message: String) {
        DiagnosticFileLog.shared.append("[亿连] " + message)
        DispatchQueue.main.async { [weak self] in self?.onLog?("亿连：" + message) }
    }
    /// 只记录包头元数据和有限的协商状态，不输出业务正文、密钥或视频载荷。
    private func channelDiagnostic(_ id: UUID, _ channel: Channel) -> String {
        let command = channel.lastCommand.map { String(format: "0x%08X", $0) } ?? "无"
        return "channel=\(id.uuidString.prefix(8)) port=\(channel.port) phase=\(channel.phase) packets=\(channel.receivedPackets) lastCmd=\(command) lastBytes=\(channel.lastBodyLength) buffered=\(channel.buffer.count)"
    }
    private func expectedControlCommand(_ phase: Int) -> String {
        switch phase {
        case 0: return "0x0030 版本协商（可选），或 0x0010 视频配置"
        case 1: return "0x0010 视频配置"
        case 2: return "0x0070 启动视频"
        default: return "控制协商已完成；拉帧应使用 10920/0x0072"
        }
    }
    private func fail(_ message: String) {
        let channels = self.channels.sorted { $0.value.port < $1.value.port }.map { channelDiagnostic($0.key, $0.value) }.joined(separator: "；")
        log("断开快照：会话=\(generation.uuidString.prefix(8)) target=\(host):\(invitationPort) accepted=\(accepted) started=\(started) capture=\(capture != nil) readyPorts=\(ready.sorted())；\(channels.isEmpty ? "无反向通道" : channels)")
        RuntimeDiagnostics.shared.record("亿连会话结束 uptime=\(ProcessInfo.processInfo.systemUptime)：\(message)")
        stopOnQueue(); log(message); status(message, running: false, summary: "连接异常")
    }
    func healthSummary() -> String {
        queue.sync {
            let pulls = channels.values.filter { $0.port == 10920 }.reduce(0) { $0 + $1.receivedPackets }
            let elapsed = max(0.001, ProcessInfo.processInfo.systemUptime - encodingStarted)
            let rate = String(format: "%.1f fps / %.0f bit/s", Double(encodedFrames) / elapsed, Double(encodedBytes * 8) / elapsed)
            return "亿连连接=\(channels.count) 视频拉帧请求=\(pulls) 视频包=\(sent) 待发视频=\(h264Bytes)B 编码上限=\(transcoder.quality.frameRate.rawValue) fps 编码输出=\(encodedFrames)帧 运行均值=\(rate)"
        }
    }
    /// 仅记录尺寸、编码档次及标准色彩标记，不记录图像或完整参数集。
    private func logSourceFormat(_ format: CMFormatDescription, origin: String) {
        let size = CMVideoFormatDescriptionGetDimensions(format)
        var pointer: UnsafePointer<UInt8>?; var count = 0
        let status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: 0,
            parameterSetPointerOut: &pointer, parameterSetSizeOut: &count, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
        let codec: String
        if status == noErr, let pointer, count >= 4, count <= 4096 {
            let nal = Data(bytes: pointer, count: count)
            codec = (try? H264BitstreamInfo.sequence(nal).summary) ?? "SPS 头部无法解析，兼容性未知"
        } else { codec = "SPS 档次信息不可用" }
        let matrix = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_YCbCrMatrix) as? String ?? "未声明"
        let transfer = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String ?? "未声明"
        let fullRange = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_FullRangeVideo) as? Bool
        log("视频源格式：来源=\(origin) 实际=\(size.width)×\(size.height) \(codec) matrix=\(matrix) transfer=\(transfer) fullRange=\(fullRange.map { String($0) } ?? "未声明")")
        var ppsPointer: UnsafePointer<UInt8>?; var ppsCount = 0
        let ppsStatus = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: 1,
            parameterSetPointerOut: &ppsPointer, parameterSetSizeOut: &ppsCount, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
        if ppsStatus == noErr, let ppsPointer, ppsCount > 0, ppsCount <= 4096 {
            let pps = Data(bytes: ppsPointer, count: ppsCount)
            log("视频参数集：来源=\(origin) SPS=\(count)字节 PPS=\(ppsCount)字节 \((try? H264BitstreamInfo.picture(pps).summary) ?? "PPS 头部无法解析，兼容性未知")；不记录完整参数集。")
        } else { log("视频参数集：来源=\(origin) PPS 信息不可用。") }
        if origin == "CarPlay 输入", let capture, Int(size.width) != capture.width || Int(size.height) != capture.height {
            log("原始输入尺寸=\(size.width)×\(size.height)，仪表请求=\(capture.width)×\(capture.height)；经解码、等比缩放和重新编码后输出 \(configuredDimensions.width)×\(configuredDimensions.height)。")
        }
    }
    private func needKeyframe() {
        transcoder.requestKeyframe()
        if secondaryScreenID != nil {
            transcoder.repeatLatestFrame()
        } else if carPlayInputRun != nil {
            DispatchQueue.main.async { [weak self] in self?.onNeedsKeyframe?() }
        }
    }
    private func invite(run: UUID) {
        guard invitation == nil else { return }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: invitationPort)!, using: .tcp)
        invitation = connection
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, self.generation == run else { return }
            if case .ready = state {
                let body = try! JSONSerialization.data(withJSONObject: ["phoneType": "iPhone", "packageName": "local.tds.carkit"])
                connection.send(content: EasyConnWire.business(0x70000010, body), completion: .contentProcessed { [weak self] error in
                    guard let self, self.generation == run else { return }
                    if let error { self.fail("邀请发送失败：\(error.localizedDescription)") }
                    else { self.readInvitation(connection, run: run) }
                })
            } else if case .failed(let error) = state { self.fail("邀请连接失败：\(error.localizedDescription)") }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, self.generation == run, !self.accepted else { return }
            self.fail("仪表未确认邀请，请检查 TCP \(self.invitationPort) 和本地网络权限。")
        }
    }
    private func readInvitation(_ connection: NWConnection, run: UUID) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, done, error in
            guard let self, self.generation == run else { return }
            do {
                if let data { self.invitationBuffer.append(data) }
                guard self.invitationBuffer.count <= 65536 else { throw EasyConnWire.Failure.invalid("邀请应答过长") }
                if let packet = try EasyConnWire.next(&self.invitationBuffer, business: true) {
                    self.log(String(format: "邀请应答 cmd=0x%08X bytes=%d", packet.command, packet.body.count))
                    let json = try JSONSerialization.jsonObject(with: packet.body) as? [String: Any]
                    guard packet.command == 0x70000011, json?["status"] as? Bool == true else { throw EasyConnWire.Failure.invalid("仪表拒绝了连接邀请") }
                    self.accepted = true; connection.cancel(); self.invitation = nil
                    self.log("仪表已接受邀请，等待反向协商；尚不代表收到视频。")
                    if !self.started { self.status("仪表已接受，等待投屏协商…") }
                } else if done || error != nil { self.fail("邀请应答截断或连接断开") }
                else { self.readInvitation(connection, run: run) }
            } catch { self.fail(error.localizedDescription) }
        }
    }
    private func accept(_ connection: NWConnection, port: UInt16, run: UUID) {
        guard generation == run, case .hostPort(let peer, _) = connection.endpoint,
              "\(peer)" == host, channels.values.filter({ $0.port == port }).count < (port == 10922 ? 2 : 1) else { connection.cancel(); return }
        let id = UUID(); channels[id] = Channel(connection, port: port)
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, self.generation == run else { return }
            if case .ready = state {
                self.log("仪表已连接手机端口 \(port)，对端=\(connection.endpoint)，channel=\(id.uuidString.prefix(8))，初始 phase=0")
                if port == 10920 && self.started {
                    self.lastVideoChannelActivity = ProcessInfo.processInfo.systemUptime
                    self.setConnectionState(.connected)
                }
                self.read(id, run: run)
            }
            else if case .failed(let error) = state { self.fail("通道 \(port) 连接失败：\(error)。请返回应用后重新连接仪表。") }
        }
        connection.start(queue: queue)
    }
    private func read(_ id: UUID, run: UUID) {
        guard let channel = channels[id] else { return }
        channel.connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, done, error in
            guard let self, self.generation == run else { return }
            do {
                if let data { channel.buffer.append(data) }
                guard channel.buffer.count <= 65536 else { throw EasyConnWire.Failure.invalid("请求缓冲区过长") }
                while let packet = try EasyConnWire.next(&channel.buffer, business: channel.port == 10922) {
                    try self.handle(packet, id: id)
                }
                if done || error != nil { self.fail("通道 \(channel.port) 已断开；请重新开始连接。") }
                else { self.read(id, run: run) }
            } catch {
                let headerLength = channel.port == 10922 ? 16 : 8
                let header = channel.buffer.count >= headerLength
                    ? channel.buffer.prefix(headerLength).map { String(format: "%02X", $0) }.joined(separator: " ") : "不足完整包头"
                self.log("通道解析或处理失败：\(self.channelDiagnostic(id, channel))，pendingHeader=\(header)，原因=\(error.localizedDescription)")
                self.fail(error.localizedDescription)
            }
        }
    }
    private func send(_ data: Data, id: UUID, completion: ((Error?) -> Void)? = nil) {
        guard let channel = channels[id] else { completion?(EasyConnWire.Failure.invalid("仪表通道已关闭")); return }
        guard channel.pending + data.count <= 8 * 1024 * 1024 else {
            let error = EasyConnWire.Failure.invalid("仪表读取过慢，发送队列已清理，请重新连接。")
            fail(error.localizedDescription); completion?(error); return
        }
        channel.pending += data.count
        if channel.port == 10921, data.count >= 8 {
            log(String(format: "控制应答排队 channel=%@ port=%d phase=%d cmd=0x%04X bytes=%u", String(id.uuidString.prefix(8)), Int(channel.port), channel.phase, EasyConnWire.integer(data, 0, 2), EasyConnWire.integer(data, 2, 2)))
        } else if channel.port == 10922, data.count >= 16 {
            let command = EasyConnWire.integer(data, 0)
            if [UInt32(0x10001), 0x10011, 0x20001].contains(command) {
                log(String(format: "业务握手应答排队 channel=%@ phase=%d cmd=0x%08X bytes=%d", String(id.uuidString.prefix(8)), channel.phase, command, data.count - 16))
            }
        }
        let run = generation
        channel.connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self, self.generation == run else {
                completion?(EasyConnWire.Failure.invalid("仪表会话已变化，本次测试结果已作废")); return
            }
            channel.pending -= data.count
            if let error { self.fail("写入失败：\(error.localizedDescription)") }
            completion?(error)
        })
    }
    private func handle(_ packet: EasyConnWire.Packet, id: UUID) throws {
        guard let channel = channels[id] else { return }
        let command = packet.command
        channel.receivedPackets += 1; channel.lastCommand = command; channel.lastBodyLength = packet.body.count
        let previousPhase = channel.phase
        defer {
            if channel.phase != previousPhase {
                log("协商阶段变化：channel=\(id.uuidString.prefix(8)) port=\(channel.port) phase=\(previousPhase) → \(channel.phase)")
            }
        }
        if channel.port == 10921 {
            log(String(format: "控制协商收包 channel=%@ port=%d phase=%d cmd=0x%04X bytes=%d expected=%@", String(id.uuidString.prefix(8)), Int(channel.port), channel.phase, command, packet.body.count, expectedControlCommand(channel.phase)))
        } else if channel.port == 10922 && (channel.phase == 0 || command == 0x10010) {
            log(String(format: "业务握手收包 channel=%@ phase=%d cmd=0x%08X bytes=%d", String(id.uuidString.prefix(8)), channel.phase, command, packet.body.count))
        } else if channel.port == 10920 && channel.receivedPackets == 1 {
            log(String(format: "首次视频拉帧 channel=%@ cmd=0x%04X bytes=%d started=%@ capture=%@", String(id.uuidString.prefix(8)), command, packet.body.count, String(started), String(capture != nil)))
        }
        if channel.port == 10922 {
            if channel.phase == 0 {
                guard command == 0x10000 || command == 0x20000 else { throw EasyConnWire.Failure.invalid("业务握手顺序错误") }
                channel.phase = command == 0x10000 ? 1 : 2
                send(EasyConnWire.business(command + 1), id: id)
                if channel.phase == 2 { startHeartbeat(id) }
            } else if command == 0x10010, channel.phase == 1 {
                _ = try JSONSerialization.jsonObject(with: packet.body)
                log(EasyConnWire.buttonCapabilityDiagnostic(packet.body))
                log("按键操作已禁用：仪表报文仅记录和协议应答，不学习、不映射；系统媒体命令由独立的[媒体命令监听]记录。")
                // 使用标准端口和原始 Annex B 载荷；不声明官方 iOS RV 的 phoneOs 字段。
                let info = try JSONSerialization.data(withJSONObject: ["phoneType": "iPhone", "phoneName": "TDS Car Kit", "packageName": "local.tds.carkit", "supportFunction": 0, "token": 0] as [String: Any])
                send(EasyConnWire.business(0x10011, info), id: id)
            } else if command == 0x202B1 {
                log("[亿连音乐测试] 收到仪表音乐信息应答 0x000202B1（\(packet.body.count) 字节）；不据此判定页面显示或音频通道。")
            } else if command == 0x10630 {
                // 部分仪表等待该确认才继续视频协商；协议确认不启动天气服务。
                guard packet.body.isEmpty else {
                    send(EasyConnWire.business(0x80000020, Data("{\"errCode\":-2147483647}".utf8)), id: id)
                    log("天气功能保持停用：请求载荷异常，仅返回协议错误，不查询天气。")
                    return
                }
                send(EasyConnWire.business(0x10631), id: id) { [weak self] error in
                    guard error == nil else { return }
                    self?.log("天气功能保持停用：已发送请求确认 0x00010631，继续等待控制/视频协商；不定位、不查询、不发送天气结果。")
                }
            } else if command == 0x20341 {
                log("天气功能保持停用：忽略旧天气结果确认 0x00020341。")
            } else if command == 0x70000000 { send(EasyConnWire.business(0x70000001), id: id) }
            else if command != 0x70000001 {
                let observation = EasyConnWire.observeBusiness(packet)
                log(observation.message)
                if let reply = observation.reply {
                    let body = reply == 0x80000020 ? Data("{\"errCode\":-2147483647}".utf8) : Data()
                    send(EasyConnWire.business(reply, body), id: id)
                }
            }
        } else if channel.port == 10921 {
            if command == 64, packet.body.isEmpty {
                send(EasyConnWire.control(65), id: id)
            } else if command == 48, channel.phase == 0 {
                channel.phase = 1; send(EasyConnWire.control(49, EasyConnWire.little(5002) + EasyConnWire.little(1)), id: id)
            } else if command == 16, channel.phase == 0 || channel.phase == 1 {
                // 实际豪爵仪表可省略版本查询，直接发送同一格式的视频配置。
                if channel.phase == 0 { log("仪表未查询版本，直接发送视频配置；按直接配置流程继续协商。") }
                log("视频配置字段：" + EasyConnWire.captureDiagnostic(packet.body))
                let config = try EasyConnWire.Capture(packet.body)
                guard let size = InstrumentVideoProfile.Size(width: config.width, height: config.height) else {
                    throw EasyConnWire.Failure.invalid("仪表尺寸必须为 16～2048 的偶数宽高，实际 \(config.width)×\(config.height)")
                }
                try configureOutput(size)
                capture = config; configurationID = UUID(); h264 = []; h264Bytes = 0; awaitingKeyframe = true
                if !startupGOP.isEmpty {
                    h264 = startupGOP; h264Bytes = startupBytes; awaitingKeyframe = false
                    let origin = secondaryScreenID != nil ? "副屏" : usingPlaceholder ? "占位" : "真实 CarPlay"
                    log("已准备当前\(origin)画面供仪表起播：\(startupGOP.count) 个 H.264 样本 / \(startupBytes) 字节。")
                }
                let reply: Data
                let width = dimensions.width > 0 ? dimensions.width : configuredDimensions.width
                let height = dimensions.height > 0 ? dimensions.height : configuredDimensions.height
                reply = config.makeReply(width: Int(width), height: Int(height))
                if config.supportExtendedProtocol != 0 {
                    log("仪表声明扩展能力=\(config.supportExtendedProtocol)，本端应答 supportExtendProtocol=0，使用普通 H.264 配置。")
                }
                channel.phase = 2; send(EasyConnWire.control(17, reply), id: id)
                log("仪表请求：\(config.width)×\(config.height)，fps=\(config.framesPerSecond)（0 为按需拉帧），\(config.bitrate) bit/s。")
                let quality = transcoder.quality
                log("已协商 H.264 Baseline：\(width)×\(height)；按需拉帧，编码上限 \(quality.frameRate.rawValue) fps，实际编码目标 \(quality.bitrate.bitsPerSecond) bit/s。")
                if Int(width) != config.width || Int(height) != config.height {
                    throw EasyConnWire.Failure.invalid("编码输出与仪表尺寸不一致：\(width)×\(height)，请求 \(config.width)×\(config.height)")
                }
                if dimensions.width == 0 { log("尚无真实视频样本，暂按配置尺寸应答；首个样本到达后会记录实际尺寸。") }
                needKeyframe()
            } else if command == 112, channel.phase == 2 {
                started = true; channel.phase = 3; send(EasyConnWire.control(113), id: id)
                status("已协商，等待仪表拉取画面…")
            } else {
                let detail = String(format: "cmd=0x%04X bytes=%d phase=%d expected=%@", command, packet.body.count, channel.phase, expectedControlCommand(channel.phase))
                throw EasyConnWire.Failure.invalid("控制命令或配置顺序不支持：" + detail)
            }
        } else {
            guard command == 114, packet.body.isEmpty, started, capture != nil else { throw EasyConnWire.Failure.invalid("视频请求需在协商启动之后") }
            lastVideoChannelActivity = ProcessInfo.processInfo.systemUptime
            if h264.isEmpty {
                do { try storeLiveOutput(transcoder.encodePendingFrameIfReady()) }
                catch { recoverVideoTranscoding(after: error) }
            }
            let frame = h264.isEmpty ? Data() : h264.removeFirst()
            h264Bytes -= frame.count
            guard frame.count <= EasyConnWire.maxPayload else { throw EasyConnWire.Failure.invalid("视频帧超过 4MB") }
            send(EasyConnWire.little(UInt32(frame.count)) + frame, id: id)
            guard channels[id] != nil else { return }
            VideoFrameDiagnostics.shared.record(frame.isEmpty ? \.emptyReplies : \.nonemptyReplies)
            if !frame.isEmpty {
                sent += 1; sentBytes += frame.count
                publishOutputPreview(frame)
            }
            reportStatistics()
        }
    }
    private func startHeartbeat(_ id: UUID) {
        heartbeat?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 4, repeating: 4)
        timer.setEventHandler { [weak self] in self?.send(EasyConnWire.business(0x70000000), id: id) }
        heartbeat = timer; timer.resume()
    }

    /// 按键提示只叠加到真实 CarPlay 视频；传空值时清除提示。
    func setButtonFeedback(_ button: CarPlayInputButton?) {
        queue.async { [weak self] in
            guard let self, self.connectionState == .connected, self.started,
                  self.capture != nil, self.secondaryScreenID == nil, !self.usingPlaceholder else { return }
            self.transcoder.setButtonFeedback(button)
        }
    }

    /// 接收队列直接提交压缩数据，仪表队列拥有样本构造和转码状态。
    func enqueueCarPlay(_ accessUnit: Data, resumesAfterLoss: Bool, run: UUID, stream: UUID) -> Bool {
        guard slots.wait(timeout: .now()) == .success else { return false }
        queue.async { [weak self, slots] in
            defer { slots.signal() }
            guard let self, self.carPlayInputRun == run else { return }
            if self.carPlayInputStream != stream {
                self.carPlayInputStream = stream
                self.sourceSampleBuilder = H264SampleBufferBuilder()
                self.lastCarPlayFrameTime = nil
                self.resetSecondaryScreenCarPlay()
                if self.secondaryScreenID == nil && !self.usingPlaceholder {
                    self.lastInputKeyframe = nil
                    self.discardVideoReferenceFrames()
                }
            }
            do {
                guard let (sample, keyframe, _) = try self.sourceSampleBuilder.makeSample(accessUnit: accessUnit) else { return }
                self.lastCarPlayFrameTime = ProcessInfo.processInfo.systemUptime
                if self.secondaryScreenCarPlay != nil {
                    self.decodeSecondaryScreenCarPlay(sample, keyframe: keyframe, resumesAfterLoss: resumesAfterLoss)
                    return
                }
                guard self.secondaryScreenID == nil else { return }
                self.transcode(sample, keyframe: keyframe, resumesAfterLoss: resumesAfterLoss)
            } catch {
                if self.secondaryScreenCarPlay != nil {
                    self.resetSecondaryScreenCarPlay()
                    self.requestSecondaryScreenCarPlayKeyframe()
                    return
                }
                guard self.secondaryScreenID == nil else { return }
                self.lastInputKeyframe = nil
                self.recoverVideoTranscoding(after: error)
            }
        }
        return true
    }

    private func decodeSecondaryScreenCarPlay(_ sample: CMSampleBuffer, keyframe: Bool, resumesAfterLoss: Bool) {
        if resumesAfterLoss { resetSecondaryScreenCarPlay() }
        guard let secondaryScreenCarPlayDecoder, let format = CMSampleBufferGetFormatDescription(sample) else { return }
        do {
            if let image = try secondaryScreenCarPlayDecoder.decode(sample, format: format, keyframe: keyframe) {
                secondaryScreenCarPlay?.update(image)
            } else if secondaryScreenCarPlayDecoder.needsInputKeyframe {
                secondaryScreenCarPlay?.update(nil)
                requestSecondaryScreenCarPlayKeyframe()
            }
        } catch {
            resetSecondaryScreenCarPlay()
            requestSecondaryScreenCarPlayKeyframe()
        }
    }

    private func requestSecondaryScreenCarPlayKeyframe() {
        guard carPlayInputRun != nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if let lastThemeKeyframeRequest, now - lastThemeKeyframeRequest < 1 { return }
        lastThemeKeyframeRequest = now
        DispatchQueue.main.async { [weak self] in self?.onNeedsKeyframe?() }
    }

    private func resetSecondaryScreenCarPlay() {
        secondaryScreenCarPlayDecoder?.reset()
        secondaryScreenCarPlay?.update(nil)
    }

    /// 通道结束时清除主题中的旧视频，静止但仍连接的画面继续显示。
    func endCarPlayThemeInput(run: UUID, stream: UUID) {
        queue.async { [weak self] in
            guard let self, self.carPlayInputRun == run, self.carPlayInputStream == stream else { return }
            self.resetSecondaryScreenCarPlay()
            self.lastThemeKeyframeRequest = nil
        }
    }

    private func setSecondaryScreenCarPlay(_ frames: SecondaryScreenCarPlay?) {
        secondaryScreenCarPlay?.update(nil)
        secondaryScreenCarPlay = frames
        secondaryScreenCarPlayDecoder = frames == nil ? nil : InstrumentVideoTranscoder()
        lastThemeKeyframeRequest = nil
        if frames != nil { requestSecondaryScreenCarPlayKeyframe() }
    }

    private func transcode(_ sample: CMSampleBuffer, keyframe: Bool, resumesAfterLoss: Bool) {
        if self.usingPlaceholder {
            guard keyframe else { self.needKeyframe(); return }
            self.resetVideoOnQueue()
            self.log("占位画面切换为仪表专用转码的 CarPlay 视频。")
        } else if resumesAfterLoss {
            self.lastInputKeyframe = nil
            self.discardVideoReferenceFrames()
        }
        guard let format = CMSampleBufferGetFormatDescription(sample) else { return }
        let changed = self.inputFormatForLog.map { !CMFormatDescriptionEqual($0, otherFormatDescription: format) } ?? true
        let logging = DiagnosticFileLog.shared.isEnabled
        if changed || (logging && !self.inputDiagnosticsEnabled) {
            self.diagnosticFrameCount = 0; self.diagnosticSawB = false; self.diagnosticUnknownSlice = false
            self.logSourceFormat(format, origin: "CarPlay 输入")
        }
        self.inputDiagnosticsEnabled = logging
        self.recordOriginalSliceTypes(sample)
        self.inputFormatForLog = format
        self.received += 1
        if keyframe { self.lastInputKeyframe = sample }

        do {
            if self.transcoder.needsInputKeyframe && !keyframe { self.needKeyframe(); return }
            let output = try self.transcoder.process(sample, keyframe: keyframe)
            try self.storeLiveOutput(output)
            if output != nil { self.secondaryScreenRestoration = nil }
        } catch {
            self.recoverVideoTranscoding(after: error)
        }
    }
    private func storeLiveOutput(_ output: (sample: CMSampleBuffer, keyframe: Bool)?) throws {
        guard let output else { return }
        try storeEncoded(output.sample, keyframe: output.keyframe)
        VideoFrameDiagnostics.shared.record(\.encoded)
    }

    /// 清理失败的转码状态，等待源关键帧恢复仪表画面。
    private func recoverVideoTranscoding(after error: Error) {
        discardVideoReferenceFrames()
        if let secondaryScreenFrame {
            do { try storeLiveOutput(transcoder.processImage(secondaryScreenFrame, forceOutput: true)) }
            catch { log("媒体关键帧恢复失败：\(error.localizedDescription)") }
        }
        log("视频转码失败：\(error.localizedDescription)"); needKeyframe()
    }

    /// 重启转码参考帧链，并清除还未发送的旧画面。
    private func discardVideoReferenceFrames() {
        startupGOP = []; startupBytes = 0
        h264 = []; h264Bytes = 0; awaitingKeyframe = true
        transcoder.reset()
    }

    /// 仅复制少量切片头观察 B 类切片；未观察到 B 类切片不能作为全程无 B 帧的证明。
    private func recordOriginalSliceTypes(_ sample: CMSampleBuffer) {
        guard inputDiagnosticsEnabled, let block = CMSampleBufferGetDataBuffer(sample),
              let format = CMSampleBufferGetFormatDescription(sample) else { return }
        var nalLength: Int32 = 0
        let status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: 0,
            parameterSetPointerOut: nil, parameterSetSizeOut: nil, parameterSetCountOut: nil, nalUnitHeaderLengthOut: &nalLength)
        guard status == noErr, [1, 2, 4].contains(Int(nalLength)) else { return }
        let total = CMBlockBufferGetDataLength(block), prefixLength = Int(nalLength)
        var offset = 0, inspected = 0, types = Set<Int>(), unknown = false
        while offset < total && inspected < 64 {
            guard total - offset >= prefixLength else { unknown = true; break }
            var prefix = [UInt8](repeating: 0, count: prefixLength)
            let read = prefix.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: offset, dataLength: prefixLength, destination: $0.baseAddress!)
            }
            guard read == noErr else { unknown = true; break }
            let length = prefix.reduce(0) { ($0 << 8) | Int($1) }
            offset += prefixLength
            guard length > 0, length <= total - offset else { unknown = true; break }
            let headerCount = min(length, 128)
            var header = Data(count: headerCount)
            let copied = header.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: offset, dataLength: headerCount, destination: $0.baseAddress!)
            }
            guard copied == noErr, let byte = header.first else { unknown = true; break }
            let nalType = Int(byte & 31)
            if nalType == 1 || nalType == 5 {
                if let type = try? H264BitstreamInfo.sliceType(header) { types.insert(type) }
                else { unknown = true }
            } else if [2, 3, 4, 19, 20, 21].contains(nalType) { unknown = true }
            offset += length; inspected += 1
        }
        if offset != total { unknown = true }
        guard !types.isEmpty || unknown else { return }
        diagnosticFrameCount += 1
        if diagnosticFrameCount == 1 {
            let names = ["P", "B", "I", "SP", "SI"]
            log("CarPlay 原始切片观察：首个访问单元类型=\(types.sorted().map { names[$0] }.joined(separator: "/"))；这是压缩码流切片类型，不是显示缓冲像素格式。")
        }
        if unknown && !diagnosticUnknownSlice {
            diagnosticUnknownSlice = true
            log("CarPlay 原始切片观察：存在未解析或不支持的切片头，不能确认是否无 B 帧。")
        }
        if types.contains(1) && !diagnosticSawB {
            diagnosticSawB = true
            log("CarPlay 原始切片观察：已发现 B 类切片；仪表输出仍经过 Baseline 重新编码。")
        }
        if diagnosticFrameCount == 120 {
            log("CarPlay 原始切片观察：已观察 120 个访问单元，B类切片=\(diagnosticSawB ? "已发现" : "尚未发现（不保证后续没有）")，解析完整=\(!diagnosticUnknownSlice)。")
        }
    }

    /// 输出队列保留完整参考帧链；每次拉帧只返回一个访问单元。
    private func storeEncoded(_ sample: CMSampleBuffer, keyframe: Bool) throws {
        appendEncoded(try prepareEncoded(sample, keyframe: keyframe), keyframe: keyframe)
    }

    private func prepareEncoded(_ sample: CMSampleBuffer, keyframe: Bool) throws
        -> (annex: Data, format: CMFormatDescription, size: CMVideoDimensions) {
        guard let format = CMSampleBufferGetFormatDescription(sample) else { throw EasyConnWire.Failure.invalid("编码帧缺少格式") }
        let size = CMVideoFormatDescriptionGetDimensions(format)
        guard size.width == configuredDimensions.width, size.height == configuredDimensions.height else {
            throw EasyConnWire.Failure.invalid("转码输出尺寸错误：\(size.width)×\(size.height)")
        }
        return (try Self.annexB(sample, keyframe: keyframe), format, size)
    }

    private func appendEncoded(_ frame: (annex: Data, format: CMFormatDescription, size: CMVideoDimensions), keyframe: Bool) {
        let (annex, format, size) = frame
        if sourceFormat == nil {
            logSourceFormat(format, origin: secondaryScreenID != nil ? "仪表副屏编码输出" : usingPlaceholder ? "仪表占位编码输出" : "仪表 Baseline 编码输出")
        }
        sourceFormat = format; dimensions = size
        encodedFrames += 1; encodedBytes += annex.count
        if keyframe { startupGOP = []; startupBytes = 0 }
        if keyframe || !startupGOP.isEmpty {
            if startupBytes + annex.count <= EasyConnWire.maxPayload && startupGOP.count < 120 {
                startupGOP.append(annex); startupBytes += annex.count
            } else { startupGOP = []; startupBytes = 0; needKeyframe() }
        }
        guard !listeners.isEmpty, capture != nil else { return }
        if awaitingKeyframe && !keyframe { return }
        if h264Bytes + annex.count > EasyConnWire.maxPayload || h264.count >= 120 {
            h264 = []; h264Bytes = 0; awaitingKeyframe = true; needKeyframe()
            if !keyframe { return }
        }
        awaitingKeyframe = false; h264.append(annex); h264Bytes += annex.count
    }
    private func reportStatistics() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastStatus >= 2 else { return }
        lastStatus = now
        let source = secondaryScreenID != nil ? "副屏投送" : "CarPlay 收帧 \(received)"
        status("\(source) · 已发 \(sent) 帧 / \(sentBytes / 1024) KB\(sent == 0 ? " · 等待画面" : "")")
        if now - lastStatisticsLog >= 10 {
            lastStatisticsLog = now
            log("\(source)，已提交发送 \(sent) 个视频包 / \(sentBytes) 字节")
        }
    }
    /// 开关 CarPlay 输入代次并应用该会话的画质，防止旧帧覆盖新会话或占位画面。
    func setCarPlayInputRun(_ run: UUID?, quality: InstrumentVideoProfile.Quality) {
        queue.async { [weak self] in
            guard let self else { return }
            self.carPlayInputRun = run
            self.carPlayInputStream = nil
            self.lastCarPlayFrameTime = nil
            self.carPlayQuality = quality
            self.sourceSampleBuilder = H264SampleBufferBuilder()
            self.resetSecondaryScreenCarPlay()
            self.lastThemeKeyframeRequest = nil
            guard self.secondaryScreenID == nil else { return }
            self.resetVideoOnQueue(quality: quality)
        }
    }

    /// 先准备新源的首张关键帧，再替换发送缓存；失败时保留当前画面。
    func beginSecondaryScreen(id: UUID, frame: CIImage, quality: InstrumentVideoProfile.Quality, carPlay: SecondaryScreenCarPlay? = nil,
                    completion: @escaping (Result<Void, Error>) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            let result = Result {
                guard self.connectionState == .connected else { throw EasyConnWire.Failure.invalid("请先连接仪表") }
                guard let size = InstrumentVideoProfile.Size(width: Int(self.configuredDimensions.width),
                                                              height: Int(self.configuredDimensions.height)) else {
                    throw EasyConnWire.Failure.invalid("仪表画面尺寸无效")
                }
                let encoder = InstrumentVideoTranscoder()
                encoder.reset(quality: quality)
                try encoder.configure(size: size)
                guard let output = try encoder.processImage(frame, forceOutput: true), output.keyframe else {
                    throw EasyConnWire.Failure.invalid("无法生成副屏起播关键帧")
                }
                let prepared = try self.prepareEncoded(output.sample, keyframe: true)
                self.resetVideoOnQueue()
                self.transcoder = encoder
                self.secondaryScreenRestoration = nil
                self.secondaryScreenID = id
                self.secondaryScreenFrame = frame
                self.setSecondaryScreenCarPlay(carPlay)
                self.appendEncoded(prepared, keyframe: true)
                VideoFrameDiagnostics.shared.record(\.encoded)
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// 最多接收一个尚未处理的副屏像素帧。
    func offerSecondaryScreenFrame(id: UUID, frame: CIImage) -> Bool {
        guard secondaryScreenSlot.wait(timeout: .now()) == .success else { return false }
        queue.async { [weak self, secondaryScreenSlot] in
            defer { secondaryScreenSlot.signal() }
            guard let self, self.secondaryScreenID == id, self.connectionState == .connected else { return }
            self.secondaryScreenFrame = frame
            self.transcoder.stageImage(frame)
        }
        return true
    }

    /// 停止副屏，优先等待已活跃的 CarPlay 送来可解码的关键帧。
    func endSecondaryScreen(ids: Set<UUID>, placeholder: CMSampleBuffer?) {
        queue.async { [weak self] in
            guard let self, let id = self.secondaryScreenID, ids.contains(id) else { return }
            self.secondaryScreenID = nil
            self.secondaryScreenFrame = nil
            self.setSecondaryScreenCarPlay(nil)
            self.resetVideoOnQueue(quality: self.carPlayQuality)
            self.secondaryScreenRestoration = id
            let freshCarPlay = self.lastCarPlayFrameTime.map { ProcessInfo.processInfo.systemUptime - $0 < 2 } ?? false
            self.needKeyframe()
            if freshCarPlay {
                self.queue.asyncAfter(deadline: .now() + 1) { [weak self] in
                    self?.restoreSecondaryScreenPlaceholder(id: id, sample: placeholder)
                }
            } else {
                self.restoreSecondaryScreenPlaceholder(id: id, sample: placeholder)
            }
        }
    }

    private func restoreSecondaryScreenPlaceholder(id: UUID, sample: CMSampleBuffer?) {
        guard secondaryScreenRestoration == id, let sample else { return }
        do { try storePlaceholder(sample) }
        catch { log("副屏结束后的占位帧准备失败：\(error.localizedDescription)") }
    }

    /// 从已发送的画面恢复本机预览，开关不控制仪表编码或发送。
    func setOutputPreviewEnabled(_ enabled: Bool) {
        queue.async { [weak self] in
            guard let self, enabled || self.outputPreviewEnabled else { return }
            self.outputPreviewEnabled = enabled
            self.resetOutputPreview()
            self.replayOutputPreviewIfReady()
        }
    }

    private func resetOutputPreviewStream() {
        sentPreviewGOP = []
        sentPreviewBytes = 0
        resetOutputPreview()
    }

    /// 清空预览代次，丢弃尚未交付的旧尺寸帧；待处理数量仍由原回调归还。
    private func resetOutputPreview() {
        let epoch = UUID()
        outputPreviewEpochLock.lock()
        outputPreviewEpoch = epoch
        outputPreviewEpochLock.unlock()
        outputPreviewAwaitingKeyframe = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.currentOutputPreviewEpoch() == epoch else { return }
            self.onOutputPreview?(nil)
        }
    }

    private func currentOutputPreviewEpoch() -> UUID {
        outputPreviewEpochLock.lock()
        defer { outputPreviewEpochLock.unlock() }
        return outputPreviewEpoch
    }

    /// 仅旁路复制已提交仪表发送的帧；主队列积压时只丢弃预览并等待下一关键帧。
    private func publishOutputPreview(_ frame: Data) {
        guard onOutputPreview != nil else { return }
        // 本端在每个关键帧前写入 SPS/PPS，已发送的 GOP 可独立供本机解码。
        let keyframe = frame.count > 4 && frame[frame.startIndex + 4] & 0x1f == 7
        if keyframe {
            sentPreviewGOP = []
            sentPreviewBytes = 0
        }
        if keyframe || !sentPreviewGOP.isEmpty {
            if sentPreviewGOP.count < 120, sentPreviewBytes + frame.count <= EasyConnWire.maxPayload {
                sentPreviewGOP.append(frame)
                sentPreviewBytes += frame.count
            } else {
                sentPreviewGOP = []
                sentPreviewBytes = 0
            }
        }
        guard outputPreviewEnabled else { return }
        guard outputPreviewPending < 6 else {
            if !outputPreviewAwaitingKeyframe { resetOutputPreview() }
            return
        }
        if outputPreviewAwaitingKeyframe {
            replayOutputPreviewIfReady()
        } else {
            deliverOutputPreview([frame])
        }
    }

    private func replayOutputPreviewIfReady() {
        guard outputPreviewEnabled, outputPreviewAwaitingKeyframe, outputPreviewPending < 6, !sentPreviewGOP.isEmpty else { return }
        outputPreviewAwaitingKeyframe = false
        deliverOutputPreview(sentPreviewGOP)
    }

    private func deliverOutputPreview(_ frames: [Data]) {
        outputPreviewPending += 1
        let preview = OutputPreview(secondaryScreenID: secondaryScreenID, frames: frames)
        let epoch = currentOutputPreviewEpoch()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            defer {
                self.queue.async {
                    self.outputPreviewPending -= 1
                    if self.outputPreviewPending == 0 { self.replayOutputPreviewIfReady() }
                }
            }
            guard self.currentOutputPreviewEpoch() == epoch else { return }
            self.onOutputPreview?(preview)
        }
    }
    /// 切换输出尺寸或画质时清空旧 GOP，并用缓存输入关键帧重新起播。
    private func configureOutput(_ size: InstrumentVideoProfile.Size, quality: InstrumentVideoProfile.Quality? = nil) throws {
        let sizeChanged = configuredDimensions.width != Int32(size.width) || configuredDimensions.height != Int32(size.height)
        if let secondaryScreenFrame {
            if sizeChanged { resetVideoOnQueue(clearInput: false) }
            configuredDimensions = CMVideoDimensions(width: Int32(size.width), height: Int32(size.height))
            try transcoder.configure(size: size)
            transcoder.requestKeyframe()
            try storeLiveOutput(transcoder.processImage(secondaryScreenFrame, forceOutput: true))
            return
        }
        if sizeChanged || (quality ?? transcoder.quality) != transcoder.quality {
            let placeholder = usingPlaceholder
            resetVideoOnQueue(clearInput: false, quality: quality)
            configuredDimensions = CMVideoDimensions(width: Int32(size.width), height: Int32(size.height))
            try transcoder.configure(size: size)
            usingPlaceholder = placeholder
            if let input = lastInputKeyframe,
               let output = try transcoder.process(input, keyframe: true, forceOutput: true) {
                try storeEncoded(output.sample, keyframe: output.keyframe)
            }
            if sizeChanged { log("仪表目标尺寸已切换为 \(size.title)，旧尺寸缓存已清空；后续帧统一重新编码。") }
        } else { try transcoder.configure(size: size) }
    }
    private func resetVideoOnQueue(clearInput: Bool = true, quality: InstrumentVideoProfile.Quality? = nil) {
        resetOutputPreviewStream()
        if clearInput { lastInputKeyframe = nil }
        h264 = []; h264Bytes = 0; awaitingKeyframe = true
        dimensions = CMVideoDimensions(width: 0, height: 0); sourceFormat = nil
        startupGOP = []; startupBytes = 0; usingPlaceholder = false
        inputFormatForLog = nil; inputDiagnosticsEnabled = false; transcoder.reset(quality: quality)
    }
    /// 占位帧不受实时视频丢帧限流影响；缓存供首次协商，只向已启动接收端发送一次。
    func enqueuePlaceholder(_ sample: CMSampleBuffer) {
        queue.async { [weak self] in
            guard let self, self.secondaryScreenID == nil else { return }
            do { try self.storePlaceholder(sample) }
            catch { self.log("占位帧准备失败：\(error.localizedDescription)") }
        }
    }

    private func storePlaceholder(_ sample: CMSampleBuffer) throws {
        resetVideoOnQueue()
        lastInputKeyframe = sample
        guard let output = try transcoder.process(sample, keyframe: true, forceOutput: true) else {
            throw EasyConnWire.Failure.invalid("占位画面未产生编码输出")
        }
        usingPlaceholder = true
        try storeEncoded(output.sample, keyframe: output.keyframe)
        awaitingKeyframe = false
    }
    static func annexB(_ sample: CMSampleBuffer, keyframe: Bool) throws -> Data {
        guard let format = CMSampleBufferGetFormatDescription(sample), let block = CMSampleBufferGetDataBuffer(sample) else { throw EasyConnWire.Failure.invalid("缺少压缩样本") }
        let length = CMBlockBufferGetDataLength(block)
        guard length > 0, length < EasyConnWire.maxPayload - 65536 else { throw EasyConnWire.Failure.invalid("H.264 样本过大") }
        var bytes = Data(count: length)
        guard bytes.withUnsafeMutableBytes({ CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: $0.baseAddress!) }) == noErr else { throw EasyConnWire.Failure.invalid("样本复制失败") }
        var result = Data()
        if keyframe {
            for index in 0...1 {
                var pointer: UnsafePointer<UInt8>?; var size = 0
                guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, parameterSetIndex: index, parameterSetPointerOut: &pointer,
                    parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let pointer else { throw EasyConnWire.Failure.invalid("缺少 SPS/PPS") }
                result.append(Data([0, 0, 0, 1])); result.append(pointer, count: size)
            }
        }
        var offset = 0
        while offset < bytes.count {
            guard bytes.count - offset >= 4 else { throw EasyConnWire.Failure.invalid("AVCC 长度头截断") }
            let size = (0..<4).reduce(0) { ($0 << 8) | Int(bytes[offset + $1]) }; offset += 4
            guard size > 0, size <= bytes.count - offset else { throw EasyConnWire.Failure.invalid("AVCC NAL 长度错误") }
            result.append(Data([0, 0, 0, 1])); result.append(bytes.subdata(in: offset..<offset + size)); offset += size
        }
        // 为流式 Annex B 解析器提供当前 AU 的结束边界，不必等待下一张画面变化。
        // AUD 的 primary_pic_type=7 适用于任意图片类型；不添加、复制或重新编码画面。
        result.append(Data([0, 0, 0, 1, 0x09, 0xf0]))
        return result
    }
}
