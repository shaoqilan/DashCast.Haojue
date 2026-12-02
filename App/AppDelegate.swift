import UIKit
import AppIntents

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        DashCastAppShortcuts.updateAppShortcutParameters()
        return true
    }

    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: "Receiver", sessionRole: connectingSceneSession.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = DashCastTabBarController()
        window.makeKeyAndVisible(); self.window = window
    }

}

/// 使用系统标签栏承载三个固定页面，切换页面时保留投屏会话和视频显示层。
final class DashCastTabBarController: UITabBarController {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        if let presentedViewController { return presentedViewController.supportedInterfaceOrientations }
        return selectedViewController?.supportedInterfaceOrientations ?? .portrait
    }
    override var shouldAutorotate: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        overrideUserInterfaceStyle = .light
        view.backgroundColor = .systemGroupedBackground
        view.tintColor = .systemBlue
        tabBar.tintColor = .systemBlue
        let receiver = DashCastAutomationAccess.session.controllerForDisplay()
        let casting = CarPlayNavigationController(rootViewController: receiver)
        casting.tabBarItem = UITabBarItem(title: "投屏", image: UIImage(systemName: "airplayvideo"), tag: 0)

        let experiment = DashCastExperimentViewController()
        experiment.tabBarItem = UITabBarItem(title: "试验", image: UIImage(systemName: "flask"), tag: 1)

        let settings = CarPlayNavigationController(rootViewController: receiver.makeSettingsController())
        settings.tabBarItem = UITabBarItem(title: "设置", image: UIImage(systemName: "gearshape"), tag: 2)

        // 保留系统标签栏外观与动画，新系统可直接采用 Liquid Glass。
        setViewControllers([casting, experiment, settings], animated: false)
        selectedIndex = 0
    }
}

/// 试验页暂时只展示标题，正文留空。
final class DashCastExperimentViewController: UIViewController {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .portrait }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        let header = DashCastPageHeader(title: "试验")
        header.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(header)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            header.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 20),
            header.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -20)
        ])
    }
}
