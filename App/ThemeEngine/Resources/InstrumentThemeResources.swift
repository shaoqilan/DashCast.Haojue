import AVFoundation
import CoreText
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// 每次绘图会话只缓存自己的资源，视频只解码图像轨道。
final class InstrumentThemeResources {
    static let localVideoSizeLimit = 100 * 1024 * 1024
    static let localImageSizeLimit = 10 * 1024 * 1024

    private let package: InstrumentThemePackage
    private let images = NSCache<NSString, UIImage>()
    private var fonts: [String: CGFont] = [:]
    private var backgroundVideo: Video?
    private var localImage: UIImage?
    var hasVideoBackground: Bool { backgroundVideo != nil }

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
        guard let bytes = package.resources[name], let value = Self.decodeImage(bytes) else { return nil }
        if let pixels = value.cgImage { images.setObject(value, forKey: name as NSString, cost: pixels.bytesPerRow * pixels.height) }
        return value
    }

    private static func decodeImage(_ bytes: Data, expectedType: UTType? = nil) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
        if let expectedType {
            guard let type = CGImageSourceGetType(source), UTType(type as String)?.conforms(to: expectedType) == true else { return nil }
        }
        guard let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = metadata[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = metadata[kCGImagePropertyPixelHeight] as? NSNumber,
              (1...8192).contains(width.intValue), (1...8192).contains(height.intValue),
              width.intValue * height.intValue <= 24_000_000,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1600
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    private enum LocalBackground {
        case image(UIImage)
        case video(Video)
    }

    private static func decodeLocal(_ bytes: Data, ext: String, manifest: InstrumentThemePackage.Manifest) throws -> LocalBackground {
        guard manifest.backgroundOverride?.allows(ext) == true else { throw InstrumentThemePackage.Failure.resource }
        if ["mp4", "mov"].contains(ext) {
            guard bytes.count <= localVideoSizeLimit else { throw InstrumentThemePackage.Failure.resource }
            return .video(try Video(bytes: bytes, ext: ext, manifest: manifest))
        }
        guard bytes.count <= localImageSizeLimit, let type = UTType(filenameExtension: ext),
              let image = decodeImage(bytes, expectedType: type) else { throw InstrumentThemePackage.Failure.resource }
        return .image(image)
    }

    static func validateLocal(_ bytes: Data, ext: String, manifest: InstrumentThemePackage.Manifest) throws {
        _ = try decodeLocal(bytes, ext: ext, manifest: manifest)
    }

    func applyLocal(_ file: URL) {
        guard let bytes = try? InstrumentThemeStore.readBackground(file),
              let local = try? Self.decodeLocal(bytes, ext: file.pathExtension, manifest: package.manifest) else { return }
        switch local {
        case .image(let image):
            localImage = image
            backgroundVideo = nil
        case .video(let video): backgroundVideo = video
        }
    }

    func font(_ name: String) -> CGFont? {
        return fonts[name]
    }

    func background(at time: TimeInterval) -> UIImage? {
        if let localImage { return localImage }
        let background = package.manifest.backgroundResource
        if let backgroundVideo {
            return backgroundVideo.frame(at: time) ?? background?.poster.flatMap { image($0) }
        }
        return background.flatMap { image($0.asset) }
    }

    private final class Video {
        private struct Request {
            let id = UUID()
            let bucket: Int
            let started: TimeInterval
        }

        private let directory: URL
        private let asset: AVURLAsset
        private let maximumSize: CGSize
        private let start: CMTime
        private let duration: TimeInterval
        // 取帧由绘图队列提交，回调可以从系统队列更新缓存。
        private var generator: AVAssetImageGenerator
        private let lock = NSLock()
        private var lastFrame: CGImage
        private var lastBucket = 0
        private var pending: Request?
        private var retryAfter: TimeInterval = 0
        private var needsNewGenerator = false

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
                // 循环范围以视频轨为准，避免尾部较长的音轨造成背景停在最后一帧。
                guard let range = asset.tracks(withMediaType: .video).first?.timeRange,
                      range.start.isNumeric, (0.04...600).contains(range.duration.seconds) else {
                    throw InstrumentThemePackage.Failure.resource
                }
                let maximumSize = CGSize(width: min(manifest.width, 1280), height: min(manifest.height, 720))
                let generator = Self.makeGenerator(asset: asset, maximumSize: maximumSize)
                let first = try generator.copyCGImage(at: range.start, actualTime: nil)
                self.directory = folder
                self.asset = asset
                self.maximumSize = maximumSize
                self.start = range.start
                self.generator = generator
                self.duration = range.duration.seconds
                self.lastFrame = first
            } catch {
                try? manager.removeItem(at: folder)
                throw InstrumentThemePackage.Failure.resource
            }
        }

        deinit {
            generator.cancelAllCGImageGeneration()
            try? FileManager.default.removeItem(at: directory)
        }

        func frame(at time: TimeInterval) -> UIImage? {
            let bucket = Int(max(0, time) * 12)
            let now = ProcessInfo.processInfo.systemUptime
            lock.lock()
            if let pending, now - pending.started >= 1.5 {
                self.pending = nil
                needsNewGenerator = true
            }
            let pixels = lastFrame
            guard pending == nil, bucket != lastBucket, now >= retryAfter else {
                lock.unlock()
                return UIImage(cgImage: pixels)
            }
            let request = Request(bucket: bucket, started: now)
            pending = request
            let mustRestart = needsNewGenerator
            needsNewGenerator = false
            lock.unlock()

            if mustRestart {
                generator.cancelAllCGImageGeneration()
                generator = Self.makeGenerator(asset: asset, maximumSize: maximumSize)
            }
            let seconds = (Double(bucket) / 12).truncatingRemainder(dividingBy: duration)
            let time = CMTimeAdd(start, CMTime(seconds: seconds, preferredTimescale: 600))
            generator.generateCGImageAsynchronously(for: time) { [weak self] image, _, _ in
                self?.complete(request, image: image)
            }
            return UIImage(cgImage: pixels)
        }

        private func complete(_ request: Request, image: CGImage?) {
            lock.lock()
            defer { lock.unlock() }
            guard pending?.id == request.id else { return }
            pending = nil
            if let image {
                lastFrame = image
                lastBucket = request.bucket
                retryAfter = 0
            } else {
                retryAfter = ProcessInfo.processInfo.systemUptime + 0.25
                needsNewGenerator = true
            }
        }

        private static func makeGenerator(asset: AVURLAsset, maximumSize: CGSize) -> AVAssetImageGenerator {
            let generator = AVAssetImageGenerator(asset: asset)
            generator.maximumSize = maximumSize
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 30)
            generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 30)
            return generator
        }
    }
}
