import UIKit

/// 使用示例数据绘出整张主题，预览无需连接 CarPlay 或仪表。
final class SecondaryScreenThemePreview: UIViewController {
    private let theme: InstrumentThemeStore.Theme
    private let image = UIImageView()
    private let session: InstrumentThemeRenderSession
    private let scheduler: InstrumentThemeScheduler

    init(theme: InstrumentThemeStore.Theme) {
        self.theme = theme
        session = InstrumentThemeRenderSession(theme: theme)
        scheduler = InstrumentThemeScheduler(theme: theme)
        super.init(nibName: nil, bundle: nil)
        title = theme.name
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(close))
        view.backgroundColor = .systemGroupedBackground
        image.image = theme.localBackground == nil ? theme.thumbnail : nil
        image.contentMode = .scaleAspectFit
        image.clipsToBounds = true
        image.layer.cornerRadius = 16
        image.isAccessibilityElement = true
        image.accessibilityLabel = "\(theme.name)示例画面"
        let label = UILabel()
        label.text = "示例预览"
        label.font = .preferredFont(forTextStyle: .footnote)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .secondaryLabel
        let content = UIStackView(arrangedSubviews: [label, image])
        content.axis = .vertical
        content.spacing = 8
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            content.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
            content.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20),
            image.heightAnchor.constraint(equalTo: image.widthAnchor, multiplier: 0.48)
        ])
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        draw()
        if scheduler.animated { scheduler.start { [weak self] in self?.draw() } }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        scheduler.stop()
    }

    private func draw() {
        session.draw(data: .sample, size: .haojueInstrument) { [weak self] result in
            if case .success(let frame) = result { self?.image.image = UIImage(cgImage: frame.image) }
        }
    }

    @objc private func close() {
        dismiss(animated: true)
    }
}
