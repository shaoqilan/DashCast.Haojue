import UIKit

/// 使用独立横屏控制器展示同一个真实视频视图，退出时归还首页，不重建 CarPlay 会话。
final class CarPlayFullscreenViewController: UIViewController {
    private let surface: H264Surface
    private var returning = false
    var onReturn: (() -> Void)?
    init(surface: H264Surface) {
        self.surface = surface; super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { .landscapeRight }
    override var shouldAutorotate: Bool { true }
    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override func viewDidLoad() {
        super.viewDidLoad(); view.backgroundColor = .black; surface.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(surface)
        let back = UIButton(type: .system)
        var configuration = UIButton.Configuration.filled(); configuration.image = UIImage(systemName: "chevron.backward")
        configuration.cornerStyle = .capsule
        configuration.baseForegroundColor = .white; configuration.baseBackgroundColor = UIColor.black.withAlphaComponent(0.55)
        configuration.contentInsets = .init(top: 10, leading: 10, bottom: 10, trailing: 10)
        back.configuration = configuration; back.accessibilityLabel = "返回首页，退出全屏"
        back.translatesAutoresizingMaskIntoConstraints = false; back.addTarget(self, action: #selector(returnToDashboard), for: .touchUpInside); view.addSubview(back)
        // 返回入口独占侧边栏，视频与触控区域不再位于按钮下面。
        NSLayoutConstraint.activate([surface.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 48), surface.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            surface.topAnchor.constraint(equalTo: view.topAnchor), surface.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            back.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 6), back.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            back.widthAnchor.constraint(equalToConstant: 44), back.heightAnchor.constraint(equalToConstant: 44)])
    }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        setNeedsUpdateOfSupportedInterfaceOrientations()
        #if !targetEnvironment(macCatalyst)
        view.window?.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight)) { error in
            RuntimeDiagnostics.shared.record("系统拒绝横屏请求：\(error.localizedDescription)")
        }
        #endif
    }
    @objc func returnToDashboard() {
        guard !returning else { return }; returning = true
        let callback = onReturn
        dismiss(animated: true) { callback?() }
    }
}

/// 让导航容器将全屏控制器的方向限制传递给窗口。
final class CarPlayNavigationController: UINavigationController {
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        if let presentedViewController { return presentedViewController.supportedInterfaceOrientations }
        return topViewController?.supportedInterfaceOrientations ?? .portrait
    }
    override var shouldAutorotate: Bool { true }
}
