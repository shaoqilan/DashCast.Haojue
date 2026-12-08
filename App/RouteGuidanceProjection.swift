import CoreImage
import UIKit

/// 管理副屏的主题视频源。切换时先准备新关键帧，成功后才更新当前主题。
final class RouteGuidanceProjection {
    private struct Selection {
        let id: UUID
        let theme: InstrumentThemeStore.Theme
    }

    private weak var receiver: ReceiverViewController?
    private var active: Selection?
    private var pending: Selection?
    private var renderedContent: RouteGuidanceDashboard.Content?
    private var renderedSize: InstrumentVideoProfile.Size?
    private var frame: CIImage?
    private var frameNeedsSubmission = false
    private var retry: DispatchWorkItem?
    var onChange: (() -> Void)?
    var onFailure: ((String) -> Void)?

    init(receiver: ReceiverViewController) {
        self.receiver = receiver
        receiver.routeGuidance.onChange = { [weak self] in self?.navigationChanged() }
    }

    var activeThemeID: String? { active?.theme.id }
    var pendingThemeID: String? { pending?.theme.id }
    var instrumentConnected: Bool { receiver?.instrumentConnected == true }

    func select(_ theme: InstrumentThemeStore.Theme) {
        guard pending == nil else { return }
        if activeThemeID == theme.id { stop(); return }
        guard let receiver, receiver.instrumentConnected else { return }
        let size = receiver.instrumentVideoSize
        let content = navigationContent(receiver.routeGuidance)
        guard let pixels = theme.image(for: content, size: size)?.cgImage else {
            onFailure?("无法绘制主题画面")
            return
        }
        let image = CIImage(cgImage: pixels)
        let selection = Selection(id: UUID(), theme: theme)
        pending = selection
        onChange?()
        receiver.beginMedia(id: selection.id, frame: image, source: .navigation) { [weak self, weak receiver] result in
            guard let self, let receiver, self.pending?.id == selection.id else { return }
            self.pending = nil
            switch result {
            case .success:
                self.cancelRetry()
                self.active = selection
                self.renderedContent = content
                self.renderedSize = size
                self.frame = image
                self.frameNeedsSubmission = false
                receiver.setRouteGuidanceRequested(true)
                self.navigationChanged()
            case .failure(let error):
                self.onChange?()
                self.onFailure?(error.localizedDescription)
            }
        }
    }

    func stop() {
        let ids = Set([active?.id, pending?.id].compactMap { $0 })
        guard !ids.isEmpty else { return }
        active = nil
        pending = nil
        frame = nil
        frameNeedsSubmission = false
        renderedContent = nil
        renderedSize = nil
        cancelRetry()
        receiver?.setRouteGuidanceRequested(false)
        receiver?.endMedia(ids: ids)
        onChange?()
    }

    func connectionChanged() {
        if !instrumentConnected {
            if active != nil || pending != nil {
                stop()
            } else {
                onChange?()
            }
            return
        }
        cancelRetry()
        frameNeedsSubmission = frame != nil
        navigationChanged()
    }

    private func navigationContent(_ manager: RouteGuidanceManager) -> RouteGuidanceDashboard.Content {
        return .init(snapshot: manager.snapshot, connected: manager.connected)
    }

    private func navigationChanged() {
        if let active, let receiver {
            let content = navigationContent(receiver.routeGuidance)
            let size = receiver.instrumentVideoSize
            if content != renderedContent || size != renderedSize,
               let pixels = active.theme.image(for: content, size: size)?.cgImage {
                renderedContent = content
                renderedSize = size
                frame = CIImage(cgImage: pixels)
                frameNeedsSubmission = true
            }
            offerFrame()
        }
        onChange?()
    }

    private func offerFrame() {
        guard frameNeedsSubmission, let frame, let active, let receiver, receiver.instrumentConnected else { return }
        if receiver.mediaFrameSink(id: active.id)(frame) {
            frameNeedsSubmission = false
            return
        }
        guard retry == nil else { return }
        let id = active.id
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.active?.id == id else { return }
            self.retry = nil
            self.offerFrame()
        }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(100), execute: work)
    }

    private func cancelRetry() {
        retry?.cancel()
        retry = nil
    }
}
