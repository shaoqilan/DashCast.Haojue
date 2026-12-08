import UIKit
import AppIntents

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        DashCastAppShortcuts.updateAppShortcutParameters()
        DashCastAutomationAccess.buttonListener.restoreVolumeListeningPreference()
        if ButtonMappingDevice.current == .bluetooth { BLEButtonMapping.shared.restoreConnection() }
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

    func sceneDidBecomeActive(_ scene: UIScene) {
        DashCastAutomationAccess.buttonListener.clearInactiveNowPlaying()
    }
}

/// 设置可以显示实验标签；切换时保留投屏会话和视频显示层。
final class DashCastTabBarController: UITabBarController {
    private static let experimentsKey = "dashCastExperimentsEnabled"
    private static let mediaProjectionKey = "dashCastMediaProjectionEnabled"
    static var experimentsEnabled: Bool {
        get { return UserDefaults.standard.bool(forKey: experimentsKey) }
        set { UserDefaults.standard.set(newValue, forKey: experimentsKey) }
    }
    static var mediaProjectionEnabled: Bool {
        get { return UserDefaults.standard.bool(forKey: mediaProjectionKey) }
        set { UserDefaults.standard.set(newValue, forKey: mediaProjectionKey) }
    }
    private var castingPage: UIViewController?
    private var secondaryPage: UIViewController?
    private var mediaPage: UIViewController?
    private var settingsPage: UIViewController?
    private let experimentPage = ExperimentViewController()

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

        let secondary = CarPlayNavigationController(rootViewController: SecondaryScreenViewController(projection: receiver.routeGuidanceProjection))
        secondary.tabBarItem = UITabBarItem(title: "副屏", image: UIImage(systemName: "rectangle.on.rectangle"), tag: 4)

        let media = CarPlayNavigationController(rootViewController: receiver.makeMediaController())
        media.tabBarItem = UITabBarItem(title: "媒体", image: UIImage(systemName: "photo.on.rectangle"), tag: 3)

        // 实验入口名称与图标固定，后续测试仅替换页面内容。
        experimentPage.tabBarItem = UITabBarItem(title: "实验", image: UIImage(systemName: "flask"), tag: 1)

        let settings = CarPlayNavigationController(rootViewController: receiver.makeSettingsController())
        settings.tabBarItem = UITabBarItem(title: "设置", image: UIImage(systemName: "gearshape"), tag: 2)

        castingPage = casting
        secondaryPage = secondary
        mediaPage = media
        settingsPage = settings
        refreshTabs()
        DashCastAutomationAccess.buttonListener.setVolumeControlHost(view)
    }

    /// 更新标签可见性，保留当前仍可见的页面。
    func refreshTabs() {
        guard let castingPage, let secondaryPage, let mediaPage, let settingsPage else { return }
        let selection = selectedViewController
        var pages = [castingPage, secondaryPage]
        if Self.mediaProjectionEnabled { pages.append(mediaPage) }
        if Self.experimentsEnabled { pages.append(experimentPage) }
        pages.append(settingsPage)
        setViewControllers(pages, animated: false)
        if let selection, pages.contains(where: { $0 === selection }) {
            selectedViewController = selection
        } else {
            selectedViewController = selection == nil ? castingPage : settingsPage
        }
    }
}
