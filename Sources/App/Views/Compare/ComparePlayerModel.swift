import AVFoundation
import SwiftUI

/// A single `AVPlayer` on the original + copy composition: the same frame by construction.
/// Every view change (mode, wipe, zoom, centre) updates the compositor's settings and
/// reassigns the video composition, so the paused frame is redrawn at once too.
@MainActor
final class ComparePlayerModel: ObservableObject {
    let player = AVPlayer()
    let original: URL
    let copy: URL

    @Published private(set) var mode: CompareMode = .sideBySide
    @Published private(set) var wipe: CGFloat = 0.5
    @Published private(set) var zoom: CGFloat = 1
    @Published private(set) var center = CGPoint(x: 0.5, y: 0.5)
    @Published private(set) var isPlaying = false
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var renderSize: CGSize = .zero
    @Published private(set) var isHDR = false
    @Published var error: String?

    private let settings = ComparisonSettings()
    private var composition: ComparisonComposition?
    private var timeObserver: Any?
    /// Window closed: a load still in progress installs nothing more.
    private var stopped = false

    init(original: URL, copy: URL) {
        self.original = original
        self.copy = copy
    }

    func load() async {
        guard composition == nil else { return }
        do {
            let c = try await ComparisonComposition.make(original: original, copy: copy, settings: settings)
            let d = try await c.asset.load(.duration).seconds
            // everything that awaits is done: from here no suspension until the observer
            guard !stopped, !Task.isCancelled else { return }
            composition = c
            isHDR = c.isHDR
            duration = d
            let item = AVPlayerItem(asset: c.asset)
            let vc = c.videoComposition()
            item.videoComposition = vc
            renderSize = vc.renderSize
            player.replaceCurrentItem(with: item)
            timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.currentTime = t.seconds
                    self.isPlaying = self.player.timeControlStatus != .paused
                }
            }
        } catch {
            self.error = (error as? CustomStringConvertible)?.description ?? error.localizedDescription
        }
    }

    func stop() {
        stopped = true
        player.pause()
        if let o = timeObserver { player.removeTimeObserver(o); timeObserver = nil }
    }

    // MARK: - view

    func setMode(_ m: CompareMode) { mode = m; redraw() }
    func setWipe(_ w: CGFloat) { wipe = min(max(w, 0), 1); redraw() }
    func setZoom(_ z: CGFloat) {
        zoom = z
        center = z <= 1 ? CGPoint(x: 0.5, y: 0.5) : CompareLayout.clampedCenter(center, zoom: z)
        redraw()
    }
    func pan(by drag: CGSize, paneSize: CGSize) {
        guard zoom > 1 else { return }
        center = CompareLayout.pannedCenter(from: center, drag: drag, paneSize: paneSize, zoom: zoom)
        redraw()
    }

    private func redraw() {
        settings.update { [mode, wipe, zoom, center] s in
            s.mode = mode; s.wipe = wipe; s.zoom = zoom; s.center = center
        }
        guard let c = composition, let item = player.currentItem else { return }
        let vc = c.videoComposition()
        item.videoComposition = vc
        renderSize = vc.renderSize
    }

    // MARK: - playback

    func togglePlay() {
        if player.timeControlStatus == .paused {
            if duration > 0, currentTime >= duration - 0.05 { player.seek(to: .zero) }
            player.play()
        } else {
            player.pause()
        }
        isPlaying = player.timeControlStatus != .paused
    }

    func step(_ n: Int) {
        player.pause()
        isPlaying = false
        player.currentItem?.step(byCount: n)
    }

    func seek(to seconds: Double) {
        currentTime = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }
}
