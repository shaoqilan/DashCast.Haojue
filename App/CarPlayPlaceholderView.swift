import UIKit

/// 预览与仪表共用的未开启画面，确保图标、文案和背景保持一致。
final class CarPlayPlaceholderView: UIView {
    private let hint = UILabel()
    override init(frame: CGRect) {
        super.init(frame: frame)
        overrideUserInterfaceStyle = .light
        backgroundColor = UIColor(red: 0.89, green: 0.95, blue: 0.99, alpha: 1)
        isUserInteractionEnabled = false
        let icon = UIImageView(image: UIImage(systemName: "car.side.fill"))
        icon.contentMode = .scaleAspectFit; icon.tintColor = .systemTeal
        icon.heightAnchor.constraint(equalToConstant: 34).isActive = true
        let caption = UILabel(); caption.text = "CarPlay 画面"
        caption.font = .systemFont(ofSize: 18, weight: .medium); caption.textColor = .black
        hint.text = "开启后在这里显示"
        hint.textColor = .secondaryLabel; hint.font = .systemFont(ofSize: 13)
        let content = UIStackView(arrangedSubviews: [icon, caption, hint])
        content.axis = .vertical; content.alignment = .center; content.spacing = 9
        content.translatesAutoresizingMaskIntoConstraints = false; addSubview(content)
        NSLayoutConstraint.activate([content.centerXAnchor.constraint(equalTo: centerXAnchor),
            content.centerYAnchor.constraint(equalTo: centerYAnchor)])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 首页按实际连接阶段提示；静态仪表占位图仍保留默认文案。
    func setConnectionStatus(starting: Bool, controlConnected: Bool) {
        hint.text = starting ? (controlConnected ? "已连接，等待视频画面" : "正在连接 CarPlay，请稍候") : "开启后在这里显示"
    }

    /// 仅在主线程绘制；采用与预览相同的布局，按目标视频尺寸等比放大。
    static func image(width: Int, height: Int) -> CGImage? {
        dispatchPrecondition(condition: .onQueue(.main))
        let scale = CGFloat(width) / 350
        let view = CarPlayPlaceholderView(frame: CGRect(x: 0, y: 0, width: 350, height: CGFloat(height) / scale))
        view.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: CGFloat(width), height: CGFloat(height)), format: format)
        return renderer.image { context in
            context.cgContext.scaleBy(x: scale, y: scale)
            view.layer.render(in: context.cgContext)
        }.cgImage
    }
}
