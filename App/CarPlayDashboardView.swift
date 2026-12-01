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
        silentKeepAliveDot.backgroundColor = .systemGreen
        silentKeepAliveDot.layer.cornerRadius = 5
        silentKeepAliveDot.isHidden = true
        silentKeepAliveDot.isAccessibilityElement = true
        silentKeepAliveDot.accessibilityLabel = "静音保活正在运行"
        let dotWidth = silentKeepAliveDot.widthAnchor.constraint(equalToConstant: 10)
        // 隐藏排列子视图时由栈将宽度折叠为零，避免固定宽度与隐藏约束冲突。
        dotWidth.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([dotWidth,
            silentKeepAliveDot.heightAnchor.constraint(equalToConstant: 10)])
        scan.setImage(UIImage(systemName: "qrcode.viewfinder", withConfiguration: UIImage.SymbolConfiguration(pointSize: 28)), for: .normal)
        scan.tintColor = UIColor(red: 0.11, green: 0.19, blue: 0.24, alpha: 1); scan.accessibilityLabel = "扫码连接仪表"
        scan.widthAnchor.constraint(equalToConstant: 48).isActive = true; scan.heightAnchor.constraint(equalToConstant: 48).isActive = true
        let header = DashCastPageHeader(title: "仪表投屏", titleAccessory: silentKeepAliveDot, trailingView: scan)
        stack.addArrangedSubview(header); stack.setCustomSpacing(28, after: header)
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

    /// 由静音播放器实际状态驱动标题后的绿色指示灯；停止或中断时隐藏。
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
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
