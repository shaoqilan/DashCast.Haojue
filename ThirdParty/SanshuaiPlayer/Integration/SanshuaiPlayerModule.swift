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

/// 直接承载播放器内容，不在上游页面外叠加标题栏。
private final class MusicModuleViewController: UIViewController {

    init() {
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        let hosting = UIHostingController(rootView: MusicModuleRootView(onReturn: { [weak self] in
            self?.dismiss(animated: true)
        }))
        addChild(hosting)
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hosting.view)
        NSLayoutConstraint.activate([
            hosting.view.topAnchor.constraint(equalTo: view.topAnchor),
            hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        hosting.didMove(toParent: self)
    }

}

/// 向上游根页面注入跨页面复用的音乐源状态。
private struct MusicModuleRootView: View {
    let onReturn: @MainActor @Sendable () -> Void

    var body: some View {
        SanshuaiRootView()
            .environment(MusicRuntimeCoordinator.shared.sourceStore)
            .environment(\.musicReturnToApplications, onReturn)
    }
}
