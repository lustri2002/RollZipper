import AVFoundation
import SwiftUI

/// Window comparing original and copy of a local test video.
struct CompareView: View {
    @EnvironmentObject var model: AppModel
    let jobId: String

    var body: some View {
        Group {
            if let job = model.jobs.first(where: { $0.originalId == jobId }),
               let c = job.localCopyPath, let o = job.localOriginalPath {
                CompareContent(job: job, original: URL(fileURLWithPath: o), copy: URL(fileURLWithPath: c))
                    .id(c + o)
            } else {
                unavailable(Text("This video is no longer in the test: the test folder is emptied at every new test."))
            }
        }
        .frame(minWidth: 900, minHeight: 600)
    }
}

private func unavailable(_ text: Text) -> some View {
    VStack(spacing: 12) {
        Image(systemName: "film.stack").font(.system(size: 40)).foregroundStyle(.secondary)
        text.multilineTextAlignment(.center).frame(maxWidth: 420)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Palette.background)
}

private struct CompareContent: View {
    let job: Job
    @StateObject private var p: ComparePlayerModel
    @State private var lastPan: CGSize = .zero
    @FocusState private var focused: Bool

    init(job: Job, original: URL, copy: URL) {
        self.job = job
        _p = StateObject(wrappedValue: ComparePlayerModel(original: original, copy: copy))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let e = p.error {
                unavailable(Text(verbatim: e))
            } else {
                GeometryReader { geo in
                    let rect = CompareLayout.displayedRect(content: p.renderSize, in: CGRect(origin: .zero, size: geo.size))
                    ZStack(alignment: .topLeading) {
                        PlayerLayerView(player: p.player)
                            .gesture(panGesture(rect: rect))
                        labels(rect)
                        if p.mode == .wipe { wipeHandle(rect) }
                    }
                    .coordinateSpace(name: "video")
                }
                .padding(.top, 52).padding(.bottom, 76).padding(.horizontal, 14)
                VStack {
                    topBar
                    Spacer()
                    controls
                }
                .padding(14)
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(.space) { p.togglePlay(); return .handled }
        .onKeyPress(.leftArrow) { p.step(-1); return .handled }
        .onKeyPress(.rightArrow) { p.step(1); return .handled }
        .task { await p.load(); focused = true }
        .onDisappear { p.stop() }
        .navigationTitle("Comparison · \(job.filename)")
    }

    // MARK: - parts

    private var topBar: some View {
        HStack(spacing: 8) {
            Text(verbatim: job.filename).font(.headline.monospaced()).foregroundStyle(.white)
            Spacer()
            if let n = job.newBytes {
                let pct = job.originalBytes > 0 ? Int((Double(job.originalBytes - n) / Double(job.originalBytes) * 100).rounded()) : 0
                pill(Text(verbatim: "\(job.originalBytes.bytes) → \(n.bytes) · −\(pct) %"))
            }
            if let psnr = job.meanPSNR { pill(Text(verbatim: String(format: "PSNR %.1f dB", psnr))) }
            if p.isHDR { pill(Text(verbatim: "HDR")) }
        }
    }

    private func pill(_ text: Text) -> some View {
        text.font(.caption.weight(.semibold)).monospacedDigit()
            .padding(.horizontal, 10).padding(.vertical, 5)
            .glassCapsule()
    }

    private func labels(_ rect: CGRect) -> some View {
        ZStack(alignment: .topLeading) {
            pill(Text("Original")).position(x: rect.minX + 50, y: rect.minY + 20)
            let copyX = p.mode == .sideBySide ? rect.midX + 40 : rect.maxX - 40
            pill(Text("Copy")).position(x: copyX, y: rect.minY + 20)
        }
        .allowsHitTesting(false)
    }

    private func wipeHandle(_ rect: CGRect) -> some View {
        let x = rect.minX + p.wipe * rect.width
        return ZStack {
            Rectangle().fill(Palette.gold).frame(width: 2, height: rect.height)
                .shadow(color: .black.opacity(0.35), radius: 1)
            Image(systemName: "arrow.left.and.right")
                .font(.caption.weight(.bold)).foregroundStyle(.black)
                .frame(width: 28, height: 28).background(Palette.gold, in: Circle())
        }
        .frame(width: 28, height: rect.height)
        .contentShape(Rectangle())
        .position(x: x, y: rect.midY)
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("video")).onChanged { v in
            p.setWipe(CompareLayout.wipeFraction(x: v.location.x, in: rect))
        })
    }

    private func panGesture(rect: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { v in
                let delta = CGSize(width: v.translation.width - lastPan.width, height: v.translation.height - lastPan.height)
                lastPan = v.translation
                let pane = p.mode == .sideBySide ? CGSize(width: rect.width / 2, height: rect.height) : rect.size
                p.pan(by: delta, paneSize: pane)
            }
            .onEnded { _ in lastPan = .zero }
    }

    private var controls: some View {
        HStack(spacing: 14) {
            Button { p.step(-1) } label: { Image(systemName: "backward.frame.fill") }.help("Previous frame (←)")
            Button { p.togglePlay() } label: { Image(systemName: p.isPlaying ? "pause.fill" : "play.fill").frame(width: 16) }
                .help("Play / pause (space)")
            Button { p.step(1) } label: { Image(systemName: "forward.frame.fill") }.help("Next frame (→)")
            Slider(value: Binding(get: { p.currentTime }, set: { p.seek(to: $0) }), in: 0...max(p.duration, 0.01))
                .tint(Palette.gold)
                .frame(minWidth: 220)
            Text(verbatim: "\(durationLabel(p.currentTime)) / \(durationLabel(p.duration))").font(.caption.monospacedDigit())
            Picker("Zoom", selection: Binding(get: { p.zoom }, set: { p.setZoom($0) })) {
                Text(verbatim: "1×").tag(CGFloat(1)); Text(verbatim: "2×").tag(CGFloat(2)); Text(verbatim: "4×").tag(CGFloat(4))
            }
            .pickerStyle(.segmented).fixedSize().labelsHidden()
            Picker("View", selection: Binding(get: { p.mode }, set: { p.setMode($0) })) {
                Text("Side by Side").tag(CompareMode.sideBySide); Text("Wipe").tag(CompareMode.wipe)
            }
            .pickerStyle(.segmented).fixedSize().labelsHidden()
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .glassCapsule()
        .frame(maxWidth: 900)
    }
}
