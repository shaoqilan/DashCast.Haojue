import Foundation
import OSLog
import SwiftUI
import UIKit

/// Owns the app-wide runtime — the source store plus the library and player for the active
/// server — so it belongs to the app rather than to any one scene. CarPlay is frequently the
/// only connected scene (the car launches the app while the phone stays locked), in which case
/// SwiftUI never builds a window and nothing else would create a player.
@MainActor
final class MusicRuntimeCoordinator {
  static let shared = MusicRuntimeCoordinator()

  let sourceStore: MusicSourceStore

  private var restoreTask: Task<Void, Never>?
  private var activeProvider: (any MusicSourceProvider)?
  private var activeContext: CarPlayRuntimeContext?

  init(sourceStore: MusicSourceStore = MusicSourceStore()) {
    self.sourceStore = sourceStore
  }

  /// Restores the persisted sources once, however many scenes ask for it.
  func restoreIfNeeded() async {
    if let restoreTask {
      await restoreTask.value
      return
    }
    let task = Task { [sourceStore] in await sourceStore.restore() }
    restoreTask = task
    await task.value
  }

  /// The library and player for a server, created once and shared by every scene so the phone
  /// UI and CarPlay always drive the same playback controller.
  @discardableResult
  func runtime(
    for server: MusicServer, provider: any MusicSourceProvider
  ) -> CarPlayRuntimeContext {
    if let activeContext, activeContext.serverID == server.id,
      let activeProvider, activeProvider as AnyObject === provider as AnyObject
    {
      return activeContext
    }
    let serverID = server.id
    let artworkFetcher = MusicArtworkFetcher { url in
      try await provider.loadMediaResource(at: url, range: nil).data
    }
    let library = UnifiedLibraryStore(provider: provider) { [weak sourceStore] error in
      sourceStore?.recordConnectionResult(serverID: serverID, error: error)
    }
    let context = CarPlayRuntimeContext(
      library: library,
      playback: UnifiedPlaybackController(provider: provider, wifiQuality: server.wifiQuality),
      serverID: serverID,
      artworkFetcher: artworkFetcher)
    activeProvider = provider
    activeContext = context
    // Published before the library loads: CarPlay waits only a few seconds for a runtime, and a
    // cold full-library refresh takes far longer than that.
    CarPlayRuntimeRegistry.shared.register(context)
    return context
  }

  /// Builds the runtime from what CarPlay can reach on its own, then warms the library so the
  /// templates have something to show.
  func prepareRuntimeIfPossible() async {
    if CarPlayRuntimeRegistry.shared.context == nil {
      await restoreIfNeeded()
      guard sourceStore.hasReliableActiveSource, let provider = sourceStore.provider,
        let server = sourceStore.activeServer
      else { return }
      runtime(for: server, provider: provider)
    }
    guard let context = CarPlayRuntimeRegistry.shared.context else { return }
    await context.library.loadIfNeeded()
    CarPlayRuntimeRegistry.shared.notifyRuntimeDidChange()
  }
}

struct SanshuaiRootView: View {
  @Environment(MusicSourceStore.self) private var sourceStore
  @State private var isShowingRestoreStatus = false

  var body: some View {
    Group {
      if sourceStore.isRestoring {
        StartupView(showRestoreStatus: isShowingRestoreStatus)
      } else if sourceStore.hasReliableActiveSource,
        let provider = sourceStore.provider, let server = sourceStore.activeServer
      {
        UniversalConnectedView(provider: provider, server: server)
          .id(server.id)
      } else {
        NavigationStack {
          MusicSourcesView()
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .top, spacing: 0) {
              HStack {
                MusicApplicationReturnButton()
                Spacer()
              }
              .padding(.horizontal, 24)
              .padding(.top, 8)
            }
        }
      }
    }
    .task {
      let statusTask = Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(300))
        if !Task.isCancelled, sourceStore.isRestoring {
          isShowingRestoreStatus = true
        }
      }
      await MusicRuntimeCoordinator.shared.restoreIfNeeded()
      statusTask.cancel()
      StartupTrace.mark("startup-page.finished")
    }
  }
}

