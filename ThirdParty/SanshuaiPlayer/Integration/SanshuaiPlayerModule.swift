import SwiftUI
import UIKit

/// 为宿主提供独立播放器入口，并由共享运行时保留音乐库和播放队列。
@MainActor
public enum SanshuaiPlayerModule {
    /// 由宿主统一申请音频会话，避免播放器覆盖投屏和麦克风配置。
    public static var acquireAudioSession: ((UUID) throws -> Void)?

    /// 由宿主释放对应播放器持有的音频会话。
    public static var releaseAudioSession: ((UUID) -> Void)?

    /// 读取上游原版应用图标，不替换宿主自身的应用图标。
    public static var icon: UIImage? {
        return UIImage(named: "SanshuaiMusicIcon")
    }

    /// 创建可返回应用桌面的播放器容器；关闭页面后继续保留后台播放。
    /// - Returns: 包含上游音乐源管理、资料库和播放器的全屏页面。
    public static func makeViewController() -> UIViewController {
        return MusicModuleViewController()
    }
}

/// 使用独立标题栏保留返回入口，避免上游全屏页面隐藏 SwiftUI 导航栏时将它一起隐藏。
private final class MusicModuleViewController: UIViewController {
    private let hosting = UIHostingController(rootView: MusicModuleRootView())

    init() {
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        let foreground = UIColor { traits in
            return UIColor(traits.userInterfaceStyle == .dark ? HimhuuVisualTheme.cream : HimhuuVisualTheme.warmInk)
        }
        let background = UIColor { traits in
            return UIColor(traits.userInterfaceStyle == .dark ? HimhuuVisualTheme.cocoa : HimhuuVisualTheme.cream)
        }
        view.backgroundColor = background
        let bar = UINavigationBar()
        let appearance = UINavigationBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = background
        appearance.shadowColor = .clear
        appearance.titleTextAttributes = [.foregroundColor: foreground]
        bar.standardAppearance = appearance
        bar.scrollEdgeAppearance = appearance
        bar.compactAppearance = appearance
        let item = UINavigationItem(title: "音乐")
        item.leftBarButtonItem = UIBarButtonItem(customView: makeBackButton(foreground: foreground))
        bar.setItems([item], animated: false)
        addChild(hosting)
        for child in [bar, hosting.view!] {
            child.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child)
        }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: 44),
            hosting.view.topAnchor.constraint(equalTo: bar.bottomAnchor),
            hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        hosting.didMove(toParent: self)
    }

    /// 使用音乐主题的桃色圆形底与返回箭头，保留完整的触摸和无障碍区域。
    /// - Parameter foreground: 随页面明暗主题变化的图标颜色。
    /// - Returns: 返回应用桌面的纯图标按钮。
    private func makeBackButton(foreground: UIColor) -> UIButton {
        let button = UIButton(type: .system)
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: "chevron.backward")
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
        configuration.baseForegroundColor = foreground
        configuration.contentInsets = .zero
        configuration.background.backgroundColor = UIColor(HimhuuVisualTheme.softPeach).withAlphaComponent(0.28)
        configuration.background.cornerRadius = 22
        button.configuration = configuration
        button.accessibilityLabel = "返回应用桌面"
        button.accessibilityIdentifier = "music.backToApplications"
        button.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 44),
            button.heightAnchor.constraint(equalToConstant: 44)
        ])
        return button
    }
}

/// 向上游根页面注入跨页面复用的音乐源状态。
private struct MusicModuleRootView: View {
    var body: some View {
        SanshuaiRootView()
            .environment(MusicRuntimeCoordinator.shared.sourceStore)
    }
}
