import AVFoundation
import SwiftUI

/// Finestra del confronto originale/copia di un video della prova locale.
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
                unavailable("Questo video non è più nella prova: la cartella della prova si svuota a ogni nuova prova.")
            }
        }
        .frame(minWidth: 900, minHeight: 600)
    }
}

private func unavailable(_ text: String) -> some View {
    VStack(spacing: 12) {
        Image(systemName: "film.stack").font(.system(size: 40)).foregroundStyle(.secondary)
        Text(text).multilineTextAlignment(.center).frame(maxWidth: 420)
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
                unavailable(e)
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
        .navigationTitle("Confronto · \(job.filename)")
    }

    // MARK: - parti

    private var topBar: some View {
        HStack(spacing: 8) {
            Text(job.filename).font(.headline.monospaced()).foregroundStyle(.white)
            Spacer()
            if let n = job.newBytes {
                let pct = job.originalBytes > 0 ? Int((Double(job.originalBytes - n) / Double(job.originalBytes) * 100).rounded()) : 0
                pill("\(job.originalBytes.bytes) → \(n.bytes) · −\(pct) %")
            }
            if let psnr = job.meanPSNR { pill(String(format: "PSNR %.1f dB", psnr)) }
            if p.isHDR { pill("HDR") }
        }
    }

    private func pill(_ s: String) -> some View {
        Text(s).font(.caption.weight(.semibold)).monospacedDigit()
            .padding(.horizontal, 10).padding(.vertical, 5)
            .glassCapsule()
    }

    private func labels(_ rect: CGRect) -> some View {
        ZStack(alignment: .topLeading) {
            pill("Originale").position(x: rect.minX + 50, y: rect.minY + 20)
            let copyX = p.mode == .sideBySide ? rect.midX + 40 : rect.maxX - 40
            pill("Copia").position(x: copyX, y: rect.minY + 20)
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
            Button { p.step(-1) } label: { Image(systemName: "backward.frame.fill") }.help("Fotogramma precedente (←)")
            Button { p.togglePlay() } label: { Image(systemName: p.isPlaying ? "pause.fill" : "play.fill").frame(width: 16) }
                .help("Riproduci / pausa (spazio)")
            Button { p.step(1) } label: { Image(systemName: "forward.frame.fill") }.help("Fotogramma successivo (→)")
            Slider(value: Binding(get: { p.currentTime }, set: { p.seek(to: $0) }), in: 0...max(p.duration, 0.01))
                .tint(Palette.gold)
                .frame(minWidth: 220)
            Text("\(durationLabel(p.currentTime)) / \(durationLabel(p.duration))").font(.caption.monospacedDigit())
            Picker("Zoom", selection: Binding(get: { p.zoom }, set: { p.setZoom($0) })) {
                Text("1×").tag(CGFloat(1)); Text("2×").tag(CGFloat(2)); Text("4×").tag(CGFloat(4))
            }
            .pickerStyle(.segmented).fixedSize().labelsHidden()
            Picker("Vista", selection: Binding(get: { p.mode }, set: { p.setMode($0) })) {
                Text("Affiancati").tag(CompareMode.sideBySide); Text("Tendina").tag(CompareMode.wipe)
            }
            .pickerStyle(.segmented).fixedSize().labelsHidden()
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 16).padding(.vertical, 10)
        .glassCapsule()
        .frame(maxWidth: 900)
    }
}
