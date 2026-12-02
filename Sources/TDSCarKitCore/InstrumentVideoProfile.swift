import Foundation

/// 仪表视频输出的默认参数；连接后由接收端有效尺寸覆盖，fps=0 为按需拉帧。
public enum InstrumentVideoProfile {
    public static let width = 800
    public static let height = 384
    public static let maximumFPS = 30
    public static let bitrate = 4_194_304
    public static let pullFrameRate = 0

    /// H.264 输出尺寸，拒绝越界和奇数宽高，不静默修改仪表请求。
    public struct Size: Equatable, RawRepresentable {
        public let width: Int
        public let height: Int
        public init?(width: Int, height: Int) {
            guard (16...2048).contains(width), (16...2048).contains(height),
                  width.isMultiple(of: 2), height.isMultiple(of: 2) else { return nil }
            self.width = width; self.height = height
        }
        public init?(rawValue: String) {
            let parts = rawValue.split(separator: "x", omittingEmptySubsequences: false)
            guard parts.count == 2, let width = Int(parts[0]), let height = Int(parts[1]) else { return nil }
            self.init(width: width, height: height)
        }
        public var rawValue: String { "\(width)x\(height)" }
        public var title: String { "\(width) × \(height)" }
        public var dimensions: (width: Int, height: Int) { (width, height) }
        public static let haojueInstrument = Size(width: InstrumentVideoProfile.width, height: InstrumentVideoProfile.height)!
    }
}

/// 同一轮会话对每个仪表尺寸最多自动重启一次，避免输出持续不匹配时循环重启。
public struct InstrumentPassthroughRestartPolicy {
    private var attemptedTargets = Set<String>()

    public init() {}

    /// 仅对尚未尝试过且确实不匹配的目标尺寸批准一次重启。
    public mutating func requestRestart(input: InstrumentVideoProfile.Size, target: InstrumentVideoProfile.Size) -> Bool {
        guard input != target else { return false }
        return attemptedTargets.insert(target.rawValue).inserted
    }

    /// 手动启动或重新连接仪表后开始新一轮适配。
    public mutating func reset() {
        attemptedTargets.removeAll()
    }
}

/// 仪表画质对照实验；默认值完整保留原来的编码路径。
public struct InstrumentVideoExperiment: Equatable {
    public enum Bitrate: String, CaseIterable {
        case standard, low, high
        public var title: String {
            switch self {
            case .standard: return "默认 · 4.2 Mbps"
            case .low: return "2 Mbps"
            case .high: return "6 Mbps（实验）"
            }
        }
        public var value: Int {
            switch self {
            case .standard: return InstrumentVideoProfile.bitrate
            case .low: return 2_000_000
            case .high: return 6_000_000
            }
        }
    }
    public enum Matrix: String, CaseIterable {
        case automatic, bt709, bt601
        public var title: String {
            switch self {
            case .automatic: return "默认（自动）"
            case .bt709: return "BT.709 矩阵"
            case .bt601: return "BT.601 矩阵"
            }
        }
    }
    public enum Range: String, CaseIterable {
        case automatic, video, full
        public var title: String {
            switch self {
            case .automatic: return "默认（自动）"
            case .video: return "视频范围（16–235）"
            case .full: return "全范围（0–255）"
            }
        }
    }
    public var bitrate: Bitrate = .standard
    public var matrix: Matrix = .automatic
    public var range: Range = .automatic
    public var dither = false
    /// 保留原始 H.264 图像数据，跳过仪表转码与画质处理；默认关闭。
    public var passthrough = false
    public static let defaults = InstrumentVideoExperiment()
    public static let preferenceKeys = ["videoExperimentBitrate", "videoExperimentMatrix", "videoExperimentRange", "videoExperimentDither", "videoExperimentPassthrough"]

    public init(bitrate: Bitrate = .standard, matrix: Matrix = .automatic, range: Range = .automatic, dither: Bool = false, passthrough: Bool = false) {
        self.bitrate = bitrate; self.matrix = matrix; self.range = range; self.dither = dither; self.passthrough = passthrough
    }
    public var explicitColor: Bool { matrix != .automatic || range != .automatic }
    public var fullRange: Bool { range == .full }
    /// 单独选择范围时使用明确的 BT.709 矩阵；只选择矩阵时采用视频范围。
    public var resolvedMatrix: Matrix { matrix == .bt601 ? .bt601 : .bt709 }
    public var summary: String {
        "码率=\(bitrate.value) 矩阵=\(matrix.rawValue) 范围=\(range.rawValue) 显式转换=\(explicitColor) 抖动=\(dither) 直通=\(passthrough)"
    }
    public static func load(from defaults: UserDefaults = .standard) -> InstrumentVideoExperiment {
        return InstrumentVideoExperiment(bitrate: Bitrate(rawValue: defaults.string(forKey: preferenceKeys[0]) ?? "") ?? .standard,
            matrix: Matrix(rawValue: defaults.string(forKey: preferenceKeys[1]) ?? "") ?? .automatic,
            range: Range(rawValue: defaults.string(forKey: preferenceKeys[2]) ?? "") ?? .automatic,
            dither: defaults.bool(forKey: preferenceKeys[3]),
            passthrough: defaults.bool(forKey: preferenceKeys[4]))
    }
    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(bitrate.rawValue, forKey: Self.preferenceKeys[0])
        defaults.set(matrix.rawValue, forKey: Self.preferenceKeys[1])
        defaults.set(range.rawValue, forKey: Self.preferenceKeys[2])
        defaults.set(dither, forKey: Self.preferenceKeys[3])
        defaults.set(passthrough, forKey: Self.preferenceKeys[4])
    }
    /// 将目标 RGB 编码值换算为 YCbCr；色度在调用方平均后再量化为 4:2:0。
    public func components(red: Double, green: Double, blue: Double) -> (y: Double, cb: Double, cr: Double) {
        let kr = resolvedMatrix == .bt601 ? 0.299 : 0.2126
        let kb = resolvedMatrix == .bt601 ? 0.114 : 0.0722
        let y = kr * red + (1 - kr - kb) * green + kb * blue
        let chromaScale = fullRange ? 1.0 : 224.0 / 255.0
        return (fullRange ? y : 16 + y * 219.0 / 255.0,
            128 + (blue - y) / (2 * (1 - kb)) * chromaScale,
            128 + (red - y) / (2 * (1 - kr)) * chromaScale)
    }
}
