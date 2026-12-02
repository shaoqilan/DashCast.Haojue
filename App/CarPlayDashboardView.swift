import UIKit

/// 投屏页展示本机 CarPlay 画面与仪表连接操作。
final class CarPlayDashboardView: UIView {
    let start = UIButton(type: .system), instrument = UIButton(type: .system), scan = UIButton(type: .system)
    let preview = UIView()
    let placeholder = CarPlayPlaceholderView()
    let expand = UIButton(type: .system)
    let pictureInPicture = UIButton(type: .system)
    private let silentKeepAliveDot = UIView()
    private var silentKeepAliveRunning = false
    override init(frame: CGRect) {
        super.init(frame: frame)
        overrideUserInterfaceStyle = .light
        backgroundColor = .systemGroupedBackground
        let scroll = UIScrollView(); scroll.translatesAutoresizingMaskIntoConstraints = false; scroll.alwaysBounceVertical = true; addSubview(scroll)
        let stack = UIStackView(); stack.axis = .vertical; stack.spacing = 18; stack.translatesAutoresizingMaskIntoConstraints = false; scroll.addSubview(stack)
        NSLayoutConstraint.activate([scroll.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor), scroll.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 20), stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -30),
            stack.centerXAnchor.constraint(equalTo: scroll.frameLayoutGuide.centerXAnchor), stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40)])
        silentKeepAliveDot.backgroundColor = .systemBlue
        silentKeepAliveDot.layer.cornerRadius = 5
        silentKeepAliveDot.isHidden = true
        silentKeepAliveDot.isAccessibilityElement = true
        silentKeepAliveDot.accessibilityLabel = "静音保活正在运行"
        let dotWidth = silentKeepAliveDot.widthAnchor.constraint(equalToConstant: 10)
        // 隐藏排列子视图时由栈将宽度折叠为零，避免固定宽度与隐藏约束冲突。
        dotWidth.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([dotWidth,
            silentKeepAliveDot.heightAnchor.constraint(equalToConstant: 10)])
        DashCastPageHeader.configureActionButton(scan, icon: .scan, prominent: false)
        scan.accessibilityLabel = "扫码连接仪表"
        let header = DashCastPageHeader(title: "仪表投屏", titleAccessory: silentKeepAliveDot, trailingView: scan)
        stack.addArrangedSubview(header); stack.setCustomSpacing(DashCastPageHeader.contentSpacing, after: header)
        for (button, text) in [(start, "开启CarPlay"), (instrument, "连接仪表")] {
            var style = UIButton.Configuration.filled(); style.title = text; style.cornerStyle = .capsule
            style.baseForegroundColor = UIColor(red: 0.13, green: 0.20, blue: 0.24, alpha: 1); style.baseBackgroundColor = .white.withAlphaComponent(0.87)
            style.contentInsets = .init(top: 16, leading: 6, bottom: 16, trailing: 6)
            style.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in var result = attributes; result.font = .systemFont(ofSize: 16, weight: .medium); return result }
            button.configuration = style
        }
        let actions = UIStackView(arrangedSubviews: [instrument, start]); actions.spacing = 14; actions.distribution = .fillEqually; stack.addArrangedSubview(actions)
        preview.backgroundColor = UIColor.white.withAlphaComponent(0.55); preview.layer.cornerRadius = 24; preview.clipsToBounds = true
        preview.heightAnchor.constraint(equalTo: preview.widthAnchor, multiplier: 9.0 / 16).isActive = true; stack.addArrangedSubview(preview)
        placeholder.translatesAutoresizingMaskIntoConstraints = false; preview.addSubview(placeholder)
        NSLayoutConstraint.activate([placeholder.leadingAnchor.constraint(equalTo: preview.leadingAnchor),
            placeholder.trailingAnchor.constraint(equalTo: preview.trailingAnchor),
            placeholder.topAnchor.constraint(equalTo: preview.topAnchor), placeholder.bottomAnchor.constraint(equalTo: preview.bottomAnchor)])
        expand.setImage(UIImage(systemName: "arrow.up.left.and.arrow.down.right"), for: .normal); expand.accessibilityLabel = "横屏全屏显示 CarPlay"
        expand.tintColor = .white; expand.backgroundColor = UIColor.black.withAlphaComponent(0.35); expand.layer.cornerRadius = 14
        expand.translatesAutoresizingMaskIntoConstraints = false; expand.isHidden = true; preview.addSubview(expand)
        NSLayoutConstraint.activate([expand.topAnchor.constraint(equalTo: preview.topAnchor, constant: 8), expand.trailingAnchor.constraint(equalTo: preview.trailingAnchor, constant: -8),
            expand.widthAnchor.constraint(equalToConstant: 44), expand.heightAnchor.constraint(equalToConstant: 44)])
        pictureInPicture.setImage(UIImage(systemName: "pip.enter"), for: .normal)
        pictureInPicture.accessibilityLabel = "开启画中画"
        pictureInPicture.tintColor = .white; pictureInPicture.backgroundColor = UIColor.black.withAlphaComponent(0.35)
        pictureInPicture.layer.cornerRadius = 14; pictureInPicture.translatesAutoresizingMaskIntoConstraints = false
        pictureInPicture.isHidden = true; preview.addSubview(pictureInPicture)
        NSLayoutConstraint.activate([pictureInPicture.bottomAnchor.constraint(equalTo: preview.bottomAnchor, constant: -8),
            pictureInPicture.trailingAnchor.constraint(equalTo: expand.trailingAnchor),
            pictureInPicture.widthAnchor.constraint(equalToConstant: 44), pictureInPicture.heightAnchor.constraint(equalToConstant: 44)])

    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 由静音播放器实际状态驱动标题后的蓝色指示灯；停止或中断时隐藏。
    func setSilentKeepAliveRunning(_ running: Bool) {
        silentKeepAliveRunning = running
        silentKeepAliveDot.isHidden = !running
        updateSilentKeepAliveAnimation()
    }

    /// 视图重新进入窗口时恢复闪烁，离开窗口时释放动画。
    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateSilentKeepAliveAnimation()
    }

    /// 使用透明度往返动画模拟录音指示灯；减少动态效果开启时保持常亮。
    private func updateSilentKeepAliveAnimation() {
        let key = "silentKeepAlivePulse"
        guard silentKeepAliveRunning, window != nil, !UIAccessibility.isReduceMotionEnabled else {
            silentKeepAliveDot.layer.removeAnimation(forKey: key)
            return
        }
        guard silentKeepAliveDot.layer.animation(forKey: key) == nil else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1; pulse.toValue = 0.2
        pulse.duration = 0.65; pulse.autoreverses = true; pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        silentKeepAliveDot.layer.add(pulse, forKey: key)
    }
}

/// 各页面沿用投屏首页的标题样式；标题内容、右侧操作及正文仍由各页面提供。
final class DashCastPageHeader: UIStackView {
    /// 标题区域下沿到首项正文内容的统一留白。
    static let contentSpacing: CGFloat = 28

    /// 标题按钮仅提供扫码和保存两种图标，避免将保存误用为下载图标。
    enum ActionIcon { case scan, save }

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
        }
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 22, weight: .medium)
        configuration.baseForegroundColor = prominent ? .white : .label
        configuration.cornerStyle = .capsule
        configuration.contentInsets = .zero
        return configuration
    }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
