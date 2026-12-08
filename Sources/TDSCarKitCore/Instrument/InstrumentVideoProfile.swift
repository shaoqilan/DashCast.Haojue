import Foundation

/// 仪表视频输出的默认参数；连接后由接收端有效尺寸覆盖，fps=0 为按需拉帧。
public enum InstrumentVideoProfile {
    public static let width = 800
    public static let height = 384
    public static let maximumFPS = FrameRate.fps30.rawValue
    public static let bitrate = Bitrate.mbps4.bitsPerSecond
    public static let pullFrameRate = 0

    public enum Clarity: Int, CaseIterable {
        case standard = 1, clear, high, extreme

        /// 只放大 CarPlay 请求尺寸，仪表输出仍使用协商的原始尺寸。
        public func inputDimensions(for size: Size) -> (width: Int, height: Int) {
            return (size.width * rawValue, size.height * rawValue)
        }
    }

    public enum FrameRate: Int, CaseIterable {
        case fps30 = 30, fps60 = 60
    }

    public enum Bitrate: Int, CaseIterable {
        case mbps2 = 2, mbps4 = 4, mbps6 = 6, mbps8 = 8

        public var bitsPerSecond: Int {
            // 默认档沿用原编码目标，其他档按十进制 Mbps 换算。
            return self == .mbps4 ? 4_194_304 : rawValue * 1_000_000
        }
    }

    public struct Quality: Equatable {
        public var clarity: Clarity
        public var frameRate: FrameRate
        public var bitrate: Bitrate

        public init(clarity: Clarity = .standard, frameRate: FrameRate = .fps30, bitrate: Bitrate = .mbps4) {
            self.clarity = clarity
            self.frameRate = frameRate
            self.bitrate = bitrate
        }
    }

    /// 清除旧版画质实验的持久化参数，保留网络、分辨率及其他设置。
    public static func removeLegacyExperimentPreferences(from defaults: UserDefaults = .standard) {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("videoExperiment") {
            defaults.removeObject(forKey: key)
        }
    }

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
