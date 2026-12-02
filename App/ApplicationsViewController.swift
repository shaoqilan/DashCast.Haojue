import UIKit
import SanshuaiPlayer

/// 以桌面图标和名称展示独立应用模块的入口。
final class ApplicationsViewController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate {
    enum Application: Int, CaseIterable {
        case music

        var title: String {
            switch self {
            case .music: return "音乐"
            }
        }
    }

    private let wallpaper = CAGradientLayer()

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .portrait }

    override func viewDidLoad() {
        super.viewDidLoad()
        SanshuaiPlayerModule.acquireAudioSession = { token in
            try PlaybackAudioSession.shared.acquire(token, owner: .musicPlayback)
        }
        SanshuaiPlayerModule.releaseAudioSession = { token in
            do {
                try PlaybackAudioSession.shared.release(token)
            } catch {
                RuntimeDiagnostics.shared.record("音乐音频会话释放失败：\(error.localizedDescription)")
            }
        }
        view.backgroundColor = .systemGroupedBackground
        wallpaper.colors = [
            UIColor(red: 0.88, green: 0.94, blue: 1, alpha: 1).cgColor,
            UIColor(red: 0.94, green: 0.90, blue: 0.99, alpha: 1).cgColor,
            UIColor(red: 0.85, green: 0.91, blue: 0.99, alpha: 1).cgColor
        ]
        wallpaper.startPoint = CGPoint(x: 0, y: 0)
        wallpaper.endPoint = CGPoint(x: 1, y: 1)
        view.layer.insertSublayer(wallpaper, at: 0)

        let header = DashCastPageHeader(title: "应用")
        let layout = UICollectionViewCompositionalLayout { _, environment in
            let width = environment.container.effectiveContentSize.width
            let columns = max(1, min(6, Int((width - 24) / 82)))
            let item = NSCollectionLayoutItem(layoutSize: NSCollectionLayoutSize(
                widthDimension: .fractionalWidth(1), heightDimension: .estimated(116)))
            let group = NSCollectionLayoutGroup.horizontal(layoutSize: NSCollectionLayoutSize(
                widthDimension: .fractionalWidth(1), heightDimension: .estimated(116)),
                repeatingSubitem: item, count: columns)
            let section = NSCollectionLayoutSection(group: group)
            section.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 12, bottom: 24, trailing: 12)
            section.interGroupSpacing = 20
            return section
        }
        let desktop = UICollectionView(frame: .zero, collectionViewLayout: layout)
        desktop.backgroundColor = .clear
        desktop.alwaysBounceVertical = true
        desktop.dataSource = self
        desktop.delegate = self
        desktop.accessibilityIdentifier = "applicationsDesktop"
        desktop.register(ApplicationIconCell.self, forCellWithReuseIdentifier: ApplicationIconCell.reuseIdentifier)
        for child in [header, desktop] {
            child.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            desktop.topAnchor.constraint(equalTo: header.bottomAnchor, constant: DashCastPageHeader.contentSpacing),
            desktop.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            desktop.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            desktop.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor)
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        wallpaper.frame = view.bounds
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        return Application.allCases.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: ApplicationIconCell.reuseIdentifier, for: indexPath)
        if let iconCell = cell as? ApplicationIconCell {
            iconCell.configure(Application.allCases[indexPath.item])
        }
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        let application = Application.allCases[indexPath.item]
        switch application {
        case .music:
            present(SanshuaiPlayerModule.makeViewController(), animated: true)
        }
    }
}

/// 将上游应用图标与独立名称排列为可访问的桌面入口。
private final class ApplicationIconCell: UICollectionViewCell {
    static let reuseIdentifier = "ApplicationIconCell"
    private let icon = UIView()
    private let artwork = UIImageView()
    private let name = UILabel()

    override var isHighlighted: Bool {
        didSet {
            contentView.alpha = isHighlighted ? 0.65 : 1
            contentView.transform = isHighlighted ? CGAffineTransform(scaleX: 0.94, y: 0.94) : .identity
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        icon.layer.cornerRadius = 16
        icon.layer.cornerCurve = .continuous
        icon.clipsToBounds = true
        artwork.contentMode = .scaleAspectFill
        name.font = .preferredFont(forTextStyle: .caption1)
        name.adjustsFontForContentSizeCategory = true
        name.textColor = .label
        name.textAlignment = .center
        name.numberOfLines = 0
        icon.translatesAutoresizingMaskIntoConstraints = false
        artwork.translatesAutoresizingMaskIntoConstraints = false
        name.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(icon)
        icon.addSubview(artwork)
        contentView.addSubview(name)
        NSLayoutConstraint.activate([
            icon.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8),
            icon.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            icon.widthAnchor.constraint(equalToConstant: 60),
            icon.heightAnchor.constraint(equalTo: icon.widthAnchor),
            artwork.leadingAnchor.constraint(equalTo: icon.leadingAnchor),
            artwork.trailingAnchor.constraint(equalTo: icon.trailingAnchor),
            artwork.topAnchor.constraint(equalTo: icon.topAnchor),
            artwork.bottomAnchor.constraint(equalTo: icon.bottomAnchor),
            name.topAnchor.constraint(equalTo: icon.bottomAnchor, constant: 8),
            name.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 4),
            name.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -4),
            name.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8)
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ application: ApplicationsViewController.Application) {
        name.text = application.title
        artwork.image = SanshuaiPlayerModule.icon
        accessibilityLabel = application.title
        accessibilityHint = "打开音乐播放器"
        accessibilityIdentifier = "application.\(application)"
    }
}
