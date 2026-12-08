import AVFoundation
import CoreText
import ImageIO
import UIKit

/// 每次绘图会话只缓存自己的资源，视频只解码图像轨道。
final class InstrumentThemeResources {
    private let package: InstrumentThemePackage
    private let images = NSCache<NSString, UIImage>()
    private var fonts: [String: CGFont] = [:]
    private var backgroundVideo: Video?

    init(package: InstrumentThemePackage) {
        self.package = package
        images.totalCostLimit = 24 * 1024 * 1024
    }

    func prepare() throws {
        for (name, bytes) in package.resources {
            switch InstrumentThemePackage.extensionOf(name) {
            case "ttf", "otf":
                guard let provider = CGDataProvider(data: bytes as CFData), let font = CGFont(provider) else {
                    throw InstrumentThemePackage.Failure.resource
                }
                fonts[name] = font
            case "mp4", "mov":
                backgroundVideo = try Video(bytes: bytes, ext: InstrumentThemePackage.extensionOf(name), manifest: package.manifest)
            default:
                guard image(name) != nil else { throw InstrumentThemePackage.Failure.resource }
            }
        }
    }

    func image(_ name: String) -> UIImage? {
        if let cached = images.object(forKey: name as NSString) { return cached }
        guard let bytes = package.resources[name], let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = metadata[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = metadata[kCGImagePropertyPixelHeight] as? NSNumber,
              (1...8192).contains(width.intValue), (1...8192).contains(height.intValue),
              width.intValue * height.intValue <= 24_000_000,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1600
              ] as CFDictionary) else { return nil }
        let value = UIImage(cgImage: image)
        images.setObject(value, forKey: name as NSString, cost: image.bytesPerRow * image.height)
        return value
    }

    func font(_ name: String) -> CGFont? {
        return fonts[name]
    }

    func background(at time: TimeInterval) -> UIImage? {
        guard let background = package.manifest.backgroundResource else { return nil }
        if let backgroundVideo {
            return backgroundVideo.frame(at: time) ?? background.poster.flatMap { image($0) }
        }
        return image(background.asset)
    }

    private final class Video {
        private let directory: URL
        private let generator: AVAssetImageGenerator
        private let duration: TimeInterval
        private var lastFrame: UIImage?
        private var requestedFrame: Int?

        init(bytes: Data, ext: String, manifest: InstrumentThemePackage.Manifest) throws {
            let manager = FileManager.default
            let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try manager.createDirectory(at: folder, withIntermediateDirectories: false)
            do {
                let file = folder.appendingPathComponent("background").appendingPathExtension(ext)
                try bytes.write(to: file, options: .atomic)
                let asset = AVURLAsset(url: file, options: [
                    AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue
                ])
                let seconds = asset.duration.seconds
                guard seconds.isFinite, (0.04...600).contains(seconds) else { throw InstrumentThemePackage.Failure.resource }
                let generator = AVAssetImageGenerator(asset: asset)
                generator.maximumSize = CGSize(width: min(manifest.width, 1280), height: min(manifest.height, 720))
                generator.appliesPreferredTrackTransform = true
                generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 30)
                generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 30)
                let first = try generator.copyCGImage(at: .zero, actualTime: nil)
                self.directory = folder
                self.generator = generator
                self.duration = seconds
                self.lastFrame = UIImage(cgImage: first)
                self.requestedFrame = 0
            } catch {
                try? manager.removeItem(at: folder)
                throw InstrumentThemePackage.Failure.resource
            }
        }

        deinit { try? FileManager.default.removeItem(at: directory) }

        func frame(at time: TimeInterval) -> UIImage? {
            let seconds = max(0, time).truncatingRemainder(dividingBy: duration)
            let bucket = Int(seconds * 12)
            guard requestedFrame != bucket else { return lastFrame }
            requestedFrame = bucket
            if let image = try? generator.copyCGImage(at: CMTime(value: Int64(bucket), timescale: 12), actualTime: nil) {
                lastFrame = UIImage(cgImage: image)
            }
            return lastFrame
        }
    }
}