private struct UniversalConnectedView: View {
  private let context: CarPlayRuntimeContext

  init(provider: any MusicSourceProvider, server: MusicServer) {
    // The coordinator owns these, so the window scene coming and going never tears down a
    // player CarPlay is still driving.
    context = MusicRuntimeCoordinator.shared.runtime(for: server, provider: provider)
  }

  var body: some View {
    UniversalAppView()
      .environment(context.library)
      .environment(context.playback)
      .environment(\.musicServerID, context.serverID)
      .environment(\.musicArtworkFetcher, context.artworkFetcher)
      .task {
        await context.library.loadIfNeeded()
        // A CarPlay screen that adopted this runtime before the library had content needs to
        // know it can show the real library now.
        CarPlayRuntimeRegistry.shared.notifyRuntimeDidChange()
      }
  }
}

private struct StartupView: View {
  let showRestoreStatus: Bool

  var body: some View {
    VStack(spacing: 0) {
      Spacer(minLength: 32)

      VStack(spacing: 16) {
        Image("BrandIcon")
          .resizable().scaledToFit()
          .frame(width: 144, height: 144)
          .clipShape(.rect(cornerRadius: 34, style: .continuous))
          .shadow(color: Color.black.opacity(0.10), radius: 18, y: 10)
          .accessibilityHidden(true)

        if showRestoreStatus {
          VStack(spacing: 6) {
            Text(AppInfo.name)
              .font(.headline)
            Text("正在准备资料库")
              .font(.footnote)
              .foregroundStyle(.secondary)
          }

          ProgressView()
            .controlSize(.small)
        }
      }
      .padding(.horizontal, 28)

      Spacer(minLength: 32)

      Text("v\(AppInfo.shortVersion) @2026himhuu")
        .font(.footnote)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .minimumScaleFactor(0.85)
        .padding(.horizontal, 28)
        .padding(.bottom, 28)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color("LaunchBackground"))
  }

}

enum AppInfo {
  private static let productionAppStoreID = "6784067140"
  private static let canonicalBaseURL = URL(string: "https://himhuu.com/apps/sanshuai-player")!

  static var name: String {
    "散帅播放器"
  }

  static var shortVersion: String {
    "4.3.1"
  }

  static var version: String {
    "\(shortVersion) (上游构建 56)"
  }

  static var appStoreID: String {
    let configured = Bundle.main.object(forInfoDictionaryKey: "AppStoreID") as? String
    if let configured, !configured.isEmpty, configured.allSatisfy(\.isNumber) {
      return configured
    }
    return productionAppStoreID
  }

  static var appStoreURL: URL {
    URL(string: "https://apps.apple.com/app/id\(appStoreID)")!
  }

  static var writeReviewURL: URL {
    URL(string: "https://apps.apple.com/app/id\(appStoreID)?action=write-review")!
  }

  static var productURL: URL { canonicalBaseURL }
  static var privacyURL: URL { canonicalBaseURL.appending(path: "privacy") }
  static var termsURL: URL { canonicalBaseURL.appending(path: "terms") }
  static var supportURL: URL { canonicalBaseURL.appending(path: "support") }

  static var feedbackURL: URL {
    var components = URLComponents()
    components.scheme = "mailto"
    components.path = "support@himhuu.com"
    components.queryItems = [
      URLQueryItem(name: "subject", value: "\(name) 技术支持与故障反馈"),
      URLQueryItem(
        name: "body",
        value: "请提供 App 版本（\(version)）、设备、系统版本、复现步骤和脱敏截图。请勿发送密码、令牌或未脱敏的私密内容。")
    ]
    return components.url!
  }
}

enum StartupTrace {
  private static let logger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "MusicPlayer",
    category: "Startup"
  )
  private static let launchTime = ProcessInfo.processInfo.systemUptime

  static func mark(_ event: String) {
    let elapsed = ProcessInfo.processInfo.systemUptime - launchTime
    logger.notice(
      "\(event, privacy: .public) +\(elapsed, format: .fixed(precision: 3), privacy: .public)s")
  }
}
