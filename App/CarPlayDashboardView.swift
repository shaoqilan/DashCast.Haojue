import UIKit

/// 首页仅展示本机 CarPlay、仪表连接与预留入口。
final class CarPlayDashboardView: UIView {
    let start = UIButton(type: .system), instrument = UIButton(type: .system), scan = UIButton(type: .system)
    let more = DashboardTile(title: "更多应用", symbol: "square.grid.2x2", color: .systemGreen)
    let settings = DashboardTile(title: "设置", symbol: "gearshape", color: .systemPurple)
    let preview = UIView()
    let placeholder = CarPlayPlaceholderView()
    let expand = UIButton(type: .system)
    let pictureInPicture = UIButton(type: .system)
    let instrumentOutputPreview = H264Surface()
    let instrumentOutputContainer = UIView()
    let instrumentOutputExpand = UIButton(type: .system)
    private var instrumentOutputConstraints: [NSLayoutConstraint] = []
    private let instrumentOutputStatus = UILabel()
    private let gradient = CAGradientLayer()
    private let silentKeepAliveDot = UIView()
    private var silentKeepAliveRunning = false
    override init(frame: CGRect) {
        super.init(frame: frame)
        overrideUserInterfaceStyle = .light
        backgroundColor = UIColor(red: 0.81, green: 0.9, blue: 0.98, alpha: 1)
        gradient.colors = [UIColor(red: 0.78, green: 0.89, blue: 0.98, alpha: 1).cgColor,
            UIColor(red: 0.83, green: 0.92, blue: 0.99, alpha: 1).cgColor, UIColor(red: 0.92, green: 0.94, blue: 0.95, alpha: 1).cgColor]
        gradient.locations = [0, 0.65, 1]; layer.insertSublayer(gradient, at: 0)
        let scroll = UIScrollView(); scroll.translatesAutoresizingMaskIntoConstraints = false; scroll.alwaysBounceVertical = true; addSubview(scroll)
        let stack = UIStackView(); stack.axis = .vertical; stack.spacing = 18; stack.translatesAutoresizingMaskIntoConstraints = false; scroll.addSubview(stack)
        NSLayoutConstraint.activate([scroll.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor), scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 20), stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -30),
            stack.centerXAnchor.constraint(equalTo: scroll.frameLayoutGuide.centerXAnchor), stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40)])
        let title = UILabel(); title.text = "仪表投屏"; title.font = .systemFont(ofSize: 30, weight: .semibold)
        title.textColor = UIColor(red: 0.11, green: 0.19, blue: 0.24, alpha: 1)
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
        let titleGroup = UIStackView(arrangedSubviews: [title, silentKeepAliveDot])
        titleGroup.alignment = .center; titleGroup.spacing = 10
        titleGroup.setContentHuggingPriority(.required, for: .horizontal)
        title.setContentHuggingPriority(.required, for: .horizontal)
        scan.setImage(UIImage(systemName: "qrcode.viewfinder", withConfiguration: UIImage.SymbolConfiguration(pointSize: 28)), for: .normal)
        scan.tintColor = title.textColor; scan.accessibilityLabel = "扫码连接仪表"
        scan.widthAnchor.constraint(equalToConstant: 48).isActive = true; scan.heightAnchor.constraint(equalToConstant: 48).isActive = true
        let header = UIStackView(arrangedSubviews: [titleGroup, UIView(), scan]); header.alignment = .center; stack.addArrangedSubview(header); stack.setCustomSpacing(28, after: header)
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
        let tiles = UIStackView(arrangedSubviews: [more, settings]); tiles.spacing = 14; tiles.distribution = .fillEqually; stack.addArrangedSubview(tiles)
        let outputCard = UIView(); outputCard.backgroundColor = .white.withAlphaComponent(0.8); outputCard.layer.cornerRadius = 24
        let outputTitle = UILabel(); outputTitle.text = "仪表输出预览"; outputTitle.font = .systemFont(ofSize: 20, weight: .semibold)
        instrumentOutputExpand.setImage(UIImage(systemName: "arrow.up.left.and.arrow.down.right"), for: .normal)
        instrumentOutputExpand.accessibilityLabel = "全屏查看仪表输出"
        NSLayoutConstraint.activate([instrumentOutputExpand.widthAnchor.constraint(equalToConstant: 44),
            instrumentOutputExpand.heightAnchor.constraint(equalToConstant: 44)])
        let outputHeader = UIStackView(arrangedSubviews: [outputTitle, UIView(), instrumentOutputExpand]); outputHeader.alignment = .center
        let outputHint = UILabel(); outputHint.text = "点画面可全屏。显示发往仪表的同一压缩画面，非屏幕回传。"; outputHint.font = .systemFont(ofSize: 13)
        outputHint.textColor = .secondaryLabel; outputHint.numberOfLines = 0
        instrumentOutputPreview.isUserInteractionEnabled = false
        instrumentOutputPreview.layer.cornerRadius = 12; instrumentOutputPreview.clipsToBounds = true
        instrumentOutputContainer.backgroundColor = .black; instrumentOutputContainer.layer.cornerRadius = 12; instrumentOutputContainer.clipsToBounds = true
        instrumentOutputContainer.heightAnchor.constraint(equalTo: instrumentOutputContainer.widthAnchor,
            multiplier: CGFloat(InstrumentVideoProfile.height) / CGFloat(InstrumentVideoProfile.width)).isActive = true
        attachInstrumentOutputPreview()
        instrumentOutputStatus.font = .systemFont(ofSize: 13); instrumentOutputStatus.textColor = .secondaryLabel
        instrumentOutputStatus.numberOfLines = 0; setInstrumentOutputPreviewSize(nil)
        let outputStack = UIStackView(arrangedSubviews: [outputHeader, outputHint, instrumentOutputContainer, instrumentOutputStatus])
        outputStack.axis = .vertical; outputStack.spacing = 12; outputStack.translatesAutoresizingMaskIntoConstraints = false; outputCard.addSubview(outputStack)
        NSLayoutConstraint.activate([outputStack.topAnchor.constraint(equalTo: outputCard.topAnchor, constant: 18),
            outputStack.bottomAnchor.constraint(equalTo: outputCard.bottomAnchor, constant: -18),
            outputStack.leadingAnchor.constraint(equalTo: outputCard.leadingAnchor, constant: 16),
            outputStack.trailingAnchor.constraint(equalTo: outputCard.trailingAnchor, constant: -16)])
        stack.addArrangedSubview(outputCard)

    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layoutSubviews() { super.layoutSubviews(); gradient.frame = bounds }

    /// 横屏前解除首页约束，同一个解码显示视图继续接收仪表输出。
    func detachInstrumentOutputPreview() {
        NSLayoutConstraint.deactivate(instrumentOutputConstraints)
        instrumentOutputConstraints = []
        instrumentOutputPreview.removeFromSuperview()
    }

    /// 退出横屏后归还原显示视图，不重建解码器或仪表连接。
    func attachInstrumentOutputPreview() {
        instrumentOutputPreview.translatesAutoresizingMaskIntoConstraints = false
        instrumentOutputContainer.addSubview(instrumentOutputPreview)
        instrumentOutputConstraints = [instrumentOutputPreview.leadingAnchor.constraint(equalTo: instrumentOutputContainer.leadingAnchor),
            instrumentOutputPreview.trailingAnchor.constraint(equalTo: instrumentOutputContainer.trailingAnchor),
            instrumentOutputPreview.topAnchor.constraint(equalTo: instrumentOutputContainer.topAnchor),
            instrumentOutputPreview.bottomAnchor.constraint(equalTo: instrumentOutputContainer.bottomAnchor)]
        NSLayoutConstraint.activate(instrumentOutputConstraints)
    }

    /// 显示当前输出尺寸，未收到仪表拉取帧时明确标记为等待。
    func setInstrumentOutputPreviewSize(_ size: InstrumentVideoProfile.Size?) {
        instrumentOutputStatus.text = size.map { "仪表输出：\($0.title) · 仅画面对比" } ?? "等待仪表拉取视频画面…"
    }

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

