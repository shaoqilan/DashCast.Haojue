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

/// 使用系统标签栏承载功能页面，切换页面时保留投屏会话和视频显示层。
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
        tabBar.unselectedItemTintColor = .label
        let receiver = DashCastAutomationAccess.session.controllerForDisplay()
        let casting = CarPlayNavigationController(rootViewController: receiver)
        casting.tabBarItem = UITabBarItem(title: "投屏", image: UIImage(systemName: "airplayvideo"), tag: 0)

        let applications = ApplicationsViewController()
        applications.tabBarItem = UITabBarItem(title: "应用", image: UIImage(systemName: "square.grid.2x2.fill"), tag: 3)

        let mediaTest = MediaButtonTestViewController()
        mediaTest.onShortcutRequest = { [weak receiver] shortcut in
            return receiver?.requestCarPlayShortcut(shortcut) ?? false
        }
        // 实验入口名称与图标固定，后续测试仅替换页面内容。
        mediaTest.tabBarItem = UITabBarItem(title: "实验", image: UIImage(systemName: "flask"), tag: 1)

        let settings = CarPlayNavigationController(rootViewController: receiver.makeSettingsController())
        settings.tabBarItem = UITabBarItem(title: "设置", image: UIImage(systemName: "gearshape"), tag: 2)

        // 保留系统标签栏外观与动画，新系统可直接采用 Liquid Glass。
        setViewControllers([casting, applications, mediaTest, settings], animated: false)
        selectedIndex = 0
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-preview-applications") || arguments.contains("-preview-music") {
            selectedIndex = 1
        }
        #endif
    }
}
