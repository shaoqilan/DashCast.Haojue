import Foundation
import Darwin
import AVFoundation
import CryptoKit

private final class AudioPreparationProbe {
    var stream: CarPlayAudio?
    var failure: Error?
}

@main
struct AudioDecodeSmoke {
    static func main() throws {
        setbuf(stdout, nil)
        guard CommandLine.arguments.count == 3 else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let fixtureDirectory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let iconDirectory = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        print("Audio smoke: validating instrument settings and CarPlay capabilities")
        try InstrumentSettingsSmoke.run(iconDirectory: iconDirectory)
        // 模拟首次系统音频初始化阻塞；端口协商和反馈必须能在初始化完成前返回。
        let probe = AudioPreparationProbe()
        let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
        let created = DispatchSemaphore(value: 0), feedback = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            do {
                let stream = try CarPlayAudio(queue: .global(), secret: SymmetricKey(data: Data(repeating: 7, count: 32)),
                    peerAddress: "127.0.0.1", connectionID: 91, format: ReceiverAudioFormat(bits: 0x400000),
                    beforePreparing: { entered.signal(); release.wait() })
                probe.stream = stream; created.signal()
                _ = stream.feedback(type: 102, ntp: 0); feedback.signal()
            } catch { probe.failure = error; entered.signal(); created.signal(); feedback.signal() }
        }
        let initializationEntered = entered.wait(timeout: .now() + 2)
        let setupReturned = created.wait(timeout: .now() + 1)
        let feedbackReturned = feedback.wait(timeout: .now() + 1)
        release.signal()
        precondition(initializationEntered == .success && setupReturned == .success && feedbackReturned == .success && probe.failure == nil,
            "audio SETUP/feedback waited for blocked audio initialization")
        precondition(probe.stream?.dataPort != 0 && probe.stream?.controlPort != 0)
        probe.stream?.stop()
        print("PASS: audio SETUP ports and feedback return while decoder/engine preparation is blocked")
        for (name, rate, bits) in [("44100", 44100, UInt64(0x400000)), ("48000", 48000, UInt64(0x800000))] {
            let decoder = try NativeAudioDecoder(format: ReceiverAudioFormat(bits: bits))
            let wire = [UInt8](try Data(contentsOf: fixtureDirectory.appendingPathComponent(name + ".aac")))
            var offset = 0, frames = 0, energy = [Double](repeating: 0, count: 2)
            while offset + 7 <= wire.count {
                guard wire[offset] == 0xff, wire[offset + 1] & 0xf6 == 0xf0 else { fatalError("Invalid ADTS fixture") }
                let length = (Int(wire[offset + 3] & 3) << 11) | (Int(wire[offset + 4]) << 3) | Int(wire[offset + 5] >> 5)
                let header = wire[offset + 1] & 1 == 1 ? 7 : 9
                guard length > header, offset + length <= wire.count else { fatalError("Truncated fixture") }
                if let pcm = try decoder.decode(Data(wire[(offset + header)..<(offset + length)])), let channels = pcm.floatChannelData {
                    for channel in 0..<2 {
                        for frame in 0..<Int(pcm.frameLength) { energy[channel] += pow(Double(channels[channel][frame]), 2) }
                    }
                    frames += Int(pcm.frameLength)
                }
                offset += length
            }
            // Independently encoded one-second sine, left 0.5 amplitude, right 0.25.
            guard frames >= rate, frames < rate + 8192 else { fatalError("Unexpected AAC sample count: \(frames)") }
            let rms = energy.map { sqrt($0 / Double(frames)) }
            guard (0.30...0.38).contains(rms[0]), (0.15...0.20).contains(rms[1]) else { fatalError("Wrong decoded channels/amplitude: \(rms)") }
            print("PASS: AAC-LC \(rate) Hz stereo decoded \(frames) frames; RMS \(rms)")
        }
        for (bits, rate) in [(UInt64(0x10000000), 16000), (UInt64(0x20000000), 24000), (UInt64(0x40000000), 48000)] {
            let encoder = try NativeOpusEncoder(rate: rate)
            let decoder = try NativeAudioDecoder(format: ReceiverAudioFormat(bits: bits))
            var total = 0, energy = 0.0, packets = 0
            for packetIndex in 0..<50 {
                var input = Data()
                for frame in 0..<(rate / 50) {
                    let t = Double(packetIndex * (rate / 50) + frame) / Double(rate)
                    let sample = UInt16(bitPattern: Int16(sin(t * 2 * .pi * 440) * 16384))
                    input.append(UInt8(truncatingIfNeeded: sample >> 8)); input.append(UInt8(truncatingIfNeeded: sample))
                }
                if let payload = try encoder.encode(input) {
                    packets += 1
                    if let decoded = try decoder.decode(payload) {
                        total += Int(decoded.frameLength)
                        for frame in 0..<Int(decoded.frameLength) { energy += pow(Double(decoded.floatChannelData![0][frame]), 2) }
                    }
                }
            }
            let rms = sqrt(energy / Double(total))
            guard packets == 50, total >= rate * 9 / 10, total <= rate,
                  (0.30...0.39).contains(rms) else { fatalError("Opus \(rate) failed: \(packets) packets, \(total) frames, RMS \(rms)") }
            print("PASS: Opus \(rate) Hz mono: \(packets) raw packets, \(total) decoded frames; RMS \(rms)")
        }
        let pcm = try NativeAudioDecoder(format: ReceiverAudioFormat(bits: 0x8000))
        let buffer = try pcm.decode(Data([0x7f,0xff,0x80,0x00]))!
        guard buffer.frameLength == 1, buffer.floatChannelData![0][0] > 0.99, buffer.floatChannelData![1][0] == -1 else { fatalError("PCM endianness/channel regression") }
        do { _ = try pcm.decode(Data([1])); fatalError("Accepted partial PCM frame") } catch {}
        print("PASS: PCM byte order, stereo channels and partial-frame rejection")
    }
}
