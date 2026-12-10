import JavaScriptCore
import UIKit

/// 在绘图队列运行脚本，并将整批指令交给 CoreGraphics。
final class InstrumentThemeRenderer {
    let package: InstrumentThemePackage
    private let context: JSContext
    private let render: JSValue
    private let action: JSValue
    private let resources: InstrumentThemeResources
    private let themeInfo: [String: Any]
    private var lastFrameSeconds: TimeInterval?
    private var displaySpeed: Double?
    private var reportedOverlayFailure = false
    private(set) var startupAction: InstrumentThemeAction?

    init(package: InstrumentThemePackage) throws {
        guard let context = JSContext() else { throw InstrumentThemePackage.Failure.script }
        context.evaluateScript(Self.animation + "\n" + package.script + "\n" + Self.driver)
        guard context.exception == nil, let render = context.objectForKeyedSubscript("drawTheme"), !render.isUndefined,
              let action = context.objectForKeyedSubscript("runThemeAction"), !action.isUndefined else {
            throw InstrumentThemePackage.Failure.script
        }
        self.package = package
        self.context = context
        self.render = render
        self.action = action
        self.resources = InstrumentThemeResources(package: package)
        self.themeInfo = package.manifest.scriptValues
        try resources.prepare()
        guard commands(data: .sample, elapsed: 0, pageTime: 0, validating: true) != nil else {
            throw InstrumentThemePackage.Failure.script
        }
        lastFrameSeconds = nil
        displaySpeed = nil
    }

    func image(for data: InstrumentThemeData, size: InstrumentVideoProfile.Size, elapsed: TimeInterval,
               pageTime: TimeInterval, carPlayImage: UIImage? = nil) -> UIImage? {
        let commands = commands(data: data, elapsed: elapsed, pageTime: pageTime)
        guard commands != nil || resources.hasVideoBackground else { return nil }
        if commands == nil && !reportedOverlayFailure {
            RuntimeDiagnostics.shared.record("[主题引擎] 绘图脚本执行失败，继续播放主题背景视频。")
        }
        reportedOverlayFailure = commands == nil
        let output = CGSize(width: CGFloat(size.width), height: CGFloat(size.height))
        let canvas = CGSize(width: CGFloat(package.manifest.width), height: CGFloat(package.manifest.height))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let background = resources.background(at: elapsed)
        return UIGraphicsImageRenderer(size: output, format: format).image { drawing in
            let context = drawing.cgContext
            InstrumentThemeCanvas.color(package.manifest.background).setFill()
            context.fill(CGRect(origin: .zero, size: output))
            let scale = min(output.width / canvas.width, output.height / canvas.height)
            context.translateBy(x: (output.width - canvas.width * scale) / 2, y: (output.height - canvas.height * scale) / 2)
            context.scaleBy(x: scale, y: scale)
            let bounds = CGRect(origin: .zero, size: canvas)
            context.clip(to: bounds)
            let renderer = InstrumentThemeCanvas(context: context, bounds: bounds, resources: resources,
                                                 lanes: data.navigation.lanes, carPlayImage: carPlayImage)
            if let background {
                renderer.drawImage(background, in: bounds, fit: package.manifest.backgroundResource?.fit?.rawValue ?? "cover")
            }
            if let commands { renderer.draw(commands) }
        }
    }

    func thumbnail() -> UIImage? {
        if let preview = resources.image("preview.png") { return preview }
        return image(for: .sample, size: InstrumentVideoProfile.Size(width: 328, height: 158) ?? .haojueInstrument,
                     elapsed: 0.35, pageTime: 1)
    }

    func action(for data: InstrumentThemeData) throws -> InstrumentThemeAction? {
        context.exception = nil
        guard let value = action.call(withArguments: [data.scriptValues(displaySpeed: displaySpeed), themeInfo]),
              context.exception == nil, value.isString, let json = value.toString(), json.utf8.count <= 512 else {
            throw InstrumentThemePackage.Failure.script
        }
        return try JSONDecoder().decode(InstrumentThemeAction?.self, from: Data(json.utf8))
    }

    private func commands(data: InstrumentThemeData, elapsed: TimeInterval, pageTime: TimeInterval, validating: Bool = false) -> [[Any]]? {
        let delta = min(1, max(0, elapsed - (lastFrameSeconds ?? elapsed)))
        lastFrameSeconds = elapsed
        if let speed = data.gps?.speed {
            let previous = displaySpeed ?? speed
            displaySpeed = previous + (speed - previous) * (1 - exp(-8 * delta))
        } else { displaySpeed = nil }
        let frame = ["time": elapsed * 1000, "deltaTime": delta, "pageTime": pageTime * 1000]
        startupAction = nil
        context.exception = nil
        guard let output = render.call(withArguments: [data.scriptValues(displaySpeed: displaySpeed), frame, themeInfo, validating]),
              context.exception == nil, output.isString, let json = output.toString(), json.utf8.count <= 48_000,
              let output = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let commands = output["commands"] as? [[Any]] else { return nil }
        if !validating, let request = output["startupAction"] as? [String: Any],
           let bytes = try? JSONSerialization.data(withJSONObject: request) {
            startupAction = try? JSONDecoder().decode(InstrumentThemeAction.self, from: bytes)
        }
        return commands
    }

