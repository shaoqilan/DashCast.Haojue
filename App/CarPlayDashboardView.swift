import UIKit

/// 投屏页将设备连接放在标题区域，将播放和全屏操作放在预览下方。
final class CarPlayDashboardView: UIView {
    let start = UIButton(type: .system), instrument = UIButton(type: .system), scan = UIButton(type: .system)
    let preview = UIView()
    let placeholder = CarPlayPlaceholderView()
    let expand = UIButton(type: .system)
    let pictureInPicture = UIButton(type: .system)
    var onShortcut: ((CarPlayShortcut) -> Void)?
    private var shortcutButtons: [UIButton] = []
    private var shortcutLabels: [UILabel] = []
    private let startStatusLabel = UILabel()
    private let startStatusIcon = UIImageView()
    private var startShowsStop = false
    private var instrumentConnected: Bool?
    private let instrumentStatusLabel = UILabel()
    private let instrumentStatusIcon = UIImageView()
    private let keepAliveIndicator = KeepAliveIndicatorView()
    private var previewHeightConstraint: NSLayoutConstraint?

    override init(frame: CGRect) {
        super.init(frame: frame)
        overrideUserInterfaceStyle = .light
        backgroundColor = .systemGroupedBackground
        let scroll = CarPlayDashboardScrollView()
        scroll.directInteractionView = preview
        scroll.translatesAutoresizingMaskIntoConstraints = false
        // 预览触摸立即送入 CarPlay；预览外保留页面原有的弹性滚动。
        scroll.delaysContentTouches = false
        scroll.alwaysBounceVertical = true
        addSubview(scroll)
        let stack = UIStackView()
        stack.axis = .vertical; stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -30),
            stack.centerXAnchor.constraint(equalTo: scroll.frameLayoutGuide.centerXAnchor),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40)
        ])
        DashCastPageHeader.configureActionButton(scan, icon: .scan, prominent: false)
        scan.accessibilityLabel = "扫码连接仪表"
        configureCapsule(instrument)
        configureInstrumentStatusContent()
        instrument.setContentCompressionResistancePriority(.required, for: .horizontal)
        let connections = UIStackView(arrangedSubviews: [instrument, scan])
        connections.alignment = .center; connections.spacing = 10
        let header = DashCastPageHeader(title: "投屏", titleAccessory: keepAliveIndicator,
            trailingView: connections)
        stack.addArrangedSubview(header)
        stack.setCustomSpacing(DashCastPageHeader.contentSpacing, after: header)

        preview.backgroundColor = UIColor.white.withAlphaComponent(0.55)
        preview.layer.cornerRadius = 24; preview.clipsToBounds = true
        setPreviewVideoSize(nil)
        stack.addArrangedSubview(preview)
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        preview.addSubview(placeholder)
        NSLayoutConstraint.activate([
            placeholder.leadingAnchor.constraint(equalTo: preview.leadingAnchor),
            placeholder.trailingAnchor.constraint(equalTo: preview.trailingAnchor),
            placeholder.topAnchor.constraint(equalTo: preview.topAnchor),
            placeholder.bottomAnchor.constraint(equalTo: preview.bottomAnchor)
        ])
        configureCapsule(start)
        configureStartStatusContent()
        DashCastPageHeader.configureActionButton(expand, icon: .expand, prominent: false)
        expand.accessibilityLabel = "横屏全屏显示 CarPlay"
        expand.isEnabled = false
        let actions = UIStackView(arrangedSubviews: [start, expand])
        actions.alignment = .center; actions.spacing = 12
        stack.addArrangedSubview(actions)
        let shortcutHeading = UILabel()
        shortcutHeading.text = "快捷操作"
        shortcutHeading.font = .systemFont(ofSize: 17, weight: .medium)
        shortcutHeading.textColor = .label
        shortcutHeading.accessibilityTraits.insert(.header)
        stack.setCustomSpacing(20, after: actions)
        stack.addArrangedSubview(shortcutHeading)
        stack.setCustomSpacing(12, after: shortcutHeading)
        stack.addArrangedSubview(makeShortcutPanel())

        // 保留画中画实现，入口继续隐藏；全屏按钮不再叠在预览上。
        pictureInPicture.setImage(UIImage(systemName: "pip.enter"), for: .normal)
        pictureInPicture.accessibilityLabel = "开启画中画"
        pictureInPicture.tintColor = .white
        pictureInPicture.backgroundColor = UIColor.black.withAlphaComponent(0.35)
        pictureInPicture.layer.cornerRadius = 14
        pictureInPicture.translatesAutoresizingMaskIntoConstraints = false
        pictureInPicture.isHidden = true
        preview.addSubview(pictureInPicture)
        NSLayoutConstraint.activate([
            pictureInPicture.bottomAnchor.constraint(equalTo: preview.bottomAnchor, constant: -8),
            pictureInPicture.trailingAnchor.constraint(equalTo: preview.trailingAnchor, constant: -8),
            pictureInPicture.widthAnchor.constraint(equalToConstant: 44),
            pictureInPicture.heightAnchor.constraint(equalToConstant: 44)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 按画面的显示比例调整预览高度，等待画面时使用 16:9 占位。
    func setPreviewVideoSize(_ size: CGSize?) {
        let heightToWidth: CGFloat
        if let size, size.width > 0, size.height > 0 {
            heightToWidth = size.height / size.width
        } else {
            heightToWidth = 9.0 / 16
        }
        guard heightToWidth.isFinite, heightToWidth > 0,
              previewHeightConstraint?.multiplier != heightToWidth else { return }
        previewHeightConstraint?.isActive = false
        let constraint = preview.heightAnchor.constraint(equalTo: preview.widthAnchor, multiplier: heightToWidth)
        constraint.isActive = true
        previewHeightConstraint = constraint
    }

    /// 拨号盘式三行三列布局，圆内只显示图标，名称独立排列在圆下方。
    private func makeShortcutPanel() -> UIView {
        let rows = UIStackView()
        rows.axis = .vertical
        rows.spacing = 20
        for rowIndex in 0..<3 {
            let row = UIStackView()
            row.distribution = .fillEqually
            row.alignment = .top
            row.spacing = 8
            for shortcut in CarPlayShortcut.allCases.dropFirst(rowIndex * 3).prefix(3) {
                let button = UIButton(type: .system)
                // 固定宽高，避免系统根据文字或列宽将圆形玻璃按钮拉伸。
                var style: UIButton.Configuration
                if #available(iOS 26.0, macCatalyst 26.0, *) {
                    style = .glass()
                } else {
                    style = .filled()
                    style.baseBackgroundColor = .white.withAlphaComponent(0.87)
                }
                style.cornerStyle = .capsule
                style.image = UIImage(systemName: shortcut.symbolName)
                style.baseForegroundColor = .tertiaryLabel
                style.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 20, weight: .regular)
                style.contentInsets = .zero
                button.configuration = style
                button.accessibilityLabel = shortcut.title
                button.isEnabled = false
                button.addAction(UIAction { [weak self, weak button] _ in
                    guard let button, button.isEnabled else { return }
                    self?.onShortcut?(shortcut)
                }, for: .touchUpInside)
                NSLayoutConstraint.activate([
                    button.widthAnchor.constraint(equalToConstant: 48),
                    button.heightAnchor.constraint(equalToConstant: 48)
                ])
                let label = UILabel()
                label.text = shortcut.title
                label.font = .systemFont(ofSize: 12, weight: .regular)
                label.textColor = .tertiaryLabel
                label.textAlignment = .center
                label.numberOfLines = 1
                label.adjustsFontSizeToFitWidth = true
                label.minimumScaleFactor = 0.85
                label.isAccessibilityElement = false
                label.heightAnchor.constraint(equalToConstant: 16).isActive = true
                let cell = UIStackView(arrangedSubviews: [button, label])
                cell.axis = .vertical
                cell.alignment = .center
                cell.spacing = 6
                row.addArrangedSubview(cell)
                // 文字限制在所属列内，较窄屏幕仅缩小文字，不拉伸圆形按钮。
                label.widthAnchor.constraint(equalTo: cell.widthAnchor).isActive = true
                shortcutButtons.append(button)
                shortcutLabels.append(label)
            }
            rows.addArrangedSubview(row)
        }
        return rows
    }

    /// 启动但通道未就绪时也禁用，同时将圆内图标和圆下名称置灰。
    func setShortcutsEnabled(_ enabled: Bool) {
        for (button, label) in zip(shortcutButtons, shortcutLabels) {
            button.isEnabled = enabled
            button.configuration?.baseForegroundColor = enabled ? .label : .tertiaryLabel
            label.textColor = enabled ? .label : .tertiaryLabel
        }
    }

    /// 生成中性玻璃胶囊，旧系统使用同色背景回退。
    private func configureCapsule(_ button: UIButton) {
        var style: UIButton.Configuration
        if #available(iOS 26.0, macCatalyst 26.0, *) {
            style = .glass()
        } else {
            style = .filled()
            style.baseBackgroundColor = .white.withAlphaComponent(0.87)
            style.background.strokeColor = UIColor.separator.withAlphaComponent(0.2)
            style.background.strokeWidth = 0.5
        }
        style.cornerStyle = .capsule; style.baseForegroundColor = .label
        style.contentInsets = .init(top: 0, leading: 12, bottom: 0, trailing: 12)
        button.configuration = style
        button.heightAnchor.constraint(equalToConstant: 48).isActive = true
    }

    /// 将标题和图标固定在玻璃按钮中心，由内容视图承担状态更新。
    private func configureStartStatusContent() {
        let content = installCapsuleContent(on: start, icon: startStatusIcon, label: startStatusLabel)
        startStatusLabel.lineBreakMode = .byTruncatingTail
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(greaterThanOrEqualTo: start.leadingAnchor, constant: 12),
            content.trailingAnchor.constraint(lessThanOrEqualTo: start.trailingAnchor, constant: -12),
            startStatusIcon.widthAnchor.constraint(equalToConstant: 16)
        ])
        setCarPlayButton(title: "开启 CarPlay", running: false, enabled: true)
    }

    /// 原位更新状态，避免系统玻璃按钮对标题和图标分别执行过渡动画。
    func setCarPlayButton(title: String, running: Bool, enabled: Bool) {
        guard startStatusLabel.text != title || startShowsStop != running || start.isEnabled != enabled else { return }
        UIView.performWithoutAnimation {
            let color: UIColor = enabled ? .label : .tertiaryLabel
            startShowsStop = running
            start.isEnabled = enabled
            start.accessibilityLabel = title
            startStatusLabel.text = title
            startStatusLabel.textColor = color
            startStatusIcon.tintColor = color
            let symbol = UIImage.SymbolConfiguration(pointSize: 13, weight: .medium)
            startStatusIcon.image = UIImage(systemName: running ? "stop" : "play", withConfiguration: symbol)
            start.layoutIfNeeded()
        }
    }

    /// 固定胶囊宽度，图标与当前文字以自然宽度组合后居中。
    private func configureInstrumentStatusContent() {
        let font = UIFont.systemFont(ofSize: 13, weight: .medium)
        let titles = ["连接仪表", "已连接仪表", "等待 Wi-Fi · 取消", "发现仪表 · 取消", "连接中 · 取消"]
        let maximumTitleWidth = ceil(titles.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0)
        _ = installCapsuleContent(on: instrument, icon: instrumentStatusIcon, label: instrumentStatusLabel)
        instrumentStatusLabel.text = "连接仪表"
        instrument.widthAnchor.constraint(equalToConstant: maximumTitleWidth + 32 + 6 + 24).isActive = true
        setInstrumentConnected(false)
    }

    private func installCapsuleContent(on button: UIButton, icon: UIImageView, label: UILabel) -> UIStackView {
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textAlignment = .center
        label.numberOfLines = 1
        label.isAccessibilityElement = false
        icon.contentMode = .scaleAspectFit
        let content = UIStackView(arrangedSubviews: [icon, label])
        content.alignment = .center
        content.spacing = 6
        content.isUserInteractionEnabled = false
        content.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(content)
        NSLayoutConstraint.activate([
            content.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            content.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            icon.heightAnchor.constraint(equalToConstant: 18)
        ])
        return content
    }

    /// 只在状态文字变化时直接更新标签，不触发 UIButton.Configuration 的标题过渡。
    func setInstrumentStatusTitle(_ title: String, color: UIColor) {
        guard instrumentStatusLabel.text != title || instrumentStatusLabel.textColor != color else { return }
        UIView.performWithoutAnimation {
            instrumentStatusLabel.layer.removeAllAnimations()
            instrumentStatusLabel.text = title
            instrumentStatusLabel.textColor = color
            instrument.layoutIfNeeded()
        }
    }

    /// 仅在已连接时为链接图标旁的蓝点留出空间。
    func setInstrumentConnected(_ connected: Bool) {
        guard instrumentConnected != connected else { return }
        instrumentConnected = connected
        let iconWidth: CGFloat = connected ? 32 : 18
        let image = UIGraphicsImageRenderer(size: CGSize(width: iconWidth, height: 18)).image { context in
            UIImage(systemName: "link")?.withTintColor(.label, renderingMode: .alwaysOriginal)
                .draw(in: CGRect(x: 0, y: 1, width: 18, height: 16))
            if connected {
                context.cgContext.setFillColor(UIColor.systemBlue.cgColor)
                context.cgContext.fillEllipse(in: CGRect(x: 24, y: 5, width: 8, height: 8))
            }
        }
        UIView.performWithoutAnimation {
            instrumentStatusIcon.image = image.withRenderingMode(.alwaysOriginal)
            instrument.layoutIfNeeded()
        }
    }

    /// 有保活服务实际运行时，在标题旁显示统一图标。
    func setKeepAliveRunning(_ running: Bool) {
        keepAliveIndicator.setRunning(running)
    }
}

