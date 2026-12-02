import Foundation
import OSLog
import UIKit

extension Notification.Name {
  static let musicPlaybackStateDidChange = Notification.Name(
    "com.himhuu.music.playback-state-did-change")
  static let carPlayRuntimeDidChange = Notification.Name(
    "com.himhuu.music.carplay-runtime-did-change")
}

struct CarPlayRuntimeContext {
  let library: UnifiedLibraryStore
  let playback: UnifiedPlaybackController
  let serverID: UUID
  let artworkFetcher: MusicArtworkFetcher
}

@MainActor
final class CarPlayRuntimeRegistry {
  static let shared = CarPlayRuntimeRegistry()

  private(set) var context: CarPlayRuntimeContext?

  func register(
    library: UnifiedLibraryStore,
    playback: UnifiedPlaybackController,
    serverID: UUID,
    artworkFetcher: MusicArtworkFetcher
  ) {
    register(
      CarPlayRuntimeContext(
        library: library,
        playback: playback,
        serverID: serverID,
        artworkFetcher: artworkFetcher))
  }

  func register(_ context: CarPlayRuntimeContext) {
    self.context = context
    notifyRuntimeDidChange()
  }

  /// Re-announces the current runtime, e.g. once a cold library load has produced content that
  /// CarPlay should now show.
  func notifyRuntimeDidChange() {
    NotificationCenter.default.post(name: .carPlayRuntimeDidChange, object: nil)
  }

  func unregister(playback: UnifiedPlaybackController) {
    guard context?.playback === playback else { return }
    context = nil
    NotificationCenter.default.post(name: .carPlayRuntimeDidChange, object: nil)
  }
}

