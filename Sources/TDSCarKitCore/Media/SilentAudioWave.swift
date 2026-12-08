import Foundation

/// 运行时生成一秒单声道 16 位 PCM 静音，不依赖音频资源文件。
public enum SilentAudioWave {
    public static func make() -> Data {
        let rate: UInt32 = 8_000
        let samples = Data(repeating: 0, count: Int(rate) * 2)
        var result = Data("RIFF".utf8)
        func append(_ value: UInt32, bytes: Int = 4) {
            result.append(contentsOf: (0..<bytes).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) })
        }
        append(36 + UInt32(samples.count))
        result.append(Data("WAVEfmt ".utf8))
        append(16); append(1, bytes: 2); append(1, bytes: 2)
        append(rate); append(rate * 2); append(2, bytes: 2); append(16, bytes: 2)
        result.append(Data("data".utf8)); append(UInt32(samples.count))
        result.append(samples)
        return result
    }
}