final class DashboardTile: UIButton {
    private let gradient = CAGradientLayer()
    init(title: String, symbol: String, color: UIColor) {
        super.init(frame: .zero); layer.cornerRadius = 24; clipsToBounds = true; accessibilityLabel = title
        gradient.colors = [UIColor.white.withAlphaComponent(0.94).cgColor, color.withAlphaComponent(0.13).cgColor]
        gradient.startPoint = CGPoint(x: 0, y: 1); gradient.endPoint = CGPoint(x: 1, y: 0); layer.insertSublayer(gradient, at: 0)
        let label = UILabel(); label.text = title; label.font = .systemFont(ofSize: 22, weight: .semibold); label.translatesAutoresizingMaskIntoConstraints = false
        let icon = UIImageView(image: UIImage(systemName: symbol)); icon.tintColor = color.withAlphaComponent(0.7); icon.contentMode = .scaleAspectFit; icon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label); addSubview(icon)
        NSLayoutConstraint.activate([heightAnchor.constraint(equalToConstant: 116), label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18), label.topAnchor.constraint(equalTo: topAnchor, constant: 20),
            icon.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20), icon.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16), icon.widthAnchor.constraint(equalToConstant: 36), icon.heightAnchor.constraint(equalToConstant: 36)])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layoutSubviews() { super.layoutSubviews(); gradient.frame = bounds }
}