    private static let driver = """
    let themeStart;
    function actionCollector() {
        let request = null;
        function store(value) { if (request === null) request = value; }
        return {
            actions: Object.freeze({
                carPlay: (command, whenReady) => {
                    if (typeof command === "string" && command.length <= 32)
                        store({kind:"carPlay", command, whenReady:whenReady === true});
                },
                startCarPlay: () => store({kind:"startCarPlay"}),
                stopCarPlay: () => store({kind:"stopCarPlay"})
            }),
            result: () => request
        };
    }
    function setThemeValue(values, key, value) {
        if (typeof key !== "string" || !/^v_[A-Za-z0-9_]{1,24}$/.test(key)) return;
        if (!(key in values) && Object.keys(values).length === 16) return;
        values[key] = Animation.finite(value);
    }
    function startTheme(data, pageCount, actions) {
        const startup = {page: 0, values: Object.create(null)};
        if (typeof onStart === "function") {
            onStart(Object.freeze({
                set: (key, value) => setThemeValue(startup.values, key, value),
                setPage: number => { startup.page = Math.max(0, Math.min(pageCount - 1, Math.trunc(Animation.finite(number)))); }
            }), data, actions);
        }
        return startup;
    }
    function withThemeInfo(data, theme) {
        return Object.defineProperty(data, "theme", {value: theme, enumerable: true});
    }
    function freezeTheme(metadata) {
        return Object.freeze({...metadata, sources: Object.freeze({...metadata.sources}),
            backgroundResource: Object.freeze({...metadata.backgroundResource})});
    }
    function withThemePage(data, theme, page) {
        const pageCount = theme.pageCount;
        const event = {...data.event, page:(page + data.event.page) % pageCount,
            previousPage:(page + data.event.previousPage) % pageCount};
        return withThemeInfo({...data, event}, theme);
    }
    function runThemeAction(data, metadata) {
        const collector = actionCollector();
        if (typeof onAction === "function" && themeStart) {
            const state = Object.freeze({set: (key, value) => setThemeValue(themeStart.values, key, value)});
            onAction(state, withThemePage(data, freezeTheme(metadata), themeStart.page), collector.actions,
                Object.freeze({state:Object.freeze({...themeStart.values})}));
        }
        return JSON.stringify(collector.result());
    }
    function drawTheme(data, frame, metadata, validating) {
        const theme = freezeTheme(metadata);
        const pageCount = theme.pageCount;
        const input = withThemeInfo({...data}, theme);
        const collector = actionCollector();
        const startup = validating ? startTheme(input, pageCount, collector.actions) :
            (themeStart ??= startTheme(input, pageCount, collector.actions));
        const commands = [];
        const ctx = Object.create(null);
        for (const name of \(methodsJSON)) {
            ctx[name] = (...args) => commands.push([name, ...args.slice(0, 16).map(value =>
                typeof value === "string" ? value.slice(0, 512) :
                typeof value === "number" || typeof value === "boolean" ? value : null)]);
        }
        render(ctx, withThemePage(data, theme, startup.page), {...frame, state: Object.freeze({...startup.values})});
        return JSON.stringify({commands, startupAction:collector.result()});
    }
    """

    private static let methodsJSON = "[" + InstrumentThemeScript.drawingMethods.map { "\"\($0)\"" }.joined(separator: ",") + "]"

    private static let animation = """
    const Animation = (() => {
        const finite = a => Number.isFinite(Number(a)) ? Math.max(-1e9, Math.min(1e9, Number(a))) : 0;
        const unit = p => Math.max(0, Math.min(1, finite(p)));
        const lerp = (a,b,p) => finite(a) + (finite(b)-finite(a))*unit(p);
        const color = s => typeof s === "string" && /^#[a-fA-F0-9]{6}$/.test(s) ? Number.parseInt(s.slice(1),16) : 0;
        return Object.freeze({
            finite, lerp,
            blink: (t,p=1000) => finite(t) % Math.max(1, finite(p)) < Math.max(1, finite(p))/2 ? 1 : 0,
            pulse: (t,p=1000) => (1-Math.cos(2*Math.PI*finite(t)/Math.max(1, finite(p))))/2,
            smooth: (a,b,dt,rate=8) => lerp(a,b,1-Math.exp(-Math.max(0,finite(rate))*unit(dt))),
            easeInOut: p => { const x=unit(p); return x*x*(3-2*x); },
            easeOutBounce: p => {
                let x=unit(p), d=2.75, n=7.5625;
                if(x<1/d) return n*x*x;
                if(x<2/d) { x-=1.5/d; return n*x*x+.75; }
                if(x<2.5/d) { x-=2.25/d; return n*x*x+.9375; }
                x-=2.625/d; return n*x*x+.984375;
            },
            colorLerp: (a,b,p) => {
                const l=color(a),r=color(b);
                return "#"+[16,8,0].map(s=>Math.round(lerp((l>>s)&255,(r>>s)&255,p)).toString(16).padStart(2,"0")).join("");
            },
            fixed: (value,digits=0) => finite(value).toFixed(Math.round(Math.max(0,Math.min(3,finite(digits)))))
        });
    })();
    """
}
