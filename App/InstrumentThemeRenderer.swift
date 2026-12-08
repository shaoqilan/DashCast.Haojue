import JavaScriptCore
import UIKit

/// JavaScriptCore 产生图层绑定值，原生绘图将主题和导航状态合成为一帧。
final class InstrumentThemeRenderer {
    let package: InstrumentThemePackage
    private let context: JSContext
    private let render: JSValue

    init(package: InstrumentThemePackage) throws {
        guard let context = JSContext() else { throw InstrumentThemePackage.Failure.script }
        context.evaluateScript(package.script)
        guard context.exception == nil, let render = context.objectForKeyedSubscript("render"), !render.isUndefined else {
            throw InstrumentThemePackage.Failure.script
        }
        self.package = package
        self.context = context
        self.render = render
        guard values(for: .sample) != nil else { throw InstrumentThemePackage.Failure.script }
    }

    func image(for content: RouteGuidanceDashboard.Content, size: InstrumentVideoProfile.Size) -> UIImage? {
        guard let values = values(for: content) else { return nil }
        let manifest = package.manifest
        let size = CGSize(width: CGFloat(size.width), height: CGFloat(size.height))
        let canvas = CGSize(width: CGFloat(manifest.width), height: CGFloat(manifest.height))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { drawing in
            let context = drawing.cgContext
            context.setFillColor(Self.color(manifest.background).cgColor)
            context.fill(CGRect(origin: .zero, size: size))
            let scale = min(size.width / canvas.width, size.height / canvas.height)
            context.translateBy(x: (size.width - canvas.width * scale) / 2, y: (size.height - canvas.height * scale) / 2)
            context.scaleBy(x: scale, y: scale)
            for layer in manifest.layers where layer.when == nil || layer.when == content.phase {
                let value = layer.binding.flatMap { values[$0] } ?? layer.value ?? ""
                Self.draw(layer, value: value, lanes: content.lanes, context: context)
            }
        }
    }

    private func values(for content: RouteGuidanceDashboard.Content) -> [String: String]? {
        let data: [String: String] = [
            "phase": content.phase.rawValue,
            "title": content.title, "headline": content.nextDistance ?? "", "instruction": content.instruction ?? "",
            "road": content.road ?? "", "symbol": content.symbol ?? "", "remainingDistance": content.remainingDistance ?? "",
            "remainingTime": content.remainingTime ?? "", "arrivalTime": content.arrivalTime ?? "",
        ]
        context.exception = nil
        guard let result = render.call(withArguments: [data]), context.exception == nil, result.isObject else { return nil }
        var bindings: [String: String] = [:]
        for name in package.bindings {
            guard let value = result.objectForKeyedSubscript(name), value.isString, let text = value.toString() else { return nil }
            bindings[name] = String(text.prefix(160))
        }
        return bindings
    }

    private static func color(_ value: String) -> UIColor {
        let number = InstrumentThemePackage.colorValue(value) ?? 0
        return UIColor(red: CGFloat((number >> 16) & 255) / 255, green: CGFloat((number >> 8) & 255) / 255,
                       blue: CGFloat(number & 255) / 255, alpha: 1)
    }

    private static func draw(_ layer: InstrumentThemePackage.Layer, value: String,
                             lanes: [RouteGuidanceDashboard.Content.Lane], context: CGContext) {
        let rect = CGRect(x: CGFloat(layer.x), y: CGFloat(layer.y), width: CGFloat(layer.width), height: CGFloat(layer.height))
        let color = Self.color(layer.color)
        switch layer.kind {
        case .rectangle:
            color.setFill()
            UIBezierPath(roundedRect: rect, cornerRadius: min(CGFloat(layer.radius ?? 0), min(rect.width, rect.height) / 2)).fill()
        case .text:
            let alignment: NSTextAlignment = layer.align == .center ? .center : layer.align == .right ? .right : .left
            let font = UIFont.monospacedDigitSystemFont(ofSize: CGFloat(layer.fontSize ?? 32), weight: layer.bold == true ? .bold : .regular)
            RouteGuidanceDashboard.drawText(value, in: rect, font: font, color: color, alignment: alignment)
        case .symbol:
            guard !value.isEmpty else { return }
            RouteGuidanceDashboard.drawSymbol(value, at: CGPoint(x: rect.midX, y: rect.midY), size: min(rect.width, rect.height), color: color)
        case .lanes:
            RouteGuidanceDashboard.drawLanes(lanes, in: rect, accent: color, context: context)
        }
    }
}