/// 从预览内开始的拖动归 CarPlay 所有，其他区域仍保留正常页面滚动。
private final class CarPlayDashboardScrollView: UIScrollView {
    weak var directInteractionView: UIView?

    /// 按拖动起点划分归属，即使手指移出预览边界也不改为滚动页面。
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === panGestureRecognizer, let directInteractionView {
            let location = panGestureRecognizer.location(in: self)
            let translation = panGestureRecognizer.translation(in: self)
            let origin = CGPoint(x: location.x - translation.x, y: location.y - translation.y)
            let previewOrigin = directInteractionView.convert(origin, from: self)
            if directInteractionView.bounds.contains(previewOrigin) {
                return false
            }
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    /// 不取消已交给预览及其子视图的触摸，确保拖动和抬起事件完整转发。
    override func touchesShouldCancel(in view: UIView) -> Bool {
        if let directInteractionView,
            view === directInteractionView || view.isDescendant(of: directInteractionView) {
            return false
        }
        return super.touchesShouldCancel(in: view)
    }
}

/// 标题旁的蓝色双环，保活运行时外圈向外扩散。
private final class KeepAliveIndicatorView: UIView {
    private let innerRing = CAShapeLayer()
    private let outerRing = CAShapeLayer()
    private var running = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        alpha = 0
        isAccessibilityElement = false
        accessibilityLabel = "后台保活正在运行"
        let width = widthAnchor.constraint(equalToConstant: 16)
        width.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([width, heightAnchor.constraint(equalToConstant: 16)])
        innerRing.lineWidth = 1.6
        outerRing.lineWidth = 1.1
        outerRing.opacity = 0.55
        for ring in [outerRing, innerRing] {
            ring.strokeColor = UIColor.systemBlue.cgColor
            ring.fillColor = nil
            layer.addSublayer(ring)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(updateAnimation),
            name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { NotificationCenter.default.removeObserver(self) }

    override func layoutSubviews() {
        super.layoutSubviews()
        let diameter = min(bounds.width, bounds.height)
        let circle = CGRect(x: (bounds.width - diameter) / 2, y: (bounds.height - diameter) / 2,
                            width: diameter, height: diameter)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        innerRing.frame = bounds
        outerRing.frame = bounds
        innerRing.path = UIBezierPath(ovalIn: circle.insetBy(dx: diameter * 0.23, dy: diameter * 0.23)).cgPath
        outerRing.path = UIBezierPath(ovalIn: circle.insetBy(dx: diameter * 0.09, dy: diameter * 0.09)).cgPath
        CATransaction.commit()
    }

    /// 隐藏图标时保留占位，避免改变标题宽度。
    func setRunning(_ value: Bool) {
        guard running != value else { return }
        running = value
        alpha = value ? 1 : 0
        isAccessibilityElement = value
        updateAnimation()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateAnimation()
    }

    /// 离开窗口或开启减少动态效果时清除脉动动画。
    @objc private func updateAnimation() {
        let key = "keepAlivePulse"
        guard running, window != nil, !UIAccessibility.isReduceMotionEnabled else {
            outerRing.removeAnimation(forKey: key)
            return
        }
        guard outerRing.animation(forKey: key) == nil else { return }
        let duration: CFTimeInterval = 1.4
        let expand = CABasicAnimation(keyPath: "transform.scale")
        expand.fromValue = 0.84
        expand.toValue = 1.13
        expand.duration = duration
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.8
        fade.toValue = 0
        fade.duration = duration
        let pulse = CAAnimationGroup()
        pulse.animations = [expand, fade]
        pulse.duration = duration
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeOut)
        outerRing.add(pulse, forKey: key)
    }
}

/// 各页面沿用投屏首页的标题样式；标题内容、右侧操作及正文仍由各页面提供。
final class DashCastPageHeader: UIStackView {
    /// 标题区域下沿到首项正文内容的统一留白。
    static let contentSpacing: CGFloat = 28

    /// 统一圆形操作按钮的扫码、保存和全屏图标。
    enum ActionIcon { case scan, save, expand }

    /// 四个圆角轮廓表示展开全屏，模板着色随按钮启用状态变化。
    private static let fullscreenImage: UIImage = {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 22, height: 22))
        return renderer.image { context in
            let canvas = context.cgContext
            canvas.setStrokeColor(UIColor.black.cgColor)
            canvas.setLineWidth(2.2)
            canvas.setLineCap(.round)
            canvas.setLineJoin(.round)
            for horizontal in [false, true] {
                for vertical in [false, true] {
                    canvas.saveGState()
                    canvas.translateBy(x: horizontal ? 22 : 0, y: vertical ? 22 : 0)
                    canvas.scaleBy(x: horizontal ? -1 : 1, y: vertical ? -1 : 1)
                    canvas.move(to: CGPoint(x: 2, y: 8))
                    canvas.addLine(to: CGPoint(x: 2, y: 4))
                    canvas.addQuadCurve(to: CGPoint(x: 4, y: 2), control: CGPoint(x: 2, y: 2))
                    canvas.addLine(to: CGPoint(x: 8, y: 2))
                    canvas.strokePath()
                    canvas.restoreGState()
                }
            }
        }.withRenderingMode(.alwaysTemplate)
    }()

    /// 使用模板图像绘制软盘轮廓，沿用按钮的蓝色或禁用灰色。
    private static let floppyDiskImage: UIImage = {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 22, height: 22))
        return renderer.image { context in
            let canvas = context.cgContext
            canvas.setStrokeColor(UIColor.black.cgColor)
            canvas.setLineWidth(1.7)
            canvas.setLineCap(.round); canvas.setLineJoin(.round)
            canvas.move(to: CGPoint(x: 4, y: 2))
            canvas.addLine(to: CGPoint(x: 15, y: 2))
            canvas.addLine(to: CGPoint(x: 20, y: 7))
            canvas.addLine(to: CGPoint(x: 20, y: 18.5))
            canvas.addQuadCurve(to: CGPoint(x: 18.5, y: 20), control: CGPoint(x: 20, y: 20))
            canvas.addLine(to: CGPoint(x: 3.5, y: 20))
            canvas.addQuadCurve(to: CGPoint(x: 2, y: 18.5), control: CGPoint(x: 2, y: 20))
            canvas.addLine(to: CGPoint(x: 2, y: 3.5))
            canvas.addQuadCurve(to: CGPoint(x: 4, y: 2), control: CGPoint(x: 2, y: 2))
            canvas.closePath(); canvas.strokePath()
            canvas.addRect(CGRect(x: 7, y: 2, width: 7, height: 5.5)); canvas.strokePath()
            canvas.move(to: CGPoint(x: 6, y: 20))
            canvas.addLine(to: CGPoint(x: 6, y: 12))
            canvas.addLine(to: CGPoint(x: 16, y: 12))
            canvas.addLine(to: CGPoint(x: 16, y: 20))
            canvas.strokePath()
        }.withRenderingMode(.alwaysTemplate)
    }()

    init(title: String, titleAccessory: UIView? = nil, trailingView: UIView? = nil) {
        super.init(frame: .zero)
        axis = .horizontal; alignment = .center; spacing = 10
        let label = UILabel()
        label.text = title; label.font = .systemFont(ofSize: 30, weight: .semibold)
        label.textColor = UIColor(red: 0.11, green: 0.19, blue: 0.24, alpha: 1)
        label.accessibilityTraits.insert(.header)
        label.setContentHuggingPriority(.required, for: .horizontal)
        let titleGroup = UIStackView(arrangedSubviews: [label])
        titleGroup.alignment = .center; titleGroup.spacing = 10
        if let titleAccessory { titleGroup.addArrangedSubview(titleAccessory) }
        titleGroup.setContentHuggingPriority(.required, for: .horizontal)
        addArrangedSubview(titleGroup); addArrangedSubview(UIView())
        if let trailingView { addArrangedSubview(trailingView) }
        heightAnchor.constraint(equalToConstant: 48).isActive = true
    }
    /// 标题操作统一使用圆形图标按钮，尺寸与阴影只在初始化时设置。
    static func configureActionButton(_ button: UIButton, icon: ActionIcon, prominent: Bool) {
        button.tintColor = prominent ? .systemBlue : .label
        button.configuration = actionButtonConfiguration(icon: icon, prominent: prominent)
        if #available(iOS 26.0, macCatalyst 26.0, *) {
            // 新系统由原生玻璃样式提供边缘与阴影。
        } else {
            button.layer.shadowColor = UIColor.black.cgColor
            button.layer.shadowOpacity = 0.06
            button.layer.shadowRadius = 6
            button.layer.shadowOffset = CGSize(width: 0, height: 2)
        }
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 48),
            button.heightAnchor.constraint(equalToConstant: 48)
        ])
    }

    /// 生成可随保存状态切换的圆形外观，不重复添加布局约束。
    static func actionButtonConfiguration(icon: ActionIcon, prominent: Bool) -> UIButton.Configuration {
        var configuration: UIButton.Configuration
        if #available(iOS 26.0, macCatalyst 26.0, *) {
            configuration = prominent ? .prominentGlass() : .glass()
        } else {
            configuration = .filled()
            configuration.baseBackgroundColor = prominent ? .systemBlue : .secondarySystemGroupedBackground
            configuration.background.strokeColor = UIColor.separator.withAlphaComponent(0.2)
            configuration.background.strokeWidth = 0.5
        }
        switch icon {
        case .scan: configuration.image = UIImage(systemName: "qrcode.viewfinder")
        case .save: configuration.image = floppyDiskImage
        case .expand: configuration.image = fullscreenImage
        }
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 22, weight: .medium)
        configuration.baseForegroundColor = prominent ? .white : .label
        configuration.cornerStyle = .capsule
        configuration.contentInsets = .zero
        return configuration
    }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
